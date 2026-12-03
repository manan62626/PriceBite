import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../screens/platform_webview_screen.dart';
import 'platform_session_service.dart';

class AppLauncherService {
  /// Map of known app schemes and fallback web URLs
  static const Map<String, _PlatformConfig> _platforms = {
    'district': _PlatformConfig(
      appScheme: 'district://pay',
      fallbackUrl: 'https://www.district.in',
      altScheme: 'zomato://dining',
    ),
    'swiggy': _PlatformConfig(
      appScheme: 'swiggy://dineout',
      fallbackUrl: 'https://www.swiggy.com/dineout',
    ),
    'eazydiner': _PlatformConfig(
      appScheme: 'eazydiner://pay',
      fallbackUrl: 'https://www.eazydiner.com',
    ),
    'magicpin': _PlatformConfig(
      appScheme: 'magicpin://paybill',
      fallbackUrl: 'https://magicpin.in',
      altScheme: 'magicpin://launchapp',
    ),
  };

  /// Launches the platform app if installed, otherwise opens its website.
  static Future<bool> openPlatform(String platformName) async {
    final key = _normalizeKey(platformName);
    final config = _platforms[key];

    if (config == null) return false;

    // 1. Try primary app scheme
    try {
      final schemeUri = Uri.parse(config.appScheme);
      if (await canLaunchUrl(schemeUri)) {
        return await launchUrl(schemeUri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {}

    // 2. Try alternate scheme if any (e.g. zomato for district)
    if (config.altScheme != null) {
      try {
        final altUri = Uri.parse(config.altScheme!);
        if (await canLaunchUrl(altUri)) {
          return await launchUrl(altUri, mode: LaunchMode.externalApplication);
        }
      } catch (_) {}
    }

    // 3. Fallback to website
    try {
      final webUri = Uri.parse(config.fallbackUrl);
      return await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Opens Table Booking right inside PriceBite's in-app official WebView (all 4 platforms).
  static Future<void> openPlatformBookSeat({
    required BuildContext context,
    required String platformKey,
    required String platformName,
    required String webUrl,
    String? restaurantName,
  }) async {
    final targetUrl = PlatformSessionService.resolveWebUrl(
      platformKey: platformKey,
      mode: PlatformWebMode.bookSeat,
      restaurantWebUrl: webUrl,
    );
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlatformWebViewScreen(
          platformKey: platformKey,
          mode: PlatformWebMode.bookSeat,
          initialUrl: targetUrl,
          restaurantName: restaurantName ?? platformName,
        ),
      ),
    );
  }

  /// Opens Pay Bill checkout:
  /// - EazyDiner PayEazy works directly inside PriceBite WebView (with UPI handoff).
  /// - District, Swiggy Dineout, and Magicpin require their official native app for bill pay;
  ///   falls back cleanly with an option to open Table Booking inside PriceBite.
  static Future<bool> openPlatformPayBill({
    required BuildContext context,
    required String platformName,
    required String deepLinkUrl,
    required String webFallbackUrl,
    String? platformKey,
    String? restaurantName,
  }) async {
    final normKey = _normalizeKey(platformKey ?? platformName);
    final config = PlatformSessionService.configFor(normKey);

    if (config != null && config.supportsWebPayBill) {
      final targetUrl = PlatformSessionService.resolveWebUrl(
        platformKey: normKey,
        mode: PlatformWebMode.payBill,
        restaurantWebUrl: webFallbackUrl,
      );
      if (context.mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlatformWebViewScreen(
              platformKey: normKey,
              mode: PlatformWebMode.payBill,
              initialUrl: targetUrl,
              restaurantName: restaurantName ?? platformName,
            ),
          ),
        );
      }
      return true;
    }

    bool launched = false;

    // 1. Try restaurant native deep link first
    if (deepLinkUrl.isNotEmpty) {
      final deepUri = Uri.tryParse(deepLinkUrl);
      if (deepUri != null) {
        try {
          launched = await launchUrl(
            deepUri,
            mode: LaunchMode.externalNonBrowserApplication,
          );
        } catch (_) {
          launched = false;
        }
        if (!launched) {
          try {
            launched = await launchUrl(
              deepUri,
              mode: LaunchMode.externalApplication,
            );
          } catch (_) {
            launched = false;
          }
        }
      }
    }

    if (context.mounted) {
      if (launched) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Opening $platformName app to pay bill...'),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF0D8F4F),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Pay Bill requires the $platformName app — table booking works right here.',
              ),
              duration: const Duration(seconds: 4),
              behavior: SnackBarBehavior.floating,
              action: SnackBarAction(
                label: 'Book Here',
                onPressed: () {
                  openPlatformBookSeat(
                    context: context,
                    platformKey: normKey,
                    platformName: platformName,
                    webUrl: webFallbackUrl,
                    restaurantName: restaurantName,
                  );
                },
              ),
            ),
          );
      }
    }

    return launched;
  }

  static String _normalizeKey(String input) {
    final lower = input.toLowerCase();
    if (lower.contains('district') || lower.contains('zomato')) return 'district';
    if (lower.contains('swiggy') || lower.contains('dineout')) return 'swiggy';
    if (lower.contains('eazy') || lower.contains('diner')) return 'eazydiner';
    if (lower.contains('magic')) return 'magicpin';
    return lower;
  }
}

class _PlatformConfig {
  final String appScheme;
  final String fallbackUrl;
  final String? altScheme;

  const _PlatformConfig({
    required this.appScheme,
    required this.fallbackUrl,
    this.altScheme,
  });
}
