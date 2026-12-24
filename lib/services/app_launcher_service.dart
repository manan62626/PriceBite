import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../screens/platform_webview_screen.dart';
import 'platform_session_service.dart';

class AppLauncherService {
  static const MethodChannel _nativeChannel = MethodChannel('com.pricebite/share_receiver');

  /// Launches Table Booking (`Book Seats`) across all 4 platforms.
  /// On Android, Magicpin prefers the native store deeplink (`magicpin://profilemerchant?userId=...`)
  /// because Magicpin's signed-in mobile webview hides the `Book & Save` widget; falls back to
  /// in-app WebView cleanly when the native app is unavailable.
  static Future<PlatformWebOutcome?> openPlatformBookSeat({
    required BuildContext context,
    required String platformKey,
    required String platformName,
    required String webUrl,
    String? deepLinkUrl,
    String? restaurantName,
    bool forceWebView = false,
  }) async {
    final normKey = PlatformSessionService.normalizeKey(platformKey);
    final rawDeepLink = (deepLinkUrl ?? '').trim();
    if (!forceWebView &&
        normKey == 'magicpin' &&
        rawDeepLink.startsWith('magicpin://') &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      try {
        final ok = await _nativeChannel.invokeMethod<bool>(
          'launchExternalUri',
          {'url': rawDeepLink},
        );
        if (ok == true) {
          return const PlatformWebOutcome(
            connected: true,
            launchedNativeApp: true,
          );
        }
      } catch (_) {}
    }
    final targetUrl = PlatformSessionService.resolveWebUrl(
      platformKey: normKey,
      mode: PlatformWebMode.bookSeat,
      restaurantWebUrl: webUrl,
    );
    if (!context.mounted) return null;
    return Navigator.push<PlatformWebOutcome>(
      context,
      MaterialPageRoute(
        builder: (_) => PlatformWebViewScreen(
          platformKey: normKey,
          mode: PlatformWebMode.bookSeat,
          initialUrl: targetUrl,
          restaurantName: restaurantName ?? platformName,
        ),
      ),
    );
  }

  /// Launches the platform in-app WebView for Walk-in checkout (`Pay Bill`) across all 4 platforms,
  /// handling UPI payment handoffs cleanly and tracking post-checkout credit updates.
  static Future<PlatformWebOutcome?> openPlatformPayBill({
    required BuildContext context,
    required String platformName,
    required String deepLinkUrl,
    required String webFallbackUrl,
    String? platformKey,
    String? restaurantName,
    double? billAmount,
  }) async {
    final normKey = PlatformSessionService.normalizeKey(platformKey ?? platformName);
    final targetUrl = PlatformSessionService.resolveWebUrl(
      platformKey: normKey,
      mode: PlatformWebMode.payBill,
      restaurantWebUrl: webFallbackUrl,
    );
    if (!context.mounted) return null;
    return Navigator.push<PlatformWebOutcome>(
      context,
      MaterialPageRoute(
        builder: (_) => PlatformWebViewScreen(
          platformKey: normKey,
          mode: PlatformWebMode.payBill,
          initialUrl: targetUrl,
          restaurantName: restaurantName ?? platformName,
          billAmount: billAmount,
        ),
      ),
    );
  }
}
