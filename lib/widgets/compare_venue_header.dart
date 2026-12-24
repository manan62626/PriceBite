import 'package:flutter/material.dart';
import '../models/restaurant_deal.dart' show Restaurant;
import '../services/google_maps_service.dart';
import '../services/restaurant_media_service.dart';
import 'photo_gallery_viewer.dart';
import 'restaurant_thumbnail.dart';

/// Top venue overview header (address, open status, highlights, Directions/Call/Menu/Gallery/Reviews pills)
/// extracted from `LiveCompareScreen`.
class CompareVenueOverviewStrip extends StatelessWidget {
  final Restaurant? restaurant;
  final String? restaurantArea;
  final String? restaurantCity;
  final GoogleVenueDetails? venueDetails;
  final RestaurantMediaBundle media;
  final String? effectivePhone;
  final VoidCallback onDirections;
  final VoidCallback onCall;
  final VoidCallback onMenu;
  final VoidCallback onPhotos;
  final VoidCallback onReviews;

  const CompareVenueOverviewStrip({
    super.key,
    required this.restaurant,
    required this.restaurantArea,
    required this.restaurantCity,
    required this.venueDetails,
    required this.media,
    required this.effectivePhone,
    required this.onDirections,
    required this.onCall,
    required this.onMenu,
    required this.onPhotos,
    required this.onReviews,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rest = restaurant;
    final subtitleParts = [
      if (rest != null && rest.cuisine.isNotEmpty) rest.cuisine,
      if ((restaurantArea ?? '').trim().isNotEmpty && restaurantArea != 'Nearby')
        restaurantArea!.trim(),
      if ((restaurantCity ?? '').trim().isNotEmpty) restaurantCity!.trim(),
    ];

    final hasPhotos = media.venuePhotos.isNotEmpty;
    final hasMenus = media.menuPhotos.isNotEmpty;
    final effectiveOpenNow = venueDetails?.openNow ?? rest?.isOpenNow;
    final mergedHighlights = <String>{
      ...media.highlights,
      ...?venueDetails?.attributes,
    }.take(5).toList();
    final addressLine = (venueDetails?.formattedAddress?.trim().isNotEmpty == true)
        ? venueDetails!.formattedAddress!.trim()
        : (subtitleParts.isNotEmpty ? subtitleParts.join(' • ') : 'Dining & Reservations');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.06),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        addressLine,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white70 : Colors.black54,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (rest != null && rest.aliases.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Also listed as ${rest.aliases.join(', ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF0D8F4F),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (effectiveOpenNow != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: effectiveOpenNow
                          ? const Color(0xFF0D8F4F).withValues(alpha: 0.14)
                          : Colors.redAccent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      effectiveOpenNow ? '🟢 Open Now' : '🔴 Closed',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: effectiveOpenNow ? const Color(0xFF0D8F4F) : Colors.redAccent,
                      ),
                    ),
                  ),
                ],
                if (rest != null && rest.priceForTwo > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '₹${rest.priceForTwo.toInt()} for 2',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
                if (rest != null && rest.rating > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D8F4F),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          rest.rating.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 2),
                        const Icon(Icons.star_rounded, size: 11, color: Colors.white),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (mergedHighlights.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: mergedHighlights.map((hl) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : Colors.black.withValues(alpha: 0.045),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      hl,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _actionPill(
                  icon: Icons.directions_rounded,
                  label: 'Directions',
                  color: const Color(0xFF0D8F4F),
                  onTap: onDirections,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _actionPill(
                  icon: Icons.call_rounded,
                  label: effectivePhone != null ? 'Call • $effectivePhone' : 'Call',
                  color: const Color(0xFF0891B2),
                  onTap: onCall,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _actionPill(
                  icon: Icons.restaurant_menu_rounded,
                  label: hasMenus ? 'Menu (${media.menuPhotos.length})' : 'Menu & Photos',
                  color: const Color(0xFFFC8019),
                  onTap: onMenu,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _actionPill(
                  icon: Icons.photo_library_outlined,
                  label: hasPhotos ? 'Gallery (${media.venuePhotos.length})' : 'Photos',
                  color: const Color(0xFF8A2BE2),
                  onTap: onPhotos,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _actionPill(
                  icon: Icons.reviews_outlined,
                  label: 'Reviews',
                  color: const Color(0xFFF59E0B),
                  onTap: onReviews,
                  isDark: isDark,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionPill({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.16 : 0.09),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal restaurant photos / menu strip extracted from `LiveCompareScreen`.
class CompareVenueMediaGallery extends StatelessWidget {
  final String restaurantName;
  final String restaurantEmoji;
  final RestaurantMediaBundle media;
  final bool showMenuPhotosTab;
  final ValueChanged<bool> onTabChanged;

  const CompareVenueMediaGallery({
    super.key,
    required this.restaurantName,
    required this.restaurantEmoji,
    required this.media,
    required this.showMenuPhotosTab,
    required this.onTabChanged,
  });

  @override
  Widget build(BuildContext context) {
    final hasPhotos = media.venuePhotos.isNotEmpty;
    final hasMenus = media.menuPhotos.isNotEmpty;
    if (!hasPhotos && !hasMenus) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeGallery = (showMenuPhotosTab && hasMenus)
        ? media.menuPhotos
        : (hasPhotos ? media.venuePhotos : media.menuPhotos);
    final isShowingMenu = (showMenuPhotosTab && hasMenus) || !hasPhotos;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A2229) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.collections_outlined, size: 16, color: Color(0xFF0D8F4F)),
              const SizedBox(width: 6),
              const Text(
                'Photos & Menu',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              if (hasPhotos && hasMenus) ...[
                ChoiceChip(
                  label: Text('Photos (${media.venuePhotos.length})', style: const TextStyle(fontSize: 11)),
                  selected: !showMenuPhotosTab,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                  onSelected: (_) => onTabChanged(false),
                ),
                const SizedBox(width: 6),
                ChoiceChip(
                  label: Text('Menu (${media.menuPhotos.length})', style: const TextStyle(fontSize: 11)),
                  selected: showMenuPhotosTab,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                  onSelected: (_) => onTabChanged(true),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 114,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: activeGallery.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                return GestureDetector(
                  onTap: () => PhotoGalleryViewer.open(
                    context,
                    imageUrls: activeGallery,
                    initialIndex: i,
                    title: restaurantName,
                    subtitle: isShowingMenu ? 'Menu Cards' : 'Photos',
                  ),
                  child: Stack(
                    children: [
                      RestaurantImageBox(
                        imageUrl: activeGallery[i],
                        emoji: restaurantEmoji,
                        accentColor: const Color(0xFF0D8F4F),
                        width: isShowingMenu ? 92 : 154,
                        height: 114,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.zoom_out_map_rounded, size: 12, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
