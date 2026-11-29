import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../screens/live_compare_screen.dart';
import 'offer_service.dart';

class ShareReceiverService {
  static const MethodChannel _channel = MethodChannel('com.pricebite/share_receiver');
  static final StreamController<PlatformLink> _linkController = StreamController<PlatformLink>.broadcast();

  static Stream<PlatformLink> get onLinkReceived => _linkController.stream;

  /// Initializes listening for incoming shares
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
      }
    });
  }

  /// Checks if the app was launched via a shared text intent (cold start)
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
