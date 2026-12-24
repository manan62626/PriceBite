import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistent Veg Mode preferences modeled after Zomato's Veg Mode UI.
class VegModeConfig {
  final bool enabled;
  final bool pureVegOnly; // false = All restaurants (100% kept), true = Pure Veg only
  final bool allDays; // true = All days, false = scheduled weekdays (1=Mon..7=Sun)
  final Set<int> weekdays;

  const VegModeConfig({
    this.enabled = false,
    this.pureVegOnly = false,
    this.allDays = true,
    this.weekdays = const {2, 4, 6},
  });

  bool isActiveOnDate(DateTime date) {
    if (!enabled) return false;
    if (allDays) return true;
    return weekdays.contains(date.weekday);
  }

  VegModeConfig copyWith({
    bool? enabled,
    bool? pureVegOnly,
    bool? allDays,
    Set<int>? weekdays,
  }) =>
      VegModeConfig(
        enabled: enabled ?? this.enabled,
        pureVegOnly: pureVegOnly ?? this.pureVegOnly,
        allDays: allDays ?? this.allDays,
        weekdays: weekdays ?? this.weekdays,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'pureVegOnly': pureVegOnly,
        'allDays': allDays,
        'weekdays': weekdays.toList()..sort(),
      };

  factory VegModeConfig.fromJson(Map<String, dynamic> j) {
    final days = ((j['weekdays'] as List?) ?? const [2, 4, 6])
        .map((e) => (e as num).toInt())
        .where((d) => d >= 1 && d <= 7)
        .toSet();
    return VegModeConfig(
      enabled: j['enabled'] == true,
      pureVegOnly: j['pureVegOnly'] == true,
      allDays: j['allDays'] != false,
      weekdays: days.isNotEmpty ? days : const {2, 4, 6},
    );
  }
}

class VegModeStorage {
  static const _prefKey = 'pricebite_veg_mode_v1';

  static Future<VegModeConfig> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        return VegModeConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}
    return const VegModeConfig();
  }

  static Future<void> save(VegModeConfig cfg) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, jsonEncode(cfg.toJson()));
    } catch (_) {}
  }
}

/// Multi-faceted dining filters modeled across District, EazyDiner, Swiggy Dineout, and Magicpin.
class DiscoveryFilters {
  final Set<String> dealModes;
  final double? minRating;
  final double? maxDistanceKm;
  final Set<String> costBuckets;
  final Set<String> dietary;
  final Set<String> vibes;
  final Set<String> cuisines;

  const DiscoveryFilters({
    this.dealModes = const {},
    this.minRating,
    this.maxDistanceKm,
    this.costBuckets = const {},
    this.dietary = const {},
    this.vibes = const {},
    this.cuisines = const {},
  });

  static const DiscoveryFilters empty = DiscoveryFilters();

  bool get isEmpty =>
      dealModes.isEmpty &&
      minRating == null &&
      maxDistanceKm == null &&
      costBuckets.isEmpty &&
      dietary.isEmpty &&
      vibes.isEmpty &&
      cuisines.isEmpty;

  int get activeCount =>
      dealModes.length +
      (minRating != null ? 1 : 0) +
      (maxDistanceKm != null ? 1 : 0) +
      costBuckets.length +
      dietary.length +
      vibes.length +
      cuisines.length;

  DiscoveryFilters copyWith({
    Set<String>? dealModes,
    double? minRating,
    bool clearMinRating = false,
    double? maxDistanceKm,
    bool clearMaxDistance = false,
    Set<String>? costBuckets,
    Set<String>? dietary,
    Set<String>? vibes,
    Set<String>? cuisines,
  }) =>
      DiscoveryFilters(
        dealModes: dealModes ?? this.dealModes,
        minRating: clearMinRating ? null : (minRating ?? this.minRating),
        maxDistanceKm: clearMaxDistance ? null : (maxDistanceKm ?? this.maxDistanceKm),
        costBuckets: costBuckets ?? this.costBuckets,
        dietary: dietary ?? this.dietary,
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
    'discount_50': '⚡ 50%+ Off',
    'prime': '👑 Prime / Special Perks',
  };

  static const Map<String, String> costBucketLabels = {
    'budget': '💸 Budget (< ₹1k)',
    'mid': '🍽️ Mid-Range (₹1k–₹2k)',
    'luxury': '✨ Fine Dining (₹2k+)',
  };

  static const Map<String, String> dietaryLabels = {
    'pure_veg': '🌿 Pure Veg',
    'non_veg': '🍖 Non-Veg',
    'jain': '🙏 Jain Options',
    'vegan': '🌱 Vegan Options',
  };

  static const Map<String, String> vibeLabels = {
    'alcohol': '🍻 Serves Alcohol / BYOB',
    'rooftop': '🌆 Rooftop & Outdoor',
    'buffet': '🍱 Buffet',
    'sports': '📺 Live Sports Screening',
    'nightlife': '🎶 Live Music / DJ',
    'romantic': '🕯️ Romantic & Cozy',
    'family': '👨‍👩‍👧‍👦 Family Dining',
    'pet_friendly': '🐾 Pet Friendly',
    'wheelchair': '♿ Wheelchair Accessible',
    'parking': '🚗 Valet / Parking',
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
    'relevance': 'Relevance',
    'distance': 'Nearest First',
    'discount': 'Highest Discount',
    'rating_desc': 'Rating: High to Low',
    'price_asc': 'Cost: Low to High',
    'price_desc': 'Cost: High to Low',
  };

  List<({String group, String key, String label})> get activeChips => [
        for (final k in dealModes) (group: 'deal', key: k, label: dealModeLabels[k] ?? k),
        if (minRating != null)
          (group: 'rating', key: 'rating', label: '⭐ ${minRating!.toStringAsFixed(1)}+'),
        if (maxDistanceKm != null)
          (group: 'distance', key: 'distance', label: '📍 Within ${maxDistanceKm!.toInt()} km'),
        for (final k in costBuckets) (group: 'cost', key: k, label: costBucketLabels[k] ?? k),
        for (final k in dietary) (group: 'dietary', key: k, label: dietaryLabels[k] ?? k),
        for (final k in vibes) (group: 'vibe', key: k, label: vibeLabels[k] ?? k),
        for (final k in cuisines) (group: 'cuisine', key: k, label: cuisineLabels[k] ?? k),
      ];

  DiscoveryFilters removeChip(String group, String key) {
    switch (group) {
      case 'deal':
        return copyWith(dealModes: {...dealModes}..remove(key));
      case 'rating':
        return copyWith(clearMinRating: true);
      case 'distance':
        return copyWith(clearMaxDistance: true);
      case 'cost':
        return copyWith(costBuckets: {...costBuckets}..remove(key));
      case 'dietary':
        return copyWith(dietary: {...dietary}..remove(key));
      case 'vibe':
        return copyWith(vibes: {...vibes}..remove(key));
      case 'cuisine':
        return copyWith(cuisines: {...cuisines}..remove(key));
      default:
        return this;
    }
  }
}

/// Zomato-style Veg Mode configuration bottom sheet.
Future<VegModeConfig?> showVegModeBottomSheet(
  BuildContext context, {
  required VegModeConfig current,
}) {
  const dayLetters = <({int weekday, String letter})>[
    (weekday: 1, letter: 'M'),
    (weekday: 2, letter: 'T'),
    (weekday: 3, letter: 'W'),
    (weekday: 4, letter: 'T'),
    (weekday: 5, letter: 'F'),
    (weekday: 6, letter: 'S'),
    (weekday: 7, letter: 'S'),
  ];

  return showModalBottomSheet<VegModeConfig>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) {
      var pureVegOnly = current.pureVegOnly;
      var allDays = current.allDays;
      var weekdays = Set<int>.from(current.weekdays);

      return StatefulBuilder(
        builder: (context, setModalState) {
          final isDark = Theme.of(context).brightness == Brightness.dark;
          final cardBg = isDark ? const Color(0xFF1F2126) : Colors.grey.shade100;

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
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
                  const Text(
                    'Veg Mode',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'See veg options from',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        InkWell(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setModalState(() => pureVegOnly = false);
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                const Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('All restaurants', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                      SizedBox(height: 2),
                                      Text(
                                        'Keeps 100% of restaurants visible & highlights Pure Veg spots',
                                        style: TextStyle(fontSize: 11, color: Colors.grey),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  !pureVegOnly ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  color: !pureVegOnly ? const Color(0xFF0D8F4F) : Colors.grey,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const Divider(height: 4),
                        InkWell(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setModalState(() => pureVegOnly = true);
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                const Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('Pure Veg restaurants only', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                      SizedBox(height: 2),
                                      Text(
                                        'Shows only verified 100% vegetarian restaurants nearby',
                                        style: TextStyle(fontSize: 11, color: Colors.grey),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  pureVegOnly ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  color: pureVegOnly ? const Color(0xFF0D8F4F) : Colors.grey,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Select Veg Mode days',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        InkWell(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setModalState(() => allDays = true);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                const Expanded(child: Text('All days', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500))),
                                Icon(
                                  allDays ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  color: allDays ? const Color(0xFF0D8F4F) : Colors.grey,
                                ),
                              ],
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setModalState(() => allDays = false);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                const Expanded(child: Text('Select days of the week', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500))),
                                Icon(
                                  !allDays ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  color: !allDays ? const Color(0xFF0D8F4F) : Colors.grey,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: dayLetters.map((d) {
                            final active = !allDays && weekdays.contains(d.weekday);
                            return GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setModalState(() {
                                  allDays = false;
                                  if (weekdays.contains(d.weekday)) {
                                    if (weekdays.length > 1) weekdays.remove(d.weekday);
                                  } else {
                                    weekdays.add(d.weekday);
                                  }
                                });
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 140),
                                width: 34,
                                height: 34,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: active
                                      ? const Color(0xFF0D8F4F)
                                      : (isDark ? Colors.white10 : Colors.grey.withValues(alpha: 0.18)),
                                  border: Border.all(
                                    color: active
                                        ? const Color(0xFF0D8F4F)
                                        : Colors.grey.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Text(
                                  d.letter,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: active ? Colors.white : (allDays ? Colors.grey : null),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () {
                        HapticFeedback.mediumImpact();
                        Navigator.pop(
                          ctx,
                          VegModeConfig(
                            enabled: true,
                            pureVegOnly: pureVegOnly,
                            allDays: allDays,
                            weekdays: weekdays,
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF0D8F4F),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text(
                        'Switch on Veg Mode',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// Opens the Sort bottom sheet containing Relevance + all requested dining sort modes.
Future<String?> showSortBottomSheet(
  BuildContext context, {
  required String currentSort,
}) {
  final options = <({String key, String label, IconData icon})>[
    (key: 'relevance', label: 'Relevance', icon: Icons.auto_awesome_rounded),
    (key: 'distance', label: 'Nearest First', icon: Icons.near_me_outlined),
    (key: 'discount', label: 'Highest Discount', icon: Icons.bolt_rounded),
    (key: 'rating_desc', label: 'Rating: High to Low', icon: Icons.star_rounded),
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

/// Opens the multi-select Filters bottom sheet covering verified features from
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
                        buildChipGroup(
                          title: 'Dietary Preferences',
                          items: DiscoveryFilters.dietaryLabels,
                          selectedSet: draft.dietary,
                          onToggle: (k) {
                            final next = {...draft.dietary};
                            if (next.contains(k)) {
                              next.remove(k);
                            } else {
                              if (k == 'pure_veg') next.remove('non_veg');
                              if (k == 'non_veg') next.remove('pure_veg');
                              next.add(k);
                            }
                            draft = draft.copyWith(dietary: next);
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Distance',
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                children: [null, 2.0, 5.0, 10.0].map((kmVal) {
                                  final isSel = draft.maxDistanceKm == kmVal;
                                  final label = kmVal == null ? 'Any Distance' : '📍 Within ${kmVal.toInt()} km';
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
                                          maxDistanceKm: kmVal,
                                          clearMaxDistance: kmVal == null,
                                        );
                                      });
                                    },
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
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
                                children: [null, 3.5, 4.0, 4.5].map((ratingVal) {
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
                          title: 'Drinks, Seating & Experience',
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
