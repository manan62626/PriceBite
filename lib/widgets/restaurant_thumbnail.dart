import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Displays a real restaurant photo with disk caching + decoded memory cap and graceful fallback.
class RestaurantImageBox extends StatelessWidget {
  final String? imageUrl;
  final String emoji;
  final Color accentColor;
  final double? width;
  final double height;
  final int? memCacheWidth;
  final BorderRadius borderRadius;

  const RestaurantImageBox({
    super.key,
    required this.imageUrl,
    required this.emoji,
    required this.accentColor,
    this.width,
    required this.height,
    this.memCacheWidth = 720,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            accentColor.withValues(alpha: 0.88),
            accentColor.withValues(alpha: 0.45),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Text(emoji, style: TextStyle(fontSize: height >= 100 ? 40 : 26)),
      ),
    );

    final url = imageUrl?.trim();
    if (url == null || url.isEmpty || !url.startsWith('http')) {
      return ClipRRect(borderRadius: borderRadius, child: fallback);
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: SizedBox(
        width: width,
        height: height,
        child: CachedNetworkImage(
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: memCacheWidth,
          fadeInDuration: const Duration(milliseconds: 180),
          placeholder: (_, _) => Stack(
            fit: StackFit.expand,
            children: [
              fallback,
              Container(color: Colors.black12),
            ],
          ),
          errorWidget: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// Interactive swipeable photo carousel for home & saved restaurant cards.
/// Allows users to swipe left/right between multiple venue photos cleanly,
/// while reporting tap events to open the restaurant detail page.
class CardPhotoCarousel extends StatefulWidget {
  final List<String> images;
  final String emoji;
  final Color accentColor;
  final double height;
  final VoidCallback? onTap;
  final Widget? topLeftBadge;
  final Widget? topRightOverlay;
  final Widget? bottomContent;

  const CardPhotoCarousel({
    super.key,
    required this.images,
    required this.emoji,
    required this.accentColor,
    this.height = 158,
    this.onTap,
    this.topLeftBadge,
    this.topRightOverlay,
    this.bottomContent,
  });

  @override
  State<CardPhotoCarousel> createState() => _CardPhotoCarouselState();
}

class _CardPhotoCarouselState extends State<CardPhotoCarousel> {
  int _pageIndex = 0;

  @override
  Widget build(BuildContext context) {
    final validImages = widget.images
        .map((e) => e.trim())
        .where((e) => e.startsWith('http'))
        .toSet()
        .toList();

    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (validImages.length <= 1)
            GestureDetector(
              onTap: widget.onTap,
              child: RestaurantImageBox(
                imageUrl: validImages.isNotEmpty ? validImages.first : null,
                emoji: widget.emoji,
                accentColor: widget.accentColor,
                height: widget.height,
                borderRadius: BorderRadius.zero,
              ),
            )
          else
            PageView.builder(
              itemCount: validImages.length,
              onPageChanged: (idx) => setState(() => _pageIndex = idx),
              itemBuilder: (ctx, i) {
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  child: RestaurantImageBox(
                    imageUrl: validImages[i],
                    emoji: widget.emoji,
                    accentColor: widget.accentColor,
                    height: widget.height,
                    borderRadius: BorderRadius.zero,
                  ),
                );
              },
            ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.black.withValues(alpha: 0.30),
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.84),
                  ],
                  stops: const [0.0, 0.42, 1.0],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
            ),
          ),
          if (widget.topLeftBadge != null)
            Positioned(
              top: 10,
              left: 12,
              child: IgnorePointer(child: widget.topLeftBadge!),
            ),
          Positioned(
            top: 8,
            right: 10,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (validImages.length > 1)
                  Container(
                    margin: const EdgeInsets.only(right: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.photo_library_outlined, size: 11, color: Colors.white),
                        const SizedBox(width: 3),
                        Text(
                          '${_pageIndex + 1}/${validImages.length}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (widget.topRightOverlay != null) widget.topRightOverlay!,
              ],
            ),
          ),
          if (validImages.length > 1)
            Positioned(
              top: 12,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(
                    validImages.length.clamp(0, 6),
                    (i) {
                      final active = (_pageIndex % 6) == i;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        width: active ? 14 : 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: active ? Colors.white : Colors.white.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          if (widget.bottomContent != null)
            Positioned(
              left: 14,
              right: 12,
              bottom: 10,
              child: IgnorePointer(child: widget.bottomContent!),
            ),
        ],
      ),
    );
  }
}
