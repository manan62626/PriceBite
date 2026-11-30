import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../screens/live_compare_screen.dart';
import 'offer_service.dart';

class RestaurantDeepLink {
  final String restaurantId;
  final String restaurantName;
  final String restaurantEmoji;
  final String? area;
  final String? city;
  final double? lat;
  final double? lng;

  const RestaurantDeepLink({
    required this.restaurantId,
    required this.restaurantName,
    this.restaurantEmoji = '🍽️',
    this.area,
    this.city,
    this.lat,
    this.lng,
  });
}

class ShareReceiverService {
  static const MethodChannel _channel = MethodChannel('com.pricebite/share_receiver');
  static const String webShareBaseUrl = 'https://manan62626.github.io/PriceBite/';
  static const String githubRepoUrl = 'https://github.com/manan62626/PriceBite';

  static final StreamController<PlatformLink> _linkController = StreamController<PlatformLink>.broadcast();
  static final StreamController<RestaurantDeepLink> _deepLinkController =
      StreamController<RestaurantDeepLink>.broadcast();

  static Stream<PlatformLink> get onLinkReceived => _linkController.stream;
  static Stream<RestaurantDeepLink> get onDeepLinkReceived => _deepLinkController.stream;

  /// Builds a clickable HTTPS link that opens PriceBite straight to [restaurantName]
  /// if installed, or redirects to GitHub (`manan62626/PriceBite`) if not installed.
  static String buildRestaurantShareUrl({
    required String restaurantId,
    required String restaurantName,
    String restaurantEmoji = '🍽️',
    String? area,
    String? city,
    double? lat,
    double? lng,
  }) {
    final params = <String, String>{
      'id': restaurantId,
      'name': restaurantName,
      if (restaurantEmoji.isNotEmpty) 'emoji': restaurantEmoji,
      if (area != null && area.trim().isNotEmpty && area != 'Nearby') 'area': area.trim(),
      if (city != null && city.trim().isNotEmpty && city != 'Nearby') 'city': city.trim(),
      if (lat != null) 'lat': lat.toStringAsFixed(6),
      if (lng != null) 'lng': lng.toStringAsFixed(6),
    };
    return Uri.https('manan62626.github.io', '/PriceBite/', params).toString();
  }

  /// Parses `https://manan62626.github.io/PriceBite/?...` or `pricebite://restaurant?...`.
  static RestaurantDeepLink? parseRestaurantDeepLink(String? rawUrl) {
    final clean = (rawUrl ?? '').trim();
    if (clean.isEmpty) return null;
    final uri = Uri.tryParse(clean);
    if (uri == null) return null;

    final isCustomScheme = uri.scheme.toLowerCase() == 'pricebite' &&
        uri.host.toLowerCase() == 'restaurant';
    final isWebRedirect = uri.scheme.toLowerCase().startsWith('http') &&
        uri.host.toLowerCase() == 'manan62626.github.io' &&
        uri.path.toLowerCase().startsWith('/pricebite');

    if (!isCustomScheme && !isWebRedirect) return null;

    final qp = uri.queryParameters;
    final name = (qp['name'] ?? '').trim();
    if (name.isEmpty) return null;

    final rawId = (qp['id'] ?? '').trim();
    final safeId = rawId.isNotEmpty
        ? rawId
        : 'shared_${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}';

    return RestaurantDeepLink(
      restaurantId: safeId,
      restaurantName: name,
      restaurantEmoji: (qp['emoji'] ?? '').trim().isNotEmpty ? qp['emoji']!.trim() : '🍽️',
      area: qp['area']?.trim().isNotEmpty == true ? qp['area']!.trim() : null,
      city: qp['city']?.trim().isNotEmpty == true ? qp['city']!.trim() : null,
      lat: double.tryParse(qp['lat'] ?? ''),
      lng: double.tryParse(qp['lng'] ?? ''),
    );
  }

  /// Triggers the native OS Share Sheet (Android / iOS) so users can share to WhatsApp, Instagram, Messages, etc.
  /// Returns `true` if native share opened, `false` if copied to clipboard as fallback.
  static Future<bool> shareText(String text, {String subject = 'PriceBite'}) async {
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      try {
        final ok = await _channel.invokeMethod<bool>('shareText', {
          'text': text,
          'subject': subject,
        });
        if (ok == true) return true;
      } catch (_) {}
    }
    await Clipboard.setData(ClipboardData(text: text));
    return false;
  }

  /// Initializes listening for incoming shares & restaurant deep links.
  static void initialize() {
    if (kIsWeb) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onSharedTextReceived') {
        final text = call.arguments as String?;
        if (text != null && text.isNotEmpty) {
          final link = parseLink(text);
          if (link != null) {
            _linkController.add(link);
          }
        }
      } else if (call.method == 'onDeepLinkReceived') {
        final raw = call.arguments as String?;
        final parsed = parseRestaurantDeepLink(raw);
        if (parsed != null) {
          _deepLinkController.add(parsed);
        }
      }
    });
  }

  /// Checks if the app was launched via a shared text intent (cold start).
  static Future<PlatformLink?> getInitialSharedLink() async {
    if (kIsWeb) return null;
    try {
      final raw = await _channel.invokeMethod<String>('getInitialSharedText');
      if (raw != null && raw.isNotEmpty) {
        return parseLink(raw);
      }
    } catch (_) {}
    return null;
  }

  /// Checks if the app was opened directly from a PriceBite restaurant link (cold start).
  static Future<RestaurantDeepLink?> getInitialDeepLink() async {
    if (kIsWeb) return null;
    try {
      final raw = await _channel.invokeMethod<String>('getInitialDeepLink');
      return parseRestaurantDeepLink(raw);
    } catch (_) {}
    return null;
  }

  /// Displays an interactive bottom sheet when a shared link is caught
  static Future<void> showSharedLinkSheet(BuildContext context, PlatformLink link) async {
    final offerService = OfferService();

    await showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D8F4F).withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.share, color: Color(0xFF0D8F4F), size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Shared Link Detected!',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                        ),
                        Text(
                          link.site.label,
                          style: const TextStyle(
                            color: Color(0xFF0D8F4F),
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.link, size: 16, color: Colors.grey),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        link.fetchUrl,
                        style: const TextStyle(fontSize: 12),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  // Generate an ID for this restaurant
                  final restId = 'shared_${link.site.name}_${link.id ?? DateTime.now().millisecondsSinceEpoch}';
                  await offerService.saveLinks(restId, [link]);

                  if (context.mounted) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => LiveCompareScreen(
                          restaurantId: restId,
                          restaurantName: '${link.site.label} Restaurant',
                          restaurantEmoji: '🍽️',
                        ),
                      ),
                    );
                  }
                },
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: const Color(0xFF0D8F4F),
                ),
                icon: const Icon(Icons.compare_arrows),
                label: const Text('Compare Prices for this Restaurant'),
              ),
              const SizedBox(height: 8),
              Center(
                child: TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Dismiss'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
