import 'dart:async';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../core/logger.dart';
import '../core/models.dart';
import '../services/account_storage_service.dart';
import '../services/platform_session_service.dart';

/// Invisible offscreen WebView runner hosted in MainShell (`main.dart`) that
/// silently syncs connected platform sessions, memberships (One / Prime), and
/// point/wallet balances (EazyPoints, magicPoints, Swiggy DineCash) on app launch.
class StartupPlatformSyncHost extends StatefulWidget {
  final Widget child;
  const StartupPlatformSyncHost({super.key, required this.child});

  @override
  State<StartupPlatformSyncHost> createState() => _StartupPlatformSyncHostState();
}

class _StartupPlatformSyncHostState extends State<StartupPlatformSyncHost> {
  WebViewController? _controller;
  String? _activeKey;
  Completer<void>? _currentCompleter;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 1100), _runStartupSync);
  }

  @override
  void dispose() {
    _disposed = true;
    if (_currentCompleter != null && !_currentCompleter!.isCompleted) {
      _currentCompleter!.complete();
    }
    super.dispose();
  }

  Future<void> _runStartupSync() async {
    if (_disposed || !mounted) return;
    final accounts = await AccountStorageService.loadAccounts();
    final connectedKeys = accounts.entries
        .where((e) => e.value.isLoggedIn)
        .map((e) => e.key)
        .toList();
    if (connectedKeys.isEmpty) return;

    for (final key in connectedKeys) {
      if (_disposed || !mounted) break;
      final cfg = PlatformSessionService.configFor(key);
      if (cfg == null) continue;
      await _syncSinglePlatform(cfg);
    }

    if (!_disposed && mounted) {
      setState(() {
        _controller = null;
        _activeKey = null;
      });
    }
  }

  Future<void> _syncSinglePlatform(PlatformWebConfig cfg) async {
    if (WebViewPlatform.instance == null) return;
    final comp = Completer<void>();
    _currentCompleter = comp;
    Timer? guard;

    try {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(PlatformSessionService.mobileUserAgent)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (req) {
              final uri = Uri.tryParse(req.url);
              if (uri != null && PlatformSessionService.isBlockedAppHijackUri(uri)) {
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
            onPageFinished: (_) async {
              // Give SPAs 900ms after initial DOM ready to hydrate balances
              await Future.delayed(const Duration(milliseconds: 900));
              if (_disposed || !mounted || _activeKey != cfg.key) {
                if (!comp.isCompleted) comp.complete();
                return;
              }
              try {
                final res = await _controller?.runJavaScriptReturningResult(
                  PlatformSessionService.buildInspectionScript(cfg.key),
                );
                final snap = PlatformSessionService.parseInspectionResult(res);
                if (snap != null && snap.loggedIn) {
                  await PlatformSessionService.applySyncedSnapshot(cfg.key, snap);
                }
              } catch (_) {}
              if (!comp.isCompleted) comp.complete();
            },
          ),
        );

      if (!mounted || _disposed) return;
      setState(() {
        _activeKey = cfg.key;
        _controller = ctrl;
      });

      guard = Timer(const Duration(seconds: 6), () {
        if (!comp.isCompleted) comp.complete();
      });
      await ctrl.loadRequest(Uri.parse(cfg.syncUrl));
      await comp.future;
    } catch (_) {
      if (!comp.isCompleted) comp.complete();
    } finally {
      guard?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_controller != null)
          Positioned(
            left: 0,
            top: 0,
            width: 2,
            height: 2,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.01,
                child: WebViewWidget(controller: _controller!),
              ),
            ),
          ),
      ],
    );
  }
}

/// Runs on-demand inside LiveCompareScreen when a user opens a specific restaurant,
/// inspecting each linked platform page in an invisible 2x2px WebView using saved
/// session cookies to verify Pay Bill / Book Seats availability, rendered discounts,
/// bank offers, and convenience fees.
class BackgroundVenueWebVerifier extends StatefulWidget {
  final Map<String, String> platformUrls;
  final bool isBooking;
  final bool hasSwiggyOne;
  final double billAmount;
  final DateTime? targetDate;
  final int guests;
  final BookingSlot bookingSlot;
  final Map<String, int> retryNonces;
  final void Function(String platformKey, WebVenueLiveState state) onVenueVerified;
  final ValueChanged<String>? onVenueTimedOut;

  const BackgroundVenueWebVerifier({
    super.key,
    required this.platformUrls,
    this.isBooking = false,
    this.hasSwiggyOne = false,
    this.billAmount = 1500.0,
    this.targetDate,
    this.guests = 2,
    this.bookingSlot = BookingSlot.all,
    this.retryNonces = const {},
    required this.onVenueVerified,
    this.onVenueTimedOut,
  });

  /// Builds a deduplication signature for background WebView verification.
  /// Excludes [billAmount] in Pre-book mode so editing the bill never reloads booking pages.
  @visibleForTesting
  static String buildSignature({
    required String url,
    required bool isBooking,
    required bool hasSwiggyOne,
    required double billAmount,
    required String dateIso,
    required int guests,
    required BookingSlot bookingSlot,
    int retryNonce = 0,
  }) {
    final billKey = isBooking ? 'bk' : '${billAmount.round()}';
    return '$url|$isBooking|$hasSwiggyOne|$billKey|$dateIso|$guests|${bookingSlot.name}|$retryNonce';
  }

  @override
  State<BackgroundVenueWebVerifier> createState() => _BackgroundVenueWebVerifierState();
}

class _BackgroundVenueWebVerifierState extends State<BackgroundVenueWebVerifier> {
  final Map<String, WebViewController> _controllers = {};
  final Map<String, String> _activeSignatures = {};
  final Map<String, String> _runningInspectSigs = {};
  final Map<String, WebVenueLiveState> _lastLoadedStates = {};
  final Set<String> _completedKeys = {};
  final Map<String, Timer> _timers = {};
  final Map<String, Timer> _fallbackStartTimers = {};
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _startVerifications();
  }

  String get _dateIso {
    final d = widget.targetDate ?? DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  void didUpdateWidget(covariant BackgroundVenueWebVerifier oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.platformUrls.toString() != widget.platformUrls.toString() ||
        oldWidget.isBooking != widget.isBooking ||
        oldWidget.hasSwiggyOne != widget.hasSwiggyOne ||
        (!widget.isBooking && oldWidget.billAmount.round() != widget.billAmount.round()) ||
        oldWidget.guests != widget.guests ||
        oldWidget.bookingSlot != widget.bookingSlot ||
        oldWidget.retryNonces.toString() != widget.retryNonces.toString() ||
        oldWidget.targetDate?.year != widget.targetDate?.year ||
        oldWidget.targetDate?.month != widget.targetDate?.month ||
        oldWidget.targetDate?.day != widget.targetDate?.day) {
      _startVerifications();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    for (final t in _fallbackStartTimers.values) {
      t.cancel();
    }
    _fallbackStartTimers.clear();
    super.dispose();
  }

  Future<void> _inspectCtrl(String key, String sig, WebViewController ctrl, int attempt) async {
    if (_disposed || !mounted || _completedKeys.contains(key) || _activeSignatures[key] != sig) {
      return;
    }
    WebVenueLiveState? state;
    try {
      // Step 1: advance from restaurant home page to the live payment or booking date/slot page.
      if (!widget.isBooking && widget.billAmount > 0 && attempt <= 1 && key != 'district') {
        final prefillJs = PlatformSessionService.buildBillPrefillScript(
          key,
          widget.billAmount,
          allowAutoClick: true,
        );
        if (prefillJs.isNotEmpty) {
          try {
            await ctrl.runJavaScript(prefillJs);
          } catch (e) {
            appLog('WebVerifier', 'bill prefill JS failed ($key)', e);
          }
          await Future.delayed(const Duration(milliseconds: 900));
        }
      } else if (widget.isBooking && attempt <= 7 && key == 'district') {
        try {
          await ctrl.runJavaScript(
            PlatformSessionService.buildBookingNavigateScript(
              key,
              targetDateIso: _dateIso,
              guests: widget.guests,
              targetSlot: widget.bookingSlot.name,
            ),
          );
        } catch (e) {
          appLog('WebVerifier', 'booking navigate JS failed ($key)', e);
        }
        await Future.delayed(const Duration(milliseconds: 700));
      }

      if (_disposed || !mounted || _completedKeys.contains(key) || _activeSignatures[key] != sig) {
        return;
      }

      try {
        final raw = await ctrl.runJavaScriptReturningResult(
          PlatformSessionService.buildVenueInspectionScript(
            key,
            isBooking: widget.isBooking,
            hasSwiggyOne: widget.hasSwiggyOne,
            billAmount: widget.billAmount,
            targetDateIso: _dateIso,
            guests: widget.guests,
            targetSlot: widget.bookingSlot.name,
          ),
        );
        state = PlatformSessionService.parseVenueInspectionResult(key, raw);
      } catch (e) {
        appLog('WebVerifier', 'venue inspect JS failed ($key)', e);
        state = null;
      }
      if (_disposed || !mounted || _activeSignatures[key] != sig) return;
      if (state != null && state.loaded) {
        _lastLoadedStates[key] = state;
      }
      final waitingForCheckout = !widget.isBooking &&
          key != 'district' &&
          state != null &&
          !state.retrievedFromPaymentPage &&
          !state.isUnavailable &&
          attempt < 3;
      final waitingForBookingPage = widget.isBooking &&
          key == 'district' &&
          state != null &&
          !state.retrievedFromPaymentPage &&
          !state.isUnavailable &&
          attempt < 7;
      if (state != null && state.loaded && !waitingForCheckout && !waitingForBookingPage) {
        _completedKeys.add(key);
        _runningInspectSigs.remove(key);
        _lastLoadedStates.remove(key);
        _timers.remove(key)?.cancel();
        _fallbackStartTimers.remove(key)?.cancel();
        widget.onVenueVerified(key, state);
        if (mounted) {
          setState(() => _controllers.remove(key));
        }
        return;
      }
      final maxAttempts = (widget.isBooking && key == 'district') ? 8 : 4;
      if (attempt < maxAttempts) {
        Future.delayed(
          Duration(milliseconds: (widget.isBooking && key == 'district') ? 900 : 1300),
          () {
            unawaited(_inspectCtrl(key, sig, ctrl, attempt + 1));
          },
        );
      } else if (state != null && state.loaded) {
        _completedKeys.add(key);
        _runningInspectSigs.remove(key);
        _lastLoadedStates.remove(key);
        _timers.remove(key)?.cancel();
        _fallbackStartTimers.remove(key)?.cancel();
        widget.onVenueVerified(key, state);
        if (mounted) {
          setState(() => _controllers.remove(key));
        }
      } else {
        final fallback = _lastLoadedStates.remove(key);
        _completedKeys.add(key);
        _runningInspectSigs.remove(key);
        _timers.remove(key)?.cancel();
        _fallbackStartTimers.remove(key)?.cancel();
        if (fallback != null) {
          widget.onVenueVerified(key, fallback);
        } else {
          widget.onVenueTimedOut?.call(key);
        }
        if (mounted) {
          setState(() => _controllers.remove(key));
        }
      }
    } catch (_) {}
  }

  void _startVerifications() {
    if (WebViewPlatform.instance == null) return;
    for (final entry in widget.platformUrls.entries) {
      final key = PlatformSessionService.normalizeKey(entry.key);
      final url = entry.value.trim();
      if (!url.startsWith('http://') && !url.startsWith('https://')) continue;
      final sig = BackgroundVenueWebVerifier.buildSignature(
        url: url,
        isBooking: widget.isBooking,
        hasSwiggyOne: widget.hasSwiggyOne,
        billAmount: widget.billAmount,
        dateIso: _dateIso,
        guests: widget.guests,
        bookingSlot: widget.bookingSlot,
        retryNonce: widget.retryNonces[key] ?? 0,
      );
      if (_activeSignatures[key] == sig &&
          (_controllers.containsKey(key) || _completedKeys.contains(key))) {
        continue;
      }

      _timers.remove(key)?.cancel();
      _fallbackStartTimers.remove(key)?.cancel();
      _completedKeys.remove(key);
      _controllers.remove(key);
      _runningInspectSigs.remove(key);
      _lastLoadedStates.remove(key);
      _activeSignatures[key] = sig;

      late final WebViewController ctrl;
      ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(PlatformSessionService.mobileUserAgent)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (req) {
              final uri = Uri.tryParse(req.url);
              if (uri != null && PlatformSessionService.isBlockedAppHijackUri(uri)) {
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
            onPageFinished: (_) async {
              _fallbackStartTimers.remove(key)?.cancel();
              if (_runningInspectSigs[key] == sig || _completedKeys.contains(key)) return;
              _runningInspectSigs[key] = sig;
              await Future.delayed(const Duration(milliseconds: 700));
              await _inspectCtrl(key, sig, ctrl, 0);
            },
          ),
        )
        ..loadRequest(Uri.parse(url));

      _controllers[key] = ctrl;
      // Start polling even if heavy trackers/analytics prevent onPageFinished from firing.
      _fallbackStartTimers[key] = Timer(const Duration(seconds: 5), () {
        if (_disposed || !mounted || _activeSignatures[key] != sig) return;
        if (_runningInspectSigs[key] == sig || _completedKeys.contains(key)) return;
        _runningInspectSigs[key] = sig;
        unawaited(_inspectCtrl(key, sig, ctrl, 0));
      });
      _timers[key] = Timer(Duration(seconds: (widget.isBooking && key == 'district') ? 26 : 14), () {
        if (_disposed || !mounted) return;
        _completedKeys.add(key);
        _runningInspectSigs.remove(key);
        _fallbackStartTimers.remove(key)?.cancel();
        final fallback = _lastLoadedStates.remove(key);
        if (fallback != null) {
          widget.onVenueVerified(key, fallback);
        } else {
          widget.onVenueTimedOut?.call(key);
        }
        setState(() => _controllers.remove(key));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_controllers.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      top: 0,
      child: IgnorePointer(
        child: Opacity(
          opacity: 0.01,
          child: SizedBox(
            width: 1,
            height: 1,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 390,
                maxWidth: 390,
                minHeight: 844,
                maxHeight: 844,
                child: Stack(
                  children: _controllers.entries
                      .map((e) => SizedBox(
                            key: ValueKey('${e.key}|${_activeSignatures[e.key] ?? ""}'),
                            width: 390,
                            height: 844,
                            child: WebViewWidget(controller: e.value),
                          ))
                      .toList(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One-off invisible WebView balance re-sync helper (used right after Pay Bill / Book Seats
/// returns, to detect any immediate points/credits update on the official website).
class BackgroundSingleSyncRunner {
  static Future<double?> syncPlatformCreditsInWidgetTree({
    required BuildContext context,
    required String platformKey,
  }) async {
    if (WebViewPlatform.instance == null) return null;
    final cfg = PlatformSessionService.configFor(platformKey);
    if (cfg == null) return null;

    final comp = Completer<double?>();
    OverlayEntry? entry;
    Timer? guard;

    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(PlatformSessionService.mobileUserAgent);

    ctrl.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (req) {
          final uri = Uri.tryParse(req.url);
          if (uri != null && PlatformSessionService.isBlockedAppHijackUri(uri)) {
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
        onPageFinished: (_) async {
          await Future.delayed(const Duration(milliseconds: 900));
          double? latestCredits;
          try {
            final res = await ctrl.runJavaScriptReturningResult(
              PlatformSessionService.buildInspectionScript(cfg.key),
            );
            final snap = PlatformSessionService.parseInspectionResult(res);
            if (snap != null && snap.loggedIn) {
              await PlatformSessionService.applySyncedSnapshot(cfg.key, snap);
              latestCredits = snap.credits;
            }
          } catch (_) {}
          if (!comp.isCompleted) comp.complete(latestCredits);
        },
      ),
    );

    if (!context.mounted) return null;
    entry = OverlayEntry(
      builder: (_) => Positioned(
        left: 0,
        top: 0,
        width: 2,
        height: 2,
        child: IgnorePointer(
          child: Opacity(opacity: 0.01, child: WebViewWidget(controller: ctrl)),
        ),
      ),
    );
    Overlay.of(context).insert(entry);

    guard = Timer(const Duration(seconds: 6), () {
      if (!comp.isCompleted) comp.complete(null);
    });
    unawaited(ctrl.loadRequest(Uri.parse(cfg.syncUrl)));

    final result = await comp.future;
    guard.cancel();
    entry.remove();
    return result;
  }
}
