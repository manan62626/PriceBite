import 'package:flutter/material.dart';
import '../models/restaurant_deal.dart';
import '../services/discovery/location_resolver.dart';
import '../services/discovery/restaurant_merger.dart';

/// Shared display helpers and deal summary banner extracted from
/// `HomeRestaurantsScreen` to keep card rendering modular and unit-testable.
class RestaurantDisplayHelpers {
  static ({String title, List<String> otherAliases}) resolveDisplayTitle({
    required Restaurant restaurant,
    required String rawQuery,
    required bool isNameMatch,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.length >= 2 && !isNameMatch && restaurant.aliases.isNotEmpty) {
      final qNorm = RestaurantMerger.normalizeSearchText(trimmed);
      final qTokens = qNorm
          .split(RegExp(r'\s+'))
          .where((t) => t.length >= 3)
          .toList();
      if (qTokens.isNotEmpty) {
        String? matchedAlias;
        for (final alias in restaurant.aliases) {
          final aNorm = RestaurantMerger.normalizeSearchText(alias);
          if (qTokens.any((t) => aNorm.contains(t))) {
            matchedAlias = alias;
            break;
          }
        }
        if (matchedAlias != null) {
          final others = <String>[
            restaurant.name,
            ...restaurant.aliases.where((a) => a != matchedAlias),
          ];
          return (title: matchedAlias, otherAliases: others);
        }
      }
    }
    return (title: restaurant.name, otherAliases: restaurant.aliases);
  }

  static String formatDistanceWithCity(
    double distanceKm,
    String city,
    String fallback, {
    String area = '',
  }) {
    final inferred = LocationResolver.inferVenueCity(
      explicitCity: null,
      area: area,
      fallbackCity: city,
    );
    final cleanCity = inferred.trim();
    if (distanceKm >= 25.0 && cleanCity.isNotEmpty && cleanCity.toLowerCase() != 'nearby') {
      final titledCity = cleanCity
          .split(RegExp(r'\s+'))
          .where((p) => p.isNotEmpty)
          .map((p) => '${p[0].toUpperCase()}${p.substring(1)}')
          .join(' ');
      return '$titledCity • ${distanceKm.toStringAsFixed(1)} km';
    }
    return fallback;
  }

  /// Returns true only when the query actually matches cuisine or non-synthetic tags
  /// (ignoring synthetic `'Menu match: ...'` tags injected by discovery fetchers and alias hits).
  static bool shouldShowCuisineMatchBadge({
    required Restaurant restaurant,
    required String rawQuery,
    required bool isNameMatch,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.length < 2 || isNameMatch) return false;
    final qNorm = RestaurantMerger.normalizeSearchText(trimmed);
    final qTokens = qNorm.split(RegExp(r'\s+')).where((t) => t.length >= 3).toList();
    if (qTokens.isEmpty) return false;

    final aliasNorm = RestaurantMerger.normalizeSearchText(restaurant.aliases.join(' '));
    if (aliasNorm.isNotEmpty && qTokens.any((t) => aliasNorm.contains(t))) {
      return false;
    }

    final filteredTags = restaurant.tags.where(
      (tag) => !tag.trim().toLowerCase().startsWith('menu match:'),
    );
    final cuisineTagsNorm = RestaurantMerger.normalizeSearchText(
      '${restaurant.cuisine} ${filteredTags.join(' ')}',
    );
    return qTokens.any((t) => cuisineTagsNorm.contains(t));
  }
}

class RestaurantDealSummaryRow extends StatelessWidget {
  final Restaurant restaurant;

  const RestaurantDealSummaryRow({
    super.key,
    required this.restaurant,
  });

  @override
  Widget build(BuildContext context) {
    final dist = restaurant.platformOffers['district'];
    final sw = restaurant.platformOffers['swiggy'];
    final ez = restaurant.platformOffers['eazydiner'];
    final mp = restaurant.platformOffers['magicpin'];

    final ezW = ez?.walkIn.percentage ?? 0.0;
    final ezB = ez?.preBook.percentage ?? 0.0;
    final mpW = mp?.walkIn.percentage ?? 0.0;
    final mpB = mp?.preBook.percentage ?? 0.0;
    final swW = sw?.walkIn.percentage ?? 0.0;
    final swB = sw?.preBook.percentage ?? 0.0;
    final distW = dist?.walkIn.percentage ?? 0.0;
    final distB = dist?.preBook.percentage ?? 0.0;

    final mpVoucherW = (mp?.walkIn.isVoucher ?? false) ? mpW : 0.0;
    final mpDirectW = (mp?.walkIn.isVoucher ?? false) ? 0.0 : mpW;
    final mpDirectMax = mpDirectW > mpB ? mpDirectW : mpB;

    final ezMax = ezW > ezB ? ezW : ezB;
    final mpMax = mpDirectMax > 0 ? mpDirectMax : mpVoucherW;
    final swMax = swW > swB ? swW : swB;
    final distMax = distW > distB ? distW : distB;

    double topDisc = 0.0;
    String dealText = '';
    Color dealColor = const Color(0xFF0D8F4F);

    if (ezMax > topDisc) {
      topDisc = ezMax;
      dealText = ezW > 0 && ezB > ezW
          ? 'Save ${ezW.toInt()}% PayEazy • Up to ${ezB.toInt()}% Pre-book'
          : 'Save ${ezMax.toInt()}% • EazyDiner';
      dealColor = const Color(0xFFE94B3C);
    }
    if (mpDirectMax > topDisc) {
      topDisc = mpDirectMax;
      dealText = mpDirectW > 0 && mpB > mpDirectW
          ? 'Save ${mpDirectW.toInt()}% Magicpin • Up to ${mpB.toInt()}% Pre-book'
          : 'Save ${mpDirectMax.toInt()}% • Magicpin';
      dealColor = const Color(0xFF8A2BE2);
    }
    if (swMax > topDisc) {
      topDisc = swMax;
      dealText = swW > 0 && swB > swW
          ? 'Save ${swW.toInt()}% SwiggyPay • Up to ${swB.toInt()}% Pre-book'
          : 'Save ${swMax.toInt()}% • Swiggy Dineout';
      dealColor = const Color(0xFFFC8019);
    }
    if (distMax > topDisc) {
      topDisc = distMax;
      dealText = distW > 0 && distB > distW
          ? 'Save ${distW.toInt()}% District • Up to ${distB.toInt()}% Pre-book'
          : 'Save ${distMax.toInt()}% • District Dining';
      dealColor = const Color(0xFFE23744);
    }
    if (dealText.isEmpty && mpVoucherW > 0) {
      topDisc = mpVoucherW;
      dealText = 'Up to ${mpVoucherW.toInt()}% Vouchers • Magicpin';
      dealColor = const Color(0xFF8A2BE2);
    }

    final activeCount =
        (ezMax > 0 ? 1 : 0) + (mpMax > 0 ? 1 : 0) + (swMax > 0 ? 1 : 0) + (distMax > 0 ? 1 : 0);
    if (activeCount >= 2) {
      final deals = [
        if (distMax > 0) (name: 'District', pct: distMax.toInt(), color: const Color(0xFFE23744)),
        if (swMax > 0) (name: 'Swiggy', pct: swMax.toInt(), color: const Color(0xFFFC8019)),
        if (ezMax > 0) (name: 'EazyDiner', pct: ezMax.toInt(), color: const Color(0xFFE94B3C)),
        if (mpDirectMax > 0)
          (name: 'Magicpin', pct: mpDirectMax.toInt(), color: const Color(0xFF8A2BE2))
        else if (mpVoucherW > 0)
          (name: 'Magicpin Vch', pct: mpVoucherW.toInt(), color: const Color(0xFF8A2BE2)),
      ]..sort((a, b) => b.pct.compareTo(a.pct));

      if (deals.length >= 2) {
        dealText = 'Save ${deals[0].pct}% ${deals[0].name} • ${deals[1].pct}% ${deals[1].name}';
        dealColor = deals[0].color;
      }
    }

    if (dealText.isEmpty) {
      dealText = 'Save ${restaurant.maxDiscountPercentage.toInt()}% • Dining Offer';
      dealColor = const Color(0xFF0D8F4F);
    }

    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: dealColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: dealColor.withValues(alpha: 0.3), width: 0.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bolt, size: 12, color: dealColor),
              const SizedBox(width: 3),
              Text(
                dealText,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  color: dealColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
