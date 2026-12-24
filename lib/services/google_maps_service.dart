import 'dart:convert';
import 'dart:math' as math;
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/http_client.dart';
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

  Map<String, dynamic> toJson() => {
        if (placeId != null) 'placeId': placeId,
        if (name != null) 'name': name,
        if (formattedAddress != null) 'formattedAddress': formattedAddress,
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        if (phoneNumber != null) 'phoneNumber': phoneNumber,
        if (googleMapsUri != null) 'googleMapsUri': googleMapsUri,
        if (openNow != null) 'openNow': openNow,
        if (weekdayDescriptions.isNotEmpty) 'weekdayDescriptions': weekdayDescriptions,
        if (attributes.isNotEmpty) 'attributes': attributes,
      };

  factory GoogleVenueDetails.fromJson(Map<String, dynamic> j) => GoogleVenueDetails(
        placeId: j['placeId']?.toString(),
        name: j['name']?.toString(),
        formattedAddress: j['formattedAddress']?.toString(),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        phoneNumber: j['phoneNumber']?.toString(),
        googleMapsUri: j['googleMapsUri']?.toString(),
        openNow: j['openNow'] as bool?,
        weekdayDescriptions:
            (j['weekdayDescriptions'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        attributes: (j['attributes'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      );
}

class GoogleAutocompleteSuggestion {
  final String placeId;
  final String title;
  final String subtitle;
  final String displayName;
  final bool isAreaBoundary;

  const GoogleAutocompleteSuggestion({
    required this.placeId,
    required this.title,
    required this.subtitle,
    required this.displayName,
    this.isAreaBoundary = false,
  });
}

/// Google Maps Platform helper (Places API New + Routes API).
/// API key is injected securely at build time via `--dart-define=GOOGLE_MAPS_API_KEY=...`
/// (or `--dart-define-from-file`) so no secret key is stored in source control.
class GoogleMapsService {
  static const String _envApiKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
  static const String _prefKey = 'gmaps_api_key';
  static const String _diskCacheKey = 'gmaps_venue_cache_v2';
  static const String _solutionId = 'gmp_git_agentskills_v1';
  static final LruMap<String, GoogleVenueDetails?> _venueCache =
      LruMap<String, GoogleVenueDetails?>(maxEntries: 200);
  static final LruMap<String, GoogleVenueDetails?> _placeIdCache =
      LruMap<String, GoogleVenueDetails?>(maxEntries: 200);
  static Map<String, Map<String, dynamic>>? _diskCache;
  static DateTime? _searchTextCooldownUntil;

  static Future<Map<String, Map<String, dynamic>>> _loadDiskCache() async {
    if (_diskCache != null) return _diskCache!;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_diskCacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _diskCache = decoded.map(
          (k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map)),
        );
        return _diskCache!;
      }
    } catch (_) {}
    _diskCache = <String, Map<String, dynamic>>{};
    return _diskCache!;
  }

  static Future<void> _saveToDiskCache(String cacheKey, GoogleVenueDetails details) async {
    try {
      final cache = await _loadDiskCache();
      cache[cacheKey] = {
        'ts': DateTime.now().millisecondsSinceEpoch,
        'data': details.toJson(),
      };
      if (cache.length > 140) {
        final entries = cache.entries.toList()
          ..sort((a, b) => ((a.value['ts'] as num?) ?? 0).compareTo((b.value['ts'] as num?) ?? 0));
        for (final old in entries.take(cache.length - 120)) {
          cache.remove(old.key);
        }
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_diskCacheKey, jsonEncode(cache));
    } catch (_) {}
  }

  static GoogleVenueDetails? _parseVenueMap(Map<String, dynamic> p) {
    final loc = p['location'] as Map<String, dynamic>?;
    final pLat = (loc?['latitude'] as num?)?.toDouble();
    final pLng = (loc?['longitude'] as num?)?.toDouble();
    final hours = p['currentOpeningHours'] as Map<String, dynamic>?;
    final phone = (p['internationalPhoneNumber'] ?? p['nationalPhoneNumber'])?.toString().trim();

    final attrs = <String>[
      if (p['servesVegetarianFood'] == true) 'Veg Options',
      if (p['servesBeer'] == true || p['servesWine'] == true) 'Alcohol Served',
      if (p['outdoorSeating'] == true) 'Outdoor Seating',
      if (p['liveMusic'] == true) 'Live Music',
      if (p['allowsDogs'] == true) 'Pet Friendly',
    ];

    return GoogleVenueDetails(
      placeId: p['id']?.toString(),
      name: (p['displayName'] as Map?)?['text']?.toString(),
      formattedAddress: p['formattedAddress']?.toString(),
      lat: pLat,
      lng: pLng,
      phoneNumber: (phone != null && phone.isNotEmpty) ? phone : null,
      googleMapsUri: p['googleMapsUri']?.toString(),
      openNow: hours?['openNow'] as bool?,
      weekdayDescriptions:
          (hours?['weekdayDescriptions'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      attributes: attrs,
    );
  }

  /// India-scoped Places Autocomplete (New) for sectors, colonies, landmarks, and outlets.
  static Future<List<GoogleAutocompleteSuggestion>> autocompletePlaces(
    String input, {
    double? biasLat,
    double? biasLng,
    List<String>? includedPrimaryTypes,
  }) async {
    final clean = input.trim();
    if (clean.length < 2) return const [];
    final apiKey = await getApiKey();
    if (apiKey == null) return const [];

    try {
      final body = <String, dynamic>{
        'input': clean,
        'includedRegionCodes': const ['in'],
        if (includedPrimaryTypes != null && includedPrimaryTypes.isNotEmpty)
          'includedPrimaryTypes': includedPrimaryTypes,
        if (biasLat != null && biasLng != null)
          'locationBias': {
            'circle': {
              'center': {'latitude': biasLat, 'longitude': biasLng},
              'radius': 25000.0,
            },
          },
      };
      final res = await AppHttpClient.instance
          .post(
            Uri.parse('https://places.googleapis.com/v1/places:autocomplete'),
            headers: {
              'Content-Type': 'application/json',
              'X-Goog-Api-Key': apiKey,
              'X-Goog-Maps-Solution-ID': _solutionId,
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return const [];

      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final suggestions = decoded['suggestions'] as List? ?? const [];
      const areaTypes = {
        'locality',
        'sublocality',
        'sublocality_level_1',
        'sublocality_level_2',
        'neighborhood',
        'administrative_area_level_1',
        'administrative_area_level_2',
        'administrative_area_level_3',
        'postal_code',
        'political',
      };

      final out = <GoogleAutocompleteSuggestion>[];
      for (final s in suggestions) {
        if (s is! Map<String, dynamic>) continue;
        final pred = s['placePrediction'] as Map<String, dynamic>?;
        if (pred == null) continue;
        final pid = (pred['placeId'] ?? '').toString().trim();
        if (pid.isEmpty) continue;
        final structured = pred['structuredFormat'] as Map<String, dynamic>? ?? const {};
        final fullText = (pred['text']?['text'] ?? '').toString().trim();
        final mainText =
            (structured['mainText']?['text'] ?? fullText.split(',').first).toString().trim();
        final secText = (structured['secondaryText']?['text'] ?? '').toString().trim();
        if (mainText.isEmpty) continue;

        final cityPart = secText
            .split(',')
            .map((e) => e.trim())
            .firstWhere((e) => e.isNotEmpty && e.toLowerCase() != 'india', orElse: () => '');
        final displayName = cityPart.isNotEmpty && cityPart.toLowerCase() != mainText.toLowerCase()
            ? '$mainText, $cityPart'
            : (fullText.isNotEmpty ? fullText : mainText);
        final types = (pred['types'] as List? ?? const [])
            .map((e) => e.toString().toLowerCase())
            .toSet();

        out.add(GoogleAutocompleteSuggestion(
          placeId: pid,
          title: mainText,
          subtitle: secText.isNotEmpty ? secText : (fullText.isNotEmpty ? fullText : 'India'),
          displayName: displayName,
          isAreaBoundary: types.intersection(areaTypes).isNotEmpty,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Fetches Place Details (New) for an already-selected Google `placeId` (disk + RAM cached).
  static Future<GoogleVenueDetails?> fetchPlaceDetailsById(String placeId) async {
    final cleanId = placeId.trim();
    if (cleanId.isEmpty) return null;
    if (_placeIdCache.containsKey(cleanId)) return _placeIdCache[cleanId];

    final diskCache = await _loadDiskCache();
    final diskHit = diskCache['pid:$cleanId'];
    if (diskHit != null) {
      final ts = (diskHit['ts'] as num?)?.toInt() ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - ts < const Duration(days: 7).inMilliseconds) {
        final parsed = GoogleVenueDetails.fromJson(
          Map<String, dynamic>.from(diskHit['data'] as Map),
        );
        _placeIdCache[cleanId] = parsed;
        return parsed;
      }
    }

    final apiKey = await getApiKey();
    if (apiKey == null) return null;
    try {
      final res = await AppHttpClient.instance
          .get(
            Uri.parse('https://places.googleapis.com/v1/places/$cleanId'),
            headers: {
              'X-Goog-Api-Key': apiKey,
              'X-Goog-FieldMask':
                  'id,displayName,formattedAddress,location,nationalPhoneNumber,internationalPhoneNumber,googleMapsUri,currentOpeningHours,servesBeer,servesWine,servesVegetarianFood,outdoorSeating,allowsDogs,liveMusic',
              'X-Goog-Maps-Solution-ID': _solutionId,
            },
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final details = _parseVenueMap(data);
      if (details != null) {
        _placeIdCache[cleanId] = details;
        await _saveToDiskCache('pid:$cleanId', details);
      }
      return details;
    } catch (_) {
      return null;
    }
  }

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

    final diskCache = await _loadDiskCache();
    final diskHit = diskCache[cacheKey];
    if (diskHit != null) {
      final ts = (diskHit['ts'] as num?)?.toInt() ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - ts < const Duration(days: 7).inMilliseconds) {
        final parsed = GoogleVenueDetails.fromJson(
          Map<String, dynamic>.from(diskHit['data'] as Map),
        );
        _venueCache[cacheKey] = parsed;
        return parsed;
      }
    }

    final apiKey = await getApiKey();
    if (apiKey == null) return null;

    Future<GoogleVenueDetails?> fallbackViaAutocomplete() async {
      final suggestions = await autocompletePlaces(
        cleanParts.join(', '),
        biasLat: biasLat,
        biasLng: biasLng,
      );
      if (suggestions.isEmpty) return null;
      final targetToks = restaurantName
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
          .split(RegExp(r'\s+'))
          .where((t) => t.length > 1)
          .toSet();
      GoogleAutocompleteSuggestion chosen = suggestions.first;
      var bestOverlap = -1;
      for (final s in suggestions.take(3)) {
        final sToks = s.title
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
            .split(RegExp(r'\s+'))
            .where((t) => t.length > 1)
            .toSet();
        final overlap = targetToks.where((t) => sToks.contains(t)).length;
        if (overlap > bestOverlap) {
          bestOverlap = overlap;
          chosen = s;
        }
      }
      return await fetchPlaceDetailsById(chosen.placeId);
    }

    try {
      final hasBias = biasLat != null && biasLng != null;
      final inCooldown =
          _searchTextCooldownUntil != null && DateTime.now().isBefore(_searchTextCooldownUntil!);

      if (!inCooldown) {
        final body = <String, dynamic>{
          'textQuery': cleanParts.join(', '),
          'maxResultCount': 5,
          if (hasBias)
            'locationBias': {
              'circle': {
                'center': {'latitude': biasLat, 'longitude': biasLng},
                // Tight 2.5km bias avoids matching same-name franchises in distant cities
                'radius': 2500.0,
              },
            },
        };

        final res = await AppHttpClient.instance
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

        if (res.statusCode == 429) {
          _searchTextCooldownUntil = DateTime.now().add(const Duration(minutes: 15));
        } else if (res.statusCode == 200) {
          final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
          final places = (data['places'] as List? ?? []).whereType<Map<String, dynamic>>().toList();
          if (places.isNotEmpty) {
            final targetTokens = restaurantName
                .toLowerCase()
                .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
                .split(RegExp(r'\s+'))
                .where((t) => t.length > 1)
                .toSet();

            Map<String, dynamic> p = places.first;
            double bestScore = -1e9;
            for (final cand in places) {
              final cName = ((cand['displayName'] as Map?)?['text']?.toString() ?? '').toLowerCase();
              final cTokens = cName
                  .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
                  .split(RegExp(r'\s+'))
                  .where((t) => t.length > 1)
                  .toSet();
              int overlap = 0;
              for (final t in targetTokens) {
                if (cTokens.any((ct) => ct == t || ct.startsWith(t) || t.startsWith(ct))) {
                  overlap++;
                }
              }
              final ratio = targetTokens.isEmpty ? 0.0 : overlap / targetTokens.length;
              double distPenalty = 0.0;
              if (hasBias) {
                final cloc = cand['location'] as Map<String, dynamic>?;
                final cLat = (cloc?['latitude'] as num?)?.toDouble();
                final cLng = (cloc?['longitude'] as num?)?.toDouble();
                if (cLat != null && cLng != null) {
                  final meters = Geolocator.distanceBetween(biasLat, biasLng, cLat, cLng);
                  distPenalty = meters <= 150
                      ? -3.0
                      : (meters <= 800 ? -1.5 : math.min(6.0, meters / 1500.0));
                }
              }
              final score = (ratio * 5.0) - distPenalty;
              if (score > bestScore) {
                bestScore = score;
                p = cand;
              }
            }
            final details = _parseVenueMap(p);
            if (details != null) {
              _venueCache[cacheKey] = details;
              await _saveToDiskCache(cacheKey, details);
              return details;
            }
          }
        }
      }

      // Autocomplete + Place Details fallback (works even if searchText hits 100/day quota)
      final autoDetails = await fallbackViaAutocomplete();
      _venueCache[cacheKey] = autoDetails;
      if (autoDetails != null) {
        await _saveToDiskCache(cacheKey, autoDetails);
      }
      return autoDetails;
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
      final res = await AppHttpClient.instance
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

      final res = await AppHttpClient.instance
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
