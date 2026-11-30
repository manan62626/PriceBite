import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/restaurant_deal.dart';

/// Verified restaurant details resolved from Google Places API (New).
class GoogleVenueDetails {
  final String? placeId;
  final String? name;
  final String? formattedAddress;
  final double? lat;
  final double? lng;
  final String? phoneNumber;
  final String? googleMapsUri;
  final bool? openNow;
  final List<String> weekdayDescriptions;
  final List<String> attributes;

  const GoogleVenueDetails({
    this.placeId,
    this.name,
    this.formattedAddress,
    this.lat,
    this.lng,
    this.phoneNumber,
    this.googleMapsUri,
    this.openNow,
    this.weekdayDescriptions = const [],
    this.attributes = const [],
  });
}

/// Google Maps Platform helper (Places API New + Routes API).
/// API key is injected securely at build time via `--dart-define=GOOGLE_MAPS_API_KEY=...`
/// (or `--dart-define-from-file`) so no secret key is stored in source control.
class GoogleMapsService {
  static const String _envApiKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
  static const String _prefKey = 'gmaps_api_key';
  static const String _solutionId = 'gmp_git_agentskills_v1';
  static final Map<String, GoogleVenueDetails?> _venueCache = {};

  static Future<String?> getApiKey() async {
    if (_envApiKey.trim().isNotEmpty) return _envApiKey.trim();
    final prefs = await SharedPreferences.getInstance();
    final k = prefs.getString(_prefKey)?.trim();
    return (k != null && k.isNotEmpty) ? k : null;
  }

  static Future<void> saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    if (key.trim().isEmpty) {
      await prefs.remove(_prefKey);
    } else {
      await prefs.setString(_prefKey, key.trim());
    }
  }

  /// Resolves verified Google Maps placeId, exact branch coordinates, phone number,
  /// street address, opening status, and dining attributes via Places API (New).
  static Future<GoogleVenueDetails?> findVenueDetails({
    required String restaurantName,
    String? area,
    String? city,
    double? biasLat,
    double? biasLng,
  }) async {
    final cleanParts = [
      restaurantName.trim(),
      if (area != null && area.trim().isNotEmpty && area.trim() != 'Nearby') area.trim(),
      if (city != null && city.trim().isNotEmpty && city.trim() != 'Nearby') city.trim(),
    ].where((s) => s.isNotEmpty).toList();
    if (cleanParts.isEmpty) return null;

    final cacheKey =
        '${cleanParts.join('|').toLowerCase()}|${biasLat?.toStringAsFixed(2) ?? ''}|${biasLng?.toStringAsFixed(2) ?? ''}';
    if (_venueCache.containsKey(cacheKey)) {
      return _venueCache[cacheKey];
    }

    final apiKey = await getApiKey();
    if (apiKey == null) return null;

    try {
      final body = <String, dynamic>{
        'textQuery': cleanParts.join(', '),
        'includedType': 'restaurant',
        'maxResultCount': 1,
        if (biasLat != null && biasLng != null)
          'locationBias': {
            'circle': {
              'center': {'latitude': biasLat, 'longitude': biasLng},
              'radius': 25000.0,
            },
          },
      };

      final res = await http
          .post(
            Uri.parse('https://places.googleapis.com/v1/places:searchText'),
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': apiKey,
              'X-Goog-FieldMask':
                  'places.id,places.displayName,places.formattedAddress,places.location,places.nationalPhoneNumber,places.internationalPhoneNumber,places.googleMapsUri,places.currentOpeningHours,places.servesBeer,places.servesWine,places.servesVegetarianFood,places.outdoorSeating,places.allowsDogs,places.liveMusic',
              'X-Goog-Maps-Solution-ID': _solutionId,
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 7));

      if (res.statusCode != 200) {
        _venueCache[cacheKey] = null;
        return null;
      }

      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final places = data['places'] as List? ?? [];
      if (places.isEmpty) {
        _venueCache[cacheKey] = null;
        return null;
      }

      final p = places.first as Map<String, dynamic>;
      final loc = p['location'] as Map<String, dynamic>?;
      final pLat = (loc?['latitude'] as num?)?.toDouble();
      final pLng = (loc?['longitude'] as num?)?.toDouble();
      final hours = p['currentOpeningHours'] as Map<String, dynamic>?;
      final phone = (p['internationalPhoneNumber'] ?? p['nationalPhoneNumber'])?.toString().trim();

      final attrs = <String>[
        if (p['servesVegetarianFood'] == true) 'Pure Veg Options',
        if (p['servesBeer'] == true || p['servesWine'] == true) 'Alcohol Served',
        if (p['outdoorSeating'] == true) 'Outdoor Seating',
        if (p['liveMusic'] == true) 'Live Music',
        if (p['allowsDogs'] == true) 'Pet Friendly',
      ];

      final details = GoogleVenueDetails(
        placeId: p['id']?.toString(),
        name: (p['displayName'] as Map?)?['text']?.toString(),
        formattedAddress: p['formattedAddress']?.toString(),
        lat: pLat,
        lng: pLng,
        phoneNumber: (phone != null && phone.isNotEmpty) ? phone : null,
        googleMapsUri: p['googleMapsUri']?.toString(),
        openNow: hours?['openNow'] as bool?,
        weekdayDescriptions: (hours?['weekdayDescriptions'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        attributes: attrs,
      );
      _venueCache[cacheKey] = details;
      return details;
    } catch (_) {
      return null;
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
