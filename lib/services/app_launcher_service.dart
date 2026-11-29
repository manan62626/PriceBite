import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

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

  /// Attempts to open the platform's native app via restaurant deep link.
  /// If the app is not installed or fails, falls back to the restaurant's web page.
  static Future<bool> openPlatformPayBill({
    required BuildContext context,
    required String platformName,
    required String deepLinkUrl,
    required String webFallbackUrl,
  }) async {
    bool launched = false;

    // 1. Try deep link first if provided (prefer native app directly)
    if (deepLinkUrl.isNotEmpty) {
      final deepUri = Uri.tryParse(deepLinkUrl);
      if (deepUri != null) {
        try {
          // Attempt to open in native non-browser application first
          launched = await launchUrl(
            deepUri,
            mode: LaunchMode.externalNonBrowserApplication,
          );
        } catch (_) {
          launched = false;
        }

        // If native non-browser app was not launched, try standard external application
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

    // Fall back to web URL if deep link wasn't launched
    if (!launched && webFallbackUrl.isNotEmpty) {
      final webUri = Uri.tryParse(webFallbackUrl);
      if (webUri != null) {
        try {
          launched = await launchUrl(
            webUri,
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {
          launched = false;
        }
      }
    }

    // Last resort fallback
    if (!launched) {
      launched = await openPlatform(platformName);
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
                  child: Text('Redirecting to $platformName to complete payment...'),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF0D8F4F),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open $platformName or its website.'),
            backgroundColor: Theme.of(context).colorScheme.error,
            behavior: SnackBarBehavior.floating,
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
