import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/restaurant_deal.dart';

/// Persists the user's bookmarked / favorite restaurants across sessions.
class SavedRestaurantsService {
  static const String _savedKey = 'pricebite_saved_restaurants_v1';

  /// Emits whenever the saved restaurants list changes so all tabs stay in sync.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<List<Restaurant>> loadSavedRestaurants() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_savedKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(Restaurant.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<Set<String>> loadSavedIds() async {
    final list = await loadSavedRestaurants();
    return list.map((r) => r.id).toSet();
  }

  /// Toggles bookmark state for [restaurant] and returns `true` if now saved.
  static Future<bool> toggleSaved(Restaurant restaurant) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadSavedRestaurants();
    final exists = current.any((r) => r.id == restaurant.id);
    final updated = exists
        ? current.where((r) => r.id != restaurant.id).toList()
        : [restaurant, ...current];
    await prefs.setString(
      _savedKey,
      jsonEncode(updated.map((r) => r.toJson()).toList()),
    );
    changes.value++;
    return !exists;
  }
}
