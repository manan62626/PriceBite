import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/restaurant_deal.dart';

/// Optional Google Maps Platform helper (Places API New + Routes API).
/// Uses a user-configured key or `--dart-define=GOOGLE_MAPS_API_KEY=...`.
/// Never hardcodes an API key; falls back cleanly when no key is provided.
class GoogleMapsService {
  static const String _envApiKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
  static const String _prefKey = 'google_maps_api_key_v1';
  static const String _solutionId = 'gmp_git_agentskills_v1';

  static Future<String?> getApiKey() async {
    if (_envApiKey.trim().isNotEmpty) return _envApiKey.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey)?.trim();
      if (saved != null && saved.isNotEmpty) return saved;
    } catch (_) {}
    return null;
  }

  static Future<void> saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final clean = key.trim();
    if (clean.isEmpty) {
      await prefs.remove(_prefKey);
    } else {
      await prefs.setString(_prefKey, clean);
    }
  }

  /// Resolves a restaurant's verified coordinates and live road distance
  /// via Google Maps Places API (New) `places:searchText` with `routingParameters.origin`.
  static Future<({double lat, double lng, double roadKm})?> findPlaceAndDistance({
    required String restaurantName,
    required double userLat,
    required double userLng,
    String? area,
    String? city,
  }) async {
    final apiKey = await getApiKey();
    if (apiKey == null) return null;

    final queryParts = [
      restaurantName,
      if (area != null && area.isNotEmpty && area != 'Nearby') area,
      if (city != null && city.isNotEmpty && city != 'Nearby') city,
    ];
    final textQuery = queryParts.join(', ');

    try {
      final res = await http
          .post(
            Uri.parse('https://places.googleapis.com/v1/places:searchText'),
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': apiKey,
              'X-Goog-FieldMask': 'places.displayName,places.location,routingSummaries',
              'X-Goog-Maps-Solution-ID': _solutionId,
            },
            body: jsonEncode({
              'textQuery': textQuery,
              'includedType': 'restaurant',
              'maxResultCount': 1,
              'locationBias': {
                'circle': {
                  'center': {'latitude': userLat, 'longitude': userLng},
                  'radius': 15000.0,
                },
              },
              'routingParameters': {
                'origin': {'latitude': userLat, 'longitude': userLng},
                'travelMode': 'DRIVE',
              },
            }),
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final places = data['places'] as List? ?? [];
      final summaries = data['routingSummaries'] as List? ?? [];
      if (places.isEmpty) return null;

      final loc = places.first['location'] as Map<String, dynamic>?;
      final pLat = (loc?['latitude'] as num?)?.toDouble();
      final pLng = (loc?['longitude'] as num?)?.toDouble();
      if (pLat == null || pLng == null) return null;

      double? roadKm;
      if (summaries.isNotEmpty) {
        final legs = summaries.first['legs'] as List? ?? [];
        if (legs.isNotEmpty) {
          final meters = (legs.first['distanceMeters'] as num?)?.toDouble();
          if (meters != null && meters >= 0) {
            roadKm = double.parse((meters / 1000.0).toStringAsFixed(1));
          }
        }
      }

      if (roadKm == null) return null;
      return (lat: pLat, lng: pLng, roadKm: roadKm);
    } catch (_) {
      return null;
    }
  }

  /// Uses Google Maps Routes API (`computeRouteMatrix`) to replace straight-line
  /// coordinate distances with real driving road distances for venues that have
  /// verified `(lat, lng)`. Batches up to 25 destinations at a time.
  static Future<List<Restaurant>> enrichRoadDistances(
    List<Restaurant> restaurants,
    double userLat,
    double userLng,
  ) async {
    final apiKey = await getApiKey();
    if (apiKey == null) return restaurants;

    final indexedWithCoords = <(int index, Restaurant rest)>[];
    for (var i = 0; i < restaurants.length; i++) {
      final r = restaurants[i];
      if (r.lat != null && r.lng != null && r.hasVerifiedCoords) {
        indexedWithCoords.add((i, r));
      }
    }
    if (indexedWithCoords.isEmpty) return restaurants;

    final updated = List<Restaurant>.from(restaurants);
    // Query top 25 closest-by-Haversine candidates to stay well within route matrix limits
    final batch = indexedWithCoords.take(25).toList();

    try {
      final destinations = batch.map((e) => {
            'waypoint': {
              'location': {
                'latLng': {
                  'latitude': e.$2.lat,
                  'longitude': e.$2.lng,
                },
              },
            },
          }).toList();

      final res = await http
          .post(
            Uri.parse('https://routes.googleapis.com/distanceMatrix/v2:computeRouteMatrix'),
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': apiKey,
              'X-Goog-FieldMask': 'originIndex,destinationIndex,duration,distanceMeters,status,condition',
              'X-Goog-Maps-Solution-ID': _solutionId,
            },
            body: jsonEncode({
              'origins': [
                {
                  'waypoint': {
                    'location': {
                      'latLng': {
                        'latitude': userLat,
                        'longitude': userLng,
                      },
                    },
                  },
                },
              ],
              'destinations': destinations,
              'travelMode': 'DRIVE',
              'routingPreference': 'TRAFFIC_AWARE',
            }),
          )
          .timeout(const Duration(seconds: 7));

      if (res.statusCode != 200) return restaurants;
      final elements = jsonDecode(utf8.decode(res.bodyBytes)) as List? ?? [];
      for (final el in elements) {
        if (el is! Map<String, dynamic>) continue;
        final destIdx = (el['destinationIndex'] as num?)?.toInt();
        final meters = (el['distanceMeters'] as num?)?.toDouble();
        final condition = el['condition']?.toString();
        if (destIdx != null &&
            destIdx >= 0 &&
            destIdx < batch.length &&
            meters != null &&
            meters > 0 &&
            condition == 'ROUTE_EXISTS') {
          final target = batch[destIdx];
          final km = double.parse((meters / 1000.0).toStringAsFixed(1));
          updated[target.$1] = target.$2.copyWith(distanceKm: km);
        }
      }
    } catch (_) {
      return restaurants;
    }

    updated.sort((a, b) {
      final da = a.distanceKm > 0 ? a.distanceKm : 999.0;
      final db = b.distanceKm > 0 ? b.distanceKm : 999.0;
      return da.compareTo(db);
    });
    return updated;
  }
}
