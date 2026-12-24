import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/restaurant_deal.dart';

/// Manages offline persistence for nearby restaurant results.
/// Recomputes exact distances against current GPS on load and invalidates if moved > 1km.
class RestaurantCacheService {
  static const String _restaurantsKey = 'pricebite_cached_restaurants_v5';
  static const String _locationKey = 'pricebite_cached_location_v5';
  static const String _timestampKey = 'pricebite_cached_timestamp_v5';
  static const String _latKey = 'pricebite_cached_lat_v5';
  static const String _lngKey = 'pricebite_cached_lng_v5';

  /// Saves the current list of restaurants and location to local device storage.
  static Future<void> saveCache(
    String location,
    List<Restaurant> restaurants, {
    double? lat,
    double? lng,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonList = restaurants.map((r) => r.toJson()).toList();
      await prefs.setString(_restaurantsKey, jsonEncode(jsonList));
      await prefs.setString(_locationKey, location);
      await prefs.setInt(_timestampKey, DateTime.now().millisecondsSinceEpoch);
      if (lat != null) await prefs.setDouble(_latKey, lat);
      if (lng != null) await prefs.setDouble(_lngKey, lng);
    } catch (_) {}
  }

  /// Loads cached restaurants and location from local storage.
  /// If [currentLat] and [currentLng] are provided, invalidates cache if user moved > 1km
  /// and recalculates live coordinate distances for cached items.
  static Future<({String location, List<Restaurant> restaurants, DateTime cachedAt})?> loadCache({
    double? currentLat,
    double? currentLng,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonString = prefs.getString(_restaurantsKey);
      final location = prefs.getString(_locationKey);
      final timestamp = prefs.getInt(_timestampKey);
      final cachedLat = prefs.getDouble(_latKey);
      final cachedLng = prefs.getDouble(_lngKey);

      if (jsonString == null || location == null || jsonString.isEmpty) {
        return null;
      }

      // Discard stale cache if user moved > 1km away or cache is > 4 hours old
      if (timestamp != null) {
        final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(timestamp));
        if (age.inHours >= 4) return null;
      }
      if (currentLat != null && currentLng != null && cachedLat != null && cachedLng != null) {
        final dist = Geolocator.distanceBetween(currentLat, currentLng, cachedLat, cachedLng);
        if (dist > 1000) {
          return null;
        }
      }

      final list = jsonDecode(jsonString) as List<dynamic>;
      var restaurants = list
          .map((item) => Restaurant.fromJson(item as Map<String, dynamic>))
          .toList();

      if (restaurants.isEmpty) return null;

      // Recompute exact live distances for any restaurant with verified coordinates
      if (currentLat != null && currentLng != null) {
        restaurants = restaurants.map((r) {
          if (r.lat != null && r.lng != null) {
            final km = Geolocator.distanceBetween(currentLat, currentLng, r.lat!, r.lng!) / 1000.0;
            return r.copyWith(distanceKm: double.parse(km.toStringAsFixed(1)));
          }
          return r;
        }).toList();
      }

      final cachedAt = timestamp != null
          ? DateTime.fromMillisecondsSinceEpoch(timestamp)
          : DateTime.now();

      return (location: location, restaurants: restaurants, cachedAt: cachedAt);
    } catch (_) {
      return null;
    }
  }

  /// Clears the cached restaurants (including legacy v1 and v2 keys).
  static Future<void> clearCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final suffix in ['v1', 'v2', 'v3', 'v4', 'v5']) {
        await prefs.remove('pricebite_cached_restaurants_$suffix');
        await prefs.remove('pricebite_cached_location_$suffix');
        await prefs.remove('pricebite_cached_timestamp_$suffix');
        await prefs.remove('pricebite_cached_lat_$suffix');
        await prefs.remove('pricebite_cached_lng_$suffix');
      }
    } catch (_) {}
  }

  static const String _selectedLocEnabledKey = 'pricebite_custom_loc_enabled_v1';
  static const String _selectedLocNameKey = 'pricebite_custom_loc_name_v1';
  static const String _selectedLocLatKey = 'pricebite_custom_loc_lat_v1';
  static const String _selectedLocLngKey = 'pricebite_custom_loc_lng_v1';
  static const String _recentLocsKey = 'pricebite_recent_locs_v1';

  /// Persists a user-chosen desired location so app restarts keep showing
  /// restaurants for that location instead of reverting to current GPS.
  static Future<void> saveSelectedLocation({
    required String displayName,
    required double lat,
    required double lng,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_selectedLocEnabledKey, true);
      await prefs.setString(_selectedLocNameKey, displayName);
      await prefs.setDouble(_selectedLocLatKey, lat);
      await prefs.setDouble(_selectedLocLngKey, lng);

      // Update recent custom locations list (up to 6 unique entries)
      final existing = await loadRecentLocations();
      final updated = [
        (displayName: displayName, lat: lat, lng: lng),
        ...existing.where(
          (e) => e.displayName.toLowerCase() != displayName.toLowerCase(),
        ),
      ].take(6).toList();
      await prefs.setString(
        _recentLocsKey,
        jsonEncode(
          updated
              .map((e) => {'displayName': e.displayName, 'lat': e.lat, 'lng': e.lng})
              .toList(),
        ),
      );
    } catch (_) {}
  }

  /// Returns the user's saved desired location if manual location mode is active,
  /// or `null` when live GPS mode is active.
  static Future<({String displayName, double lat, double lng})?> loadSelectedLocation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool(_selectedLocEnabledKey) ?? false;
      if (!enabled) return null;
      final name = prefs.getString(_selectedLocNameKey);
      final lat = prefs.getDouble(_selectedLocLatKey);
      final lng = prefs.getDouble(_selectedLocLngKey);
      if (name == null || name.isEmpty || lat == null || lng == null) return null;
      return (displayName: name, lat: lat, lng: lng);
    } catch (_) {
      return null;
    }
  }

  /// Switches back to automatic current GPS location mode.
  static Future<void> clearSelectedLocation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_selectedLocEnabledKey, false);
    } catch (_) {}
  }

  static Future<List<({String displayName, double lat, double lng})>> loadRecentLocations() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_recentLocsKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((m) {
            final name = m['displayName']?.toString() ?? '';
            final lat = (m['lat'] as num?)?.toDouble();
            final lng = (m['lng'] as num?)?.toDouble();
            if (name.isEmpty || lat == null || lng == null) return null;
            return (displayName: name, lat: lat, lng: lng);
          })
          .whereType<({String displayName, double lat, double lng})>()
          .toList();
    } catch (_) {
      return const [];
    }
  }
}
