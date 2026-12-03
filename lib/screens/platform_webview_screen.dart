import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../services/account_storage_service.dart';
import '../services/platform_session_service.dart';
import '../theme/app_theme.dart';

/// In-app official browser view for connecting platforms, booking tables right inside
/// PriceBite, or completing EazyDiner PayEazy checkout with local session cookies & UPI handoff.
class PlatformWebViewScreen extends StatefulWidget {
  final String platformKey;
  final PlatformWebMode mode;
  final String? initialUrl;
  final String? restaurantName;

  const PlatformWebViewScreen({
    super.key,
    required this.platformKey,
    required this.mode,
    this.initialUrl,
    this.restaurantName,
  });

  @override
  State<PlatformWebViewScreen> createState() => _PlatformWebViewScreenState();
}

class _PlatformWebViewScreenState extends State<PlatformWebViewScreen> {
  late final PlatformWebConfig _config;
  late final WebViewController _controller;
  double _progress = 0.0;
  String _currentUrl = '';
  bool _canGoBack = false;
  bool _syncDetected = false;
  double? _syncedCredits;
  String? _syncedMembership;
  bool _pendingResetHandled = false;

  @override
  void initState() {
    super.initState();
    _config = PlatformSessionService.configFor(widget.platformKey) ??
        PlatformSessionService.configs['district']!;

    final startUrl = widget.initialUrl ??
        PlatformSessionService.resolveWebUrl(
          platformKey: _config.key,
          mode: widget.mode,
        );
    _currentUrl = startUrl;

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (!mounted) return;
            setState(() => _progress = p / 100.0);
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

            await _inspectAndSync(url);
            if (mounted) setState(() {});
          },
          onNavigationRequest: (request) async {
            final url = request.url;
            final parsed = Uri.tryParse(url);
            if (parsed != null && PlatformSessionService.isExternalAppUri(parsed)) {
              await _launchExternalScheme(url);
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(Uri.parse(startUrl));
  }

  Future<void> _launchExternalScheme(String rawUrl) async {
    final resolved = PlatformSessionService.resolveExternalUri(rawUrl);
    if (resolved == null) return;
    try {
      final launched = await launchUrl(resolved, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open payment or partner app for ${resolved.scheme}://'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _inspectAndSync(String url) async {
    try {
      final script = PlatformSessionService.buildInspectionScript(_config.key);
      final res = await _controller.runJavaScriptReturningResult(script);
      final snap = PlatformSessionService.parseInspectionResult(res);
      if (snap != null && snap.loggedIn) {
        await PlatformSessionService.applySyncedSnapshot(_config.key, snap);
        if (!mounted) return;
        setState(() {
          _syncDetected = true;
          if (snap.credits != null) _syncedCredits = snap.credits;
          if (snap.membership != null) _syncedMembership = snap.membership;
        });
      }
    } catch (_) {}
  }

  Future<void> _confirmConnectedAndClose() async {
    await _inspectAndSync(_currentUrl);
    if (!_syncDetected) {
      await PlatformSessionService.applySyncedSnapshot(
        _config.key,
        PlatformSyncSnapshot(
          loggedIn: true,
          credits: _syncedCredits,
          membership: _syncedMembership,
        ),
        forceConnected: true,
      );
    }
    if (!mounted) return;
    Navigator.pop(context, true);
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
      });
      await _controller.reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isConnect = widget.mode == PlatformWebMode.connect;
    final titleText = switch (widget.mode) {
      PlatformWebMode.connect => 'Connect ${_config.name}',
      PlatformWebMode.bookSeat => 'Book Table • ${widget.restaurantName ?? _config.name}',
      PlatformWebMode.payBill => 'Pay Bill • ${widget.restaurantName ?? _config.name}',
    };

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          await _controller.goBack();
          return;
        }
        if (context.mounted) Navigator.pop(context, _syncDetected);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: Icon(_canGoBack ? Icons.arrow_back : Icons.close),
            tooltip: _canGoBack ? 'Back' : 'Close',
            onPressed: () async {
              if (await _controller.canGoBack()) {
                await _controller.goBack();
                _canGoBack = await _controller.canGoBack();
                if (mounted) setState(() {});
              } else if (context.mounted) {
                Navigator.pop(context, _syncDetected);
              }
            },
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
            if (isConnect)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.cheapestGreen,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    minimumSize: const Size(0, 32),
                  ),
                  onPressed: _confirmConnectedAndClose,
                  child: Text(
                    _syncDetected ? 'Synced ✓' : 'Done',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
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
                    ? AppTheme.cheapestGreen.withValues(alpha: 0.1)
                    : _config.color.withValues(alpha: 0.08),
                child: Row(
                  children: [
                    Icon(
                      _syncDetected ? Icons.verified_user_rounded : Icons.shield_outlined,
                      size: 16,
                      color: _syncDetected ? AppTheme.cheapestGreen : _config.color,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _syncDetected
                            ? 'Signed in cleanly on official site${_syncedCredits != null ? ' • Synced ${_syncedCredits!.round()} pts' : ''}${_syncedMembership != null ? ' • $_syncedMembership' : ''}'
                            : 'Official website login — stays on this phone. Tap Done after OTP.',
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
              child: WebViewWidget(controller: _controller),
            ),
          ],
        ),
      ),
    );
  }
}
