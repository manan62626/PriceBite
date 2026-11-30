import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Multi-faceted dining filters modeled across District, EazyDiner, Swiggy Dineout, and Magicpin.
class DiscoveryFilters {
  final Set<String> dealModes;
  final double? minRating;
  final Set<String> costBuckets;
  final Set<String> vibes;
  final Set<String> cuisines;

  const DiscoveryFilters({
    this.dealModes = const {},
    this.minRating,
    this.costBuckets = const {},
    this.vibes = const {},
    this.cuisines = const {},
  });

  static const DiscoveryFilters empty = DiscoveryFilters();

  bool get isEmpty =>
      dealModes.isEmpty &&
      minRating == null &&
      costBuckets.isEmpty &&
      vibes.isEmpty &&
      cuisines.isEmpty;

  int get activeCount =>
      dealModes.length +
      (minRating != null ? 1 : 0) +
      costBuckets.length +
      vibes.length +
      cuisines.length;

  DiscoveryFilters copyWith({
    Set<String>? dealModes,
    double? minRating,
    bool clearMinRating = false,
    Set<String>? costBuckets,
    Set<String>? vibes,
    Set<String>? cuisines,
  }) =>
      DiscoveryFilters(
        dealModes: dealModes ?? this.dealModes,
        minRating: clearMinRating ? null : (minRating ?? this.minRating),
        costBuckets: costBuckets ?? this.costBuckets,
        vibes: vibes ?? this.vibes,
        cuisines: cuisines ?? this.cuisines,
      );

  static const Map<String, String> dealModeLabels = {
    'saved': '❤️ Saved Spots',
    'open_now': '🟢 Open Now',
    'walkin': '🚶 Walk-in Pay',
    'prebook': '📅 Pre-book Deals',
    'discount_25': '🔥 25%+ Off',
    'discount_40': '💥 40%+ Mega Deals',
    'prime': '👑 Prime / Special Perks',
  };

  static const Map<String, String> costBucketLabels = {
    'budget': '💸 Budget (< ₹1k)',
    'mid': '🍽️ Mid-Range (₹1k–₹2k)',
    'luxury': '✨ Fine Dining (₹2k+)',
  };

  static const Map<String, String> vibeLabels = {
    'pure_veg': '🌿 Pure Veg',
    'alcohol': '🍻 Serves Alcohol',
    'rooftop': '🌆 Rooftop & Outdoor',
    'buffet': '🍱 Buffet',
    'family': '👨‍👩‍👧‍👦 Family Dining',
    'pet_friendly': '🐾 Pet Friendly',
    'parking': '🚗 Valet / Parking',
    'nightlife': '🎶 Live Music / Lounge',
  };

  static const Map<String, String> cuisineLabels = {
    'north_indian': '🍛 North Indian',
    'chinese_asian': '🍜 Chinese & Asian',
    'pizza_italian': '🍕 Pizza & Italian',
    'south_indian': '🥘 South Indian',
    'cafe_dessert': '☕ Cafes & Desserts',
    'continental': '🥗 Continental & Global',
    'pubs_bars': '🍸 Pubs & Breweries',
  };

  static const Map<String, String> sortLabels = {
    'distance': 'Nearest First',
    'discount': 'Highest Discount',
    'rating_desc': 'Rating: High to Low',
    'rating_asc': 'Rating: Low to High',
    'price_asc': 'Cost: Low to High',
    'price_desc': 'Cost: High to Low',
  };

  List<({String group, String key, String label})> get activeChips => [
        for (final k in dealModes)
          (group: 'deal', key: k, label: dealModeLabels[k] ?? k),
        if (minRating != null)
          (group: 'rating', key: 'rating', label: '⭐ ${minRating!.toStringAsFixed(1)}+'),
        for (final k in costBuckets)
          (group: 'cost', key: k, label: costBucketLabels[k] ?? k),
        for (final k in vibes)
          (group: 'vibe', key: k, label: vibeLabels[k] ?? k),
        for (final k in cuisines)
          (group: 'cuisine', key: k, label: cuisineLabels[k] ?? k),
      ];

  DiscoveryFilters removeChip(String group, String key) {
    switch (group) {
      case 'deal':
        return copyWith(dealModes: {...dealModes}..remove(key));
      case 'rating':
        return copyWith(clearMinRating: true);
      case 'cost':
        return copyWith(costBuckets: {...costBuckets}..remove(key));
      case 'vibe':
        return copyWith(vibes: {...vibes}..remove(key));
      case 'cuisine':
        return copyWith(cuisines: {...cuisines}..remove(key));
      default:
        return this;
    }
  }
}

/// Opens the Sort bottom sheet containing all 6 requested dining sort modes.
Future<String?> showSortBottomSheet(
  BuildContext context, {
  required String currentSort,
}) {
  final options = <({String key, String label, IconData icon})>[
    (key: 'distance', label: 'Nearest First', icon: Icons.near_me_outlined),
    (key: 'discount', label: 'Highest Discount', icon: Icons.bolt_rounded),
    (key: 'rating_desc', label: 'Rating: High to Low', icon: Icons.star_rounded),
    (key: 'rating_asc', label: 'Rating: Low to High', icon: Icons.star_outline_rounded),
    (key: 'price_asc', label: 'Cost: Low to High', icon: Icons.arrow_upward_rounded),
    (key: 'price_desc', label: 'Cost: High to Low', icon: Icons.arrow_downward_rounded),
  ];

  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Row(
                children: [
                  Icon(Icons.swap_vert_rounded, color: Color(0xFF0D8F4F)),
                  SizedBox(width: 8),
                  Text(
                    'Sort Restaurants',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ...options.map((opt) {
                final selected = opt.key == currentSort;
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  leading: Icon(
                    opt.icon,
                    color: selected
                        ? const Color(0xFF0D8F4F)
                        : (isDark ? Colors.white60 : Colors.black54),
                  ),
                  title: Text(
                    opt.label,
                    style: TextStyle(
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                      color: selected ? const Color(0xFF0D8F4F) : null,
                    ),
                  ),
                  trailing: Icon(
                    selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    color: selected ? const Color(0xFF0D8F4F) : Colors.grey,
                  ),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(ctx, opt.key);
                  },
                );
              }),
            ],
          ),
        ),
      );
    },
  );
}

/// Opens the multi-select Filters bottom sheet covering features from
/// District, EazyDiner, Swiggy Dineout, and Magicpin.
Future<DiscoveryFilters?> showFiltersBottomSheet(
  BuildContext context, {
  required DiscoveryFilters currentFilters,
}) {
  return showModalBottomSheet<DiscoveryFilters>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) {
      var draft = currentFilters;
      return StatefulBuilder(
        builder: (context, setModalState) {
          final isDark = Theme.of(context).brightness == Brightness.dark;

          Widget buildChipGroup({
            required String title,
            required Map<String, String> items,
            required Set<String> selectedSet,
            required void Function(String key) onToggle,
          }) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: items.entries.map((entry) {
                      final isSel = selectedSet.contains(entry.key);
                      return FilterChip(
                        label: Text(entry.value),
                        selected: isSel,
                        showCheckmark: false,
                        selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                        backgroundColor: isDark
                            ? Colors.white.withValues(alpha: 0.06)
                            : Colors.black.withValues(alpha: 0.04),
                        side: BorderSide(
                          color: isSel
                              ? const Color(0xFF0D8F4F)
                              : Colors.grey.withValues(alpha: 0.25),
                        ),
                        labelStyle: TextStyle(
                          fontSize: 12.5,
                          fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                          color: isSel
                              ? const Color(0xFF0D8F4F)
                              : (isDark ? Colors.white70 : Colors.black87),
                        ),
                        onSelected: (_) {
                          HapticFeedback.selectionClick();
                          setModalState(() => onToggle(entry.key));
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            );
          }

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.85,
            minChildSize: 0.5,
            maxChildSize: 0.94,
            builder: (_, scrollController) {
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                    child: Column(
                      children: [
                        Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.grey.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Icon(Icons.tune_rounded, color: Color(0xFF0D8F4F)),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Filters & Preferences',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                              ),
                            ),
                            TextButton(
                              onPressed: draft.isEmpty
                                  ? null
                                  : () {
                                      HapticFeedback.mediumImpact();
                                      setModalState(() => draft = DiscoveryFilters.empty);
                                    },
                              child: const Text('Clear All'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                      children: [
                        buildChipGroup(
                          title: 'Deals & Booking Mode',
                          items: DiscoveryFilters.dealModeLabels,
                          selectedSet: draft.dealModes,
                          onToggle: (k) {
                            final next = {...draft.dealModes};
                            next.contains(k) ? next.remove(k) : next.add(k);
                            draft = draft.copyWith(dealModes: next);
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Customer Rating',
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                children: [null, 4.0, 4.5].map((ratingVal) {
                                  final isSel = draft.minRating == ratingVal;
                                  final label = ratingVal == null
                                      ? 'Any Rating'
                                      : '⭐ ${ratingVal.toStringAsFixed(1)}+';
                                  return ChoiceChip(
                                    label: Text(label),
                                    selected: isSel,
                                    selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                                    labelStyle: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                                      color: isSel ? const Color(0xFF0D8F4F) : null,
                                    ),
                                    onSelected: (_) {
                                      HapticFeedback.selectionClick();
                                      setModalState(() {
                                        draft = draft.copyWith(
                                          minRating: ratingVal,
                                          clearMinRating: ratingVal == null,
                                        );
                                      });
                                    },
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
                        ),
                        buildChipGroup(
                          title: 'Cost for Two',
                          items: DiscoveryFilters.costBucketLabels,
                          selectedSet: draft.costBuckets,
                          onToggle: (k) {
                            final next = {...draft.costBuckets};
                            next.contains(k) ? next.remove(k) : next.add(k);
                            draft = draft.copyWith(costBuckets: next);
                          },
                        ),
                        buildChipGroup(
                          title: 'Dietary, Drinks & Ambience',
                          items: DiscoveryFilters.vibeLabels,
                          selectedSet: draft.vibes,
                          onToggle: (k) {
                            final next = {...draft.vibes};
                            next.contains(k) ? next.remove(k) : next.add(k);
                            draft = draft.copyWith(vibes: next);
                          },
                        ),
                        buildChipGroup(
                          title: 'Cuisines',
                          items: DiscoveryFilters.cuisineLabels,
                          selectedSet: draft.cuisines,
                          onToggle: (k) {
                            final next = {...draft.cuisines};
                            next.contains(k) ? next.remove(k) : next.add(k);
                            draft = draft.copyWith(cuisines: next);
                          },
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: () {
                            HapticFeedback.mediumImpact();
                            Navigator.pop(ctx, draft);
                          },
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          child: Text(
                            draft.activeCount > 0
                                ? 'Apply Filters (${draft.activeCount})'
                                : 'Show All Restaurants',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      );
    },
  );
}
