import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/restaurant_repository.dart';
import '../models/restaurant_deal.dart';
import '../services/discovery/restaurant_merger.dart';
import '../services/restaurant_cache_service.dart';
import '../services/saved_restaurants_service.dart';
import '../widgets/restaurant_thumbnail.dart';
import 'live_compare_screen.dart';

/// Dedicated Saved Spots tab displaying bookmarked restaurants with swipeable photos.
class SavedRestaurantsScreen extends StatefulWidget {
  const SavedRestaurantsScreen({super.key});

  @override
  State<SavedRestaurantsScreen> createState() => _SavedRestaurantsScreenState();
}

class _SavedRestaurantsScreenState extends State<SavedRestaurantsScreen> {
  List<Restaurant> _saved = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    SavedRestaurantsService.changes.addListener(_onSavedChanged);
    _load();
  }

  @override
  void dispose() {
    SavedRestaurantsService.changes.removeListener(_onSavedChanged);
    super.dispose();
  }

  void _onSavedChanged() => _load();

  Future<void> _load() async {
    final list = await SavedRestaurantsService.loadSavedRestaurants();
    List<Restaurant> refreshed = list;
    try {
      final cached = await RestaurantCacheService.loadCache();
      if (cached != null && cached.restaurants.isNotEmpty) {
        refreshed = list.map((saved) {
          final hit = cached.restaurants.cast<Restaurant?>().firstWhere(
                (c) =>
                    c != null &&
                    (c.id == saved.id || RestaurantMerger.areSamePhysicalVenue(c, saved)),
                orElse: () => null,
              );
          if (hit == null) return saved;
          return saved.copyWith(
            isOpenNow: hit.isOpenNow ?? saved.isOpenNow,
            distanceKm: hit.distanceKm > 0 ? hit.distanceKm : saved.distanceKm,
            rating: hit.rating > 0 ? hit.rating : saved.rating,
            reviewsCount: hit.reviewsCount > 0 ? hit.reviewsCount : saved.reviewsCount,
            priceForTwo: hit.priceForTwo > 0 ? hit.priceForTwo : saved.priceForTwo,
            platformOffers: hit.platformOffers.isNotEmpty ? hit.platformOffers : saved.platformOffers,
            imageUrl: (saved.imageUrl == null || saved.imageUrl!.isEmpty) ? hit.imageUrl : saved.imageUrl,
            galleryImages: saved.galleryImages.isNotEmpty ? saved.galleryImages : hit.galleryImages,
          );
        }).toList();
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _saved = refreshed;
      _isLoading = false;
    });
  }

  Future<void> _unsave(Restaurant restaurant) async {
    HapticFeedback.lightImpact();
    await SavedRestaurantsService.toggleSaved(restaurant);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Removed ${restaurant.name} from Saved'),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _open(Restaurant restaurant) {
    HapticFeedback.lightImpact();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveCompareScreen(
          restaurantId: restaurant.id,
          restaurantName: restaurant.name,
          restaurantEmoji: restaurant.iconEmoji,
          restaurantArea: restaurant.area,
          restaurantCity: restaurant.city,
          restaurantLat: restaurant.lat,
          restaurantLng: restaurant.lng,
          restaurant: restaurant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_saved.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: const Color(0xFFE23744).withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.favorite_border_rounded,
                  size: 48,
                  color: Color(0xFFE23744),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'No Saved Restaurants Yet',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                'Tap the heart icon on any restaurant card or dining page to save your favorite spots here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: isDark ? Colors.white60 : Colors.black54, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      color: const Color(0xFF0D8F4F),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        itemCount: _saved.length,
        itemBuilder: (ctx, idx) {
          final rest = _saved[idx];
          final photos = <String>{
            if (rest.imageUrl != null && rest.imageUrl!.isNotEmpty) rest.imageUrl!,
            ...rest.galleryImages,
          }.toList();
          final maxPct = rest.maxDiscountPercentage.toInt();
          final isVoucherOnly = rest.maxDirectDiscountPercentage <= 0 && rest.maxDiscountPercentage > 0;
          final accent = RestaurantRepository.cuisineColor(rest.cuisine);

          return Container(
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: (isDark ? Colors.black : Colors.grey).withValues(alpha: 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Material(
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CardPhotoCarousel(
                    images: photos,
                    emoji: rest.iconEmoji,
                    accentColor: accent,
                    height: 152,
                    onTap: () => _open(rest),
                    topLeftBadge: maxPct > 0
                        ? Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: isVoucherOnly ? const Color(0xFF7B2CBF) : const Color(0xFF0D8F4F),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              isVoucherOnly ? 'UP TO $maxPct% VCH' : 'UP TO $maxPct% OFF',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          )
                        : null,
                    topRightOverlay: InkWell(
                      onTap: () => _unsave(rest),
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: const BoxDecoration(
                          color: Colors.black45,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.favorite_rounded,
                          size: 18,
                          color: Color(0xFFE23744),
                        ),
                      ),
                    ),
                    bottomContent: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                rest.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16.5,
                                  shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                rest.cuisine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.9),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (rest.rating > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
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
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                const Icon(Icons.star, color: Colors.white, size: 10),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: () => _open(rest),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                      child: Row(
                        children: [
                          Icon(Icons.place_outlined, size: 14, color: isDark ? Colors.white60 : Colors.black54),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              [rest.area, rest.city].where((s) => s.isNotEmpty && s != 'Nearby').join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: isDark ? Colors.white70 : Colors.black54),
                            ),
                          ),
                          if (rest.priceForTwo > 0) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.07)
                                    : Colors.black.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '₹${rest.priceForTwo.toInt()} for 2',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            'Compare →',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
