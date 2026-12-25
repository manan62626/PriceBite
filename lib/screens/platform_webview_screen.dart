import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../services/account_storage_service.dart';
import '../services/platform_session_service.dart';
import '../theme/app_theme.dart';

/// In-app official browser view for:
/// - Connecting platform accounts with automatic login detection & auto-close (no Done button)
/// - Book Seats & Pay Bill inside PriceBite across all 4 platforms with UPI payment handoff
/// - Post-checkout credit balance sync & payment/booking confirmation detection
class PlatformWebViewScreen extends StatefulWidget {
  final String platformKey;
  final PlatformWebMode mode;
  final String? initialUrl;
  final String? restaurantName;
  final double? billAmount;

  const PlatformWebViewScreen({
    super.key,
    required this.platformKey,
    required this.mode,
    this.initialUrl,
    this.restaurantName,
    this.billAmount,
  });

  /// Parses payee and amount fields from a `upi://pay?...` URI for in-app confirmation.
  static ({String? payeeVpa, String? payeeName, String? amount, String? note}) parseUpiDetails(Uri uri) {
    final q = uri.queryParameters;
    final pa = q['pa']?.trim();
    final pn = q['pn']?.trim();
    final am = q['am']?.trim();
    final tn = q['tn']?.trim();
    return (
      payeeVpa: (pa != null && pa.isNotEmpty) ? pa : null,
      payeeName: (pn != null && pn.isNotEmpty) ? pn : null,
      amount: (am != null && am.isNotEmpty) ? am : null,
      note: (tn != null && tn.isNotEmpty) ? tn : null,
    );
  }

  @override
  State<PlatformWebViewScreen> createState() => _PlatformWebViewScreenState();
}

class _PlatformWebViewScreenState extends State<PlatformWebViewScreen>
    with WidgetsBindingObserver {
  late final PlatformWebConfig _config;
  late final WebViewController _controller;

  Timer? _pollTimer;
  double _progress = 0.0;
  String _currentUrl = '';
  bool _canGoBack = false;
  bool _syncDetected = false;
  bool _txConfirmed = false;
  bool _autoClosing = false;
  bool _pendingResetHandled = false;
  bool _visitedSyncUrl = false;
  bool _launchedExternalPayment = false;
  bool _userSteppedBack = false;
  bool _isInspecting = false;
  DateTime? _lastUserTapAt;
  int _transientRetries = 0;

  double? _creditsBefore;
  double? _syncedCredits;
  String? _syncedMembership;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.clearSnackBars();
    });
    _config = PlatformSessionService.configFor(widget.platformKey) ??
        PlatformSessionService.configs['district']!;

    final startUrl = widget.initialUrl ??
        PlatformSessionService.resolveWebUrl(
          platformKey: _config.key,
          mode: widget.mode,
        );
    _currentUrl = startUrl;

    _loadInitialCredits();

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(PlatformSessionService.mobileUserAgent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (!mounted) return;
            setState(() => _progress = p / 100.0);
          },
          onUrlChange: (change) {
            final u = change.url;
            if (u != null && u.isNotEmpty && mounted) {
              setState(() => _currentUrl = u);
              unawaited(_inspectPage(u));
            }
          },
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() => _currentUrl = url);
          },
          onPageFinished: (url) async {
            if (!mounted) return;
            _currentUrl = url;
            _canGoBack = await _controller.canGoBack();

            if (!_pendingResetHandled) {
              _pendingResetHandled = true;
              final needsReset = await PlatformSessionService.consumePendingReset(_config.key);
              if (needsReset) {
                await _controller.runJavaScript(PlatformSessionService.domainStorageResetJs);
                await _controller.reload();
                return;
              }
            }

            if (_config.key == 'magicpin' && _transientRetries < 2) {
              try {
                final bodySample = await _controller.runJavaScriptReturningResult(
                  'document.body ? document.body.innerText.slice(0, 140) : ""',
                );
                if (bodySample.toString().toLowerCase().contains('temporarily unavailable')) {
                  _transientRetries++;
                  Future.delayed(const Duration(milliseconds: 1800), () {
                    if (mounted) _controller.reload();
                  });
                  return;
                }
              } catch (_) {}
            }

            try {
              await _controller.runJavaScript(PlatformSessionService.hideAppUpsellBannerJs);
              if (widget.mode != PlatformWebMode.connect) {
                // Ensure payment popups (window.open / target="_blank") navigate cleanly inside WebView.
                await _controller.runJavaScript(r'''
                  (function() {
                    try {
                      if (!window.__pbWindowOpenPatched) {
                        window.__pbWindowOpenPatched = true;
                        var origOpen = window.open;
                        window.open = function(u) {
                          if (u && typeof u === 'string' && !/^javascript:/i.test(u)) {
                            window.location.href = u;
                            return window;
                          }
                          return origOpen ? origOpen.apply(window, arguments) : null;
                        };
                      }
                      var links = document.querySelectorAll('a[target="_blank"]');
                      for (var i = 0; i < links.length; i++) {
                        links[i].setAttribute('target', '_self');
                      }
                    } catch (_) {}
                  })();
                ''');
                if (widget.mode == PlatformWebMode.payBill &&
                    widget.billAmount != null &&
                    widget.billAmount! > 0) {
                  final prefillJs = PlatformSessionService.buildBillPrefillScript(
                    _config.key,
                    widget.billAmount!,
                    allowAutoClick: !_userSteppedBack,
                  );
                  if (prefillJs.isNotEmpty) {
                    await _controller.runJavaScript(prefillJs);
                  }
                }
              }
            } catch (_) {}

            await _inspectPage(url);
            if (mounted) setState(() {});
          },
          onNavigationRequest: (request) async {
            final url = request.url;
            final parsed = Uri.tryParse(url);
            if (parsed != null) {
              if (PlatformSessionService.isPaymentOrDialerUri(parsed)) {
                if (parsed.scheme.toLowerCase() == 'upi') {
                  unawaited(_promptAndLaunchUpi(parsed, url));
                  return NavigationDecision.prevent;
                }
                _launchedExternalPayment = true;
                await _launchExternalScheme(url);
                return NavigationDecision.prevent;
              }
              if (widget.mode != PlatformWebMode.connect) {
                final userAppUrl = PlatformSessionService.resolveUserTriggeredAppUrl(parsed);
                if (userAppUrl != null) {
                  final recentTap = _lastUserTapAt != null &&
                      DateTime.now().difference(_lastUserTapAt!).inSeconds <= 10;
                  if (recentTap) {
                    _launchedExternalPayment = true;
                    await _launchExternalScheme(userAppUrl, rawOriginal: url);
                    return NavigationDecision.prevent;
                  }
                }
              }
              if (PlatformSessionService.isBlockedAppHijackUri(parsed)) {
                return NavigationDecision.prevent;
              }
              if (!PlatformSessionService.isAllowedPlatformHost(_config.key, parsed)) {
                try {
                  await launchUrl(parsed, mode: LaunchMode.externalApplication);
                } catch (_) {}
                return NavigationDecision.prevent;
              }
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(Uri.parse(startUrl));

    // Poll periodically so SPA OTP transitions / React hydration are caught immediately
    _pollTimer = Timer.periodic(const Duration(milliseconds: 750), (_) {
      if (!mounted || _autoClosing) return;
      unawaited(_inspectPage(_currentUrl));
    });
  }

  Future<void> _loadInitialCredits() async {
    try {
      final accs = await AccountStorageService.loadAccounts();
      _creditsBefore = accs[_config.key]?.availableCredits;
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _launchedExternalPayment && mounted) {
      _launchedExternalPayment = false;
      Future.delayed(const Duration(milliseconds: 600), () {
        if (!mounted) return;
        unawaited(_inspectPage(_currentUrl));
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    super.dispose();
  }

  static const MethodChannel _nativeChannel = MethodChannel('com.pricebite/share_receiver');

  Future<void> _promptAndLaunchUpi(Uri uri, String rawUrl) async {
    final approved = await _confirmUpiLaunch(uri);
    if (!approved || !mounted) return;
    _launchedExternalPayment = true;
    await _launchExternalScheme(rawUrl);
  }

  Future<bool> _confirmUpiLaunch(Uri uri) async {
    if (!mounted) return false;
    final info = PlatformWebViewScreen.parseUpiDetails(uri);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cancelColor = isDark ? const Color(0xFF4ADE80) : const Color(0xFF0D8F4F);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm UPI Payment'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_config.name} wants to open your UPI app with these details:',
              style: const TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            if (info.payeeName != null)
              Text('Payee: ${info.payeeName}', style: const TextStyle(fontWeight: FontWeight.w700)),
            if (info.payeeVpa != null)
              Text('UPI ID: ${info.payeeVpa}', style: const TextStyle(fontSize: 13)),
            if (info.amount != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Amount: ₹${info.amount}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            if (info.note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Note: ${info.note}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: TextButton.styleFrom(foregroundColor: cancelColor),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF0D8F4F),
              foregroundColor: Colors.white,
            ),
            child: const Text('Open UPI App'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _launchExternalScheme(String rawUrl, {String? rawOriginal}) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return;

    // On Android, dispatch exact-case deep links (`magicpin://walletRecharge?...`) and full
    // `intent://...#Intent;package=...;end` URIs natively without Dart Uri host lowercasing.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final ok = await _nativeChannel.invokeMethod<bool>(
          'launchExternalUri',
          {'url': trimmed},
        );
        if (ok == true) return;
      } catch (_) {}
    }

    final resolved = PlatformSessionService.resolveExternalUri(trimmed);
    if (resolved == null) return;
    try {
      final launched = await launchUrl(resolved, mode: LaunchMode.externalApplication);
      if (!launched) {
        final fallback = PlatformSessionService.extractIntentFallbackUri(rawOriginal ?? trimmed);
        if (fallback != null && mounted) {
          await _controller.loadRequest(fallback);
          return;
        }
        if (mounted) {
          final isApp = PlatformSessionService.isPlatformAppScheme(resolved.scheme);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                isApp
                    ? 'Could not open ${_config.name} app — check that it is installed'
                    : 'Could not open UPI / payment app for ${resolved.scheme}://',
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _inspectPage(String url) async {
    if (!mounted || _isInspecting) return;
    _isInspecting = true;
    try {
      final canGoBack = await _controller.canGoBack();
      if (canGoBack != _canGoBack && mounted) {
        setState(() => _canGoBack = canGoBack);
      }
      final res = await _controller.runJavaScriptReturningResult(
        PlatformSessionService.buildInspectionScript(_config.key),
      );
      final snap = PlatformSessionService.parseInspectionResult(res);

      if (widget.mode != PlatformWebMode.connect) {
        final txRes = await _controller.runJavaScriptReturningResult(
          PlatformSessionService.buildTransactionWatchScript(),
        );
        if (PlatformSessionService.parseTransactionConfirmed(txRes)) {
          _txConfirmed = true;
        }
      }

      if (snap != null && snap.loggedIn) {
        await PlatformSessionService.applySyncedSnapshot(_config.key, snap);
        if (!mounted) return;

        setState(() {
          _syncDetected = true;
          if (snap.credits != null) _syncedCredits = snap.credits;
          if (snap.membership != null) _syncedMembership = snap.membership;
        });

        if (widget.mode == PlatformWebMode.connect && !_autoClosing) {
          // On Swiggy root home right after OTP, briefly hop to syncUrl once for Swiggy One / wallet
          if (_config.key == 'swiggy' &&
              !_visitedSyncUrl &&
              !url.contains('/my-account') &&
              snap.membership == null &&
              snap.credits == null) {
            _visitedSyncUrl = true;
            await _controller.loadRequest(Uri.parse(_config.syncUrl));
            Future.delayed(const Duration(milliseconds: 2200), _triggerAutoCloseIfConnected);
            return;
          }
          _triggerAutoCloseIfConnected();
        }
      }
    } catch (_) {
    } finally {
      _isInspecting = false;
    }
  }

  void _triggerAutoCloseIfConnected() {
    if (!mounted || _autoClosing || !_syncDetected) return;
    _autoClosing = true;
    _pollTimer?.cancel();
    Future.delayed(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      _popWithOutcome();
    });
  }

  Future<void> _popWithOutcome() async {
    final accs = await AccountStorageService.loadAccounts();
    final latestCredits = _syncedCredits ?? accs[_config.key]?.availableCredits;
    if (!mounted) return;
    Navigator.pop(
      context,
      PlatformWebOutcome(
        connected: _syncDetected,
        confirmedTransaction: _txConfirmed,
        creditsBefore: _creditsBefore,
        creditsAfter: latestCredits,
        membership: _syncedMembership,
      ),
    );
  }

  Future<void> _disconnectThisPlatform() async {
    await _controller.runJavaScript(PlatformSessionService.domainStorageResetJs);
    await PlatformSessionService.disconnectPlatform(_config.key);
    final accs = await AccountStorageService.loadAccounts();
    if (mounted) {
      setState(() {
        _syncDetected = accs[_config.key]?.isLoggedIn ?? false;
        _syncedCredits = null;
        _syncedMembership = null;
        _autoClosing = false;
      });
      await _controller.reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isConnect = widget.mode == PlatformWebMode.connect;
    final titleText = switch (widget.mode) {
      PlatformWebMode.connect => 'Connect ${_config.name}',
      PlatformWebMode.bookSeat => 'Book Seats • ${widget.restaurantName ?? _config.name}',
      PlatformWebMode.payBill => 'Pay Bill • ${widget.restaurantName ?? _config.name}',
    };

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          _userSteppedBack = true;
          await _controller.goBack();
          final canGoBack = await _controller.canGoBack();
          if (mounted) setState(() => _canGoBack = canGoBack);
          return;
        }
        await _popWithOutcome();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Close',
            onPressed: _popWithOutcome,
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                titleText,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Row(
                children: [
                  const Icon(Icons.lock_outline, size: 11, color: AppTheme.cheapestGreen),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      Uri.tryParse(_currentUrl)?.host ?? _config.name,
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            if (_canGoBack)
              IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                tooltip: 'Back',
                onPressed: () async {
                  if (await _controller.canGoBack()) {
                    _userSteppedBack = true;
                    await _controller.goBack();
                    final canGoBack = await _controller.canGoBack();
                    if (mounted) setState(() => _canGoBack = canGoBack);
                  }
                },
              ),
            IconButton(
              icon: const Icon(Icons.refresh, size: 20),
              tooltip: 'Reload',
              onPressed: () => _controller.reload(),
            ),
            if (isConnect && _syncDetected)
              IconButton(
                icon: const Icon(Icons.logout_rounded, size: 20),
                tooltip: 'Disconnect ${_config.name}',
                onPressed: _disconnectThisPlatform,
              ),
          ],
          bottom: _progress > 0 && _progress < 1
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(
                    value: _progress,
                    color: _config.color,
                    minHeight: 3,
                  ),
                )
              : null,
        ),
        body: Column(
          children: [
            if (isConnect)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: _syncDetected
                    ? AppTheme.cheapestGreen.withValues(alpha: 0.12)
                    : _config.color.withValues(alpha: 0.08),
                child: Row(
                  children: [
                    Icon(
                      _syncDetected ? Icons.check_circle_rounded : Icons.shield_outlined,
                      size: 16,
                      color: _syncDetected ? AppTheme.cheapestGreen : _config.color,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _syncDetected
                            ? 'Signed in & synced!${_syncedCredits != null ? ' • ₹${_syncedCredits!.round()} pts' : ''}${_syncedMembership != null ? ' • $_syncedMembership' : ''} Returning...'
                            : 'Sign in on ${_config.name} — PriceBite detects login automatically.',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _syncDetected ? AppTheme.cheapestGreen : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Listener(
                onPointerDown: (_) => _lastUserTapAt = DateTime.now(),
                child: WebViewWidget(controller: _controller),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
