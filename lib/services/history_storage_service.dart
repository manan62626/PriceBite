import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/saved_dine_out_comparison.dart';

/// Service responsible for persisting dine-out price comparisons.
class HistoryStorageService {
  static const String _dineOutKey = 'pricebite_saved_dine_out_comparisons_v1';

  /// Emits whenever saved comparison history is added, deleted, or cleared.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final SharedPreferences? prefs;

  const HistoryStorageService({this.prefs});

  Future<SharedPreferences> _getPrefs() async {
    return prefs ?? await SharedPreferences.getInstance();
  }

  // ==========================================
  // Dine-Out Comparisons (District / Swiggy / EazyDiner / Magicpin)
  // ==========================================

  /// Retrieves all saved dine-out comparisons from storage, ordered newest first.
  Future<List<SavedDineOutComparison>> getSavedDineOutComparisons() async {
    final sp = await _getPrefs();
    final jsonListString = sp.getString(_dineOutKey);

    if (jsonListString == null || jsonListString.trim().isEmpty) {
      return [];
    }

    try {
      final decoded = json.decode(jsonListString) as List<dynamic>;
      final comparisons = decoded
          .map((item) => SavedDineOutComparison.fromMap(item as Map<String, dynamic>))
          .toList();

      comparisons.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return comparisons;
    } catch (_) {
      return [];
    }
  }

  /// Saves a new dine-out comparison to storage.
  Future<bool> saveDineOutComparison(SavedDineOutComparison comparison) async {
    final sp = await _getPrefs();
    final currentList = await getSavedDineOutComparisons();

    currentList.removeWhere((item) => item.id == comparison.id);
    currentList.insert(0, comparison);

    final rawJson = json.encode(currentList.map((c) => c.toMap()).toList());
    final ok = await sp.setString(_dineOutKey, rawJson);
    if (ok) changes.value++;
    return ok;
  }

  /// Deletes a specific dine-out comparison by ID.
  Future<bool> deleteDineOutComparison(String id) async {
    final sp = await _getPrefs();
    final currentList = await getSavedDineOutComparisons();

    currentList.removeWhere((item) => item.id == id);
    final rawJson = json.encode(currentList.map((c) => c.toMap()).toList());
    final ok = await sp.setString(_dineOutKey, rawJson);
    if (ok) changes.value++;
    return ok;
  }

  /// Clears all saved dine-out comparisons.
  Future<bool> clearAllDineOut() async {
    final sp = await _getPrefs();
    final ok = await sp.remove(_dineOutKey);
    if (ok) changes.value++;
    return ok;
  }

  /// Calculates total money saved and meals compared across all saved comparisons.
  Future<({double totalSaved, int mealsCount})> getLifetimeSavings() async {
    final list = await getSavedDineOutComparisons();
    double total = 0.0;
    for (final item in list) {
      total += item.maxSavingsVsBill;
    }
    return (totalSaved: total, mealsCount: list.length);
  }
}
