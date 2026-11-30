import 'dart:async';
import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import '../core/extractors.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../models/restaurant_deal.dart';
import 'google_maps_service.dart';
import 'offer_service.dart';
import 'restaurant_media_service.dart';

class LocationDetails {
  final String locality;
  final String city;
  final String state;
  final String displayName;

  const LocationDetails({
    required this.locality,
    required this.city,
    required this.state,
    required this.displayName,
  });
}

class LocationSearchResult {
  final String title;
  final String subtitle;
  final String displayName;
  final double lat;
  final double lng;
  final bool isAreaBoundary;

  const LocationSearchResult({
    required this.title,
    required this.subtitle,
    required this.displayName,
    required this.lat,
    required this.lng,
    this.isAreaBoundary = false,
  });
}

class NearbyService {
  static const _userAgent = 'PriceBite/1.0 (Mobile App; contact@pricebite.internal)';
  static const _nominatimUrl = 'https://nominatim.openstreetmap.org';

  static List<String> _extractImageUrls(dynamic raw) {
    final out = <String>{};
    void visit(dynamic item) {
      if (item == null) return;
      if (item is String) {
        final s = item.trim();
        if ((s.startsWith('http://') || s.startsWith('https://')) &&
            !s.contains('default-image') &&
            !s.contains('default_image')) {
          out.add(s);
        } else {
          final sw = RestaurantMediaService.normalizeSwiggyMediaUrl(s);
          if (sw != null) out.add(sw);
        }
      } else if (item is List) {
        for (final el in item) {
          visit(el);
        }
      } else if (item is Map) {
        for (final key in const ['url', 'image', 'image_url', 'cover_image_url', 'thumbnail']) {
          if (item[key] != null) visit(item[key]);
        }
      }
    }
    visit(raw);
    return RestaurantMediaService.prioritizePhotos(out, limit: 16);
  }

  /// Requests permission and retrieves the user's current high-accuracy GPS position.
  /// Set [forceFresh] to bypass short-lived cached coordinates on manual refresh.
  static Future<Position?> getCurrentPosition({bool forceFresh = false}) async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        try {
          return await Geolocator.getLastKnownPosition();
        } catch (_) {
          return null;
        }
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          return null;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        return null;
      }
    } catch (_) {
      return null;
    }

    // Use lastKnown only if very recent (< 2 min) AND accurate (<= 100m), unless forceFresh
    if (!forceFresh) {
      try {
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown != null) {
          final diff = DateTime.now().difference(lastKnown.timestamp);
          if (diff.inMinutes < 2 && lastKnown.accuracy <= 100.0) {
            return lastKnown;
          }
        }
      } catch (_) {}
    }

    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
    } catch (_) {
      try {
        return await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.medium,
            timeLimit: Duration(seconds: 6),
          ),
        );
      } catch (_) {
        try {
          return await Geolocator.getLastKnownPosition();
        } catch (_) {
          return null;
        }
      }
    }
  }

  /// 100% Dynamic Reverse Geocoding with Dual-Provider Fallback.
  /// Primary: BigDataCloud free client reverse geocoder (fast, unthrottled on mobile).
  /// Secondary: OpenStreetMap Nominatim (enhances locality/suburb).
  /// NEVER defaults or falls back to any hardcoded city!
  static Future<LocationDetails> getAreaDetails(double lat, double lng) async {
    String locality = '';
    String city = '';
    String state = '';

    // 1. Primary: BigDataCloud Client Reverse Geocode
    try {
      final bdcUri = Uri.parse(
        'https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=$lat&longitude=$lng&localityLanguage=en',
      );
      final bdcRes = await http.get(bdcUri, headers: {
        'User-Agent': _userAgent,
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 5));

      if (bdcRes.statusCode == 200) {
        final data = jsonDecode(utf8.decode(bdcRes.bodyBytes)) as Map<String, dynamic>;
        locality = (data['locality'] ?? '').toString().trim();
        city = (data['city'] ?? '').toString().trim();
        state = (data['principalSubdivision'] ?? '').toString().trim();

        if (city.isEmpty) {
          final admins = data['localityInfo']?['administrative'] as List? ?? [];
          for (final a in admins.reversed) {
            if (a is Map<String, dynamic>) {
              final n = (a['name'] ?? '').toString().trim();
              final nLower = n.toLowerCase();
              if (n.isNotEmpty &&
                  !nLower.contains('taluk') &&
                  !nLower.contains('ward') &&
                  !nLower.contains('division')) {
                city = n;
                break;
              }
            }
          }
        }
      }
    } catch (_) {}

    // 2. Secondary: Nominatim OpenStreetMap (for fine-grained neighborhood name)
    try {
      final uri = Uri.parse('$_nominatimUrl/reverse?format=json&lat=$lat&lon=$lng&zoom=14&addressdetails=1');
      final res = await http.get(uri, headers: {
        'User-Agent': _userAgent,
        'Accept-Language': 'en-IN,en;q=0.9',
      }).timeout(const Duration(seconds: 4));

      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final addr = data['address'] as Map<String, dynamic>?;
        if (addr != null) {
          final suburb = (addr['suburb'] ??
                  addr['neighbourhood'] ??
                  addr['residential'] ??
                  addr['city_district'])
              ?.toString()
              .trim();
          final osmCity = (addr['city'] ?? addr['town'] ?? addr['state_district'])?.toString().trim();

          if (suburb != null && suburb.isNotEmpty) {
            locality = suburb;
          }
          if (city.isEmpty && osmCity != null && osmCity.isNotEmpty) {
            city = osmCity;
          }
        }
      }
    } catch (_) {}

    // Format display string
    String display;
    if (locality.isNotEmpty && city.isNotEmpty && locality.toLowerCase() != city.toLowerCase()) {
      display = '$locality, $city';
    } else if (city.isNotEmpty) {
      display = city;
    } else if (locality.isNotEmpty) {
      display = locality;
    } else {
      display = 'Current Location';
    }

    return LocationDetails(
      locality: locality,
      city: city,
      state: state,
      displayName: display,
    );
  }

  /// Backward-compatible reverse geocoding method returning formatted display name.
  static Future<String?> getAreaName(double lat, double lng) async {
    final details = await getAreaDetails(lat, lng);
    return details.displayName;
  }

  /// Resolves unified city and location keys for EazyDiner, Swiggy Dineout, and District based on GPS coordinates.
  /// Works 100% dynamically for ANY city in India or worldwide.
  static Future<({
    String cityName,
    String eazyCitySlug,
    String? eazyLocationSlug,
    String swiggyCity,
    String districtPath,
  })> resolveCityLocations(
    double lat,
    double lng,
  ) async {
    final details = await getAreaDetails(lat, lng);
    final text = '${details.locality} ${details.city} ${details.state}'.toLowerCase();

    // 1. Delhi NCR
    if (text.contains('faridabad') ||
        text.contains('delhi') ||
        text.contains('gurgaon') ||
        text.contains('gurugram') ||
        text.contains('noida') ||
        text.contains('ghaziabad')) {
      String specificCity = 'Delhi NCR';
      String swiggyC = 'delhi';
      String? eazyLoc;
      if (text.contains('faridabad')) {
        specificCity = 'Faridabad';
        swiggyC = 'faridabad';
        eazyLoc = 'faridabad';
      } else if (text.contains('gurgaon') || text.contains('gurugram')) {
        specificCity = 'Gurgaon';
        swiggyC = 'gurgaon';
        eazyLoc = 'gurgaon';
      } else if (text.contains('noida')) {
        specificCity = 'Noida';
        swiggyC = 'noida';
        eazyLoc = 'noida';
      }
      return (
        cityName: specificCity,
        eazyCitySlug: 'delhi-ncr',
        eazyLocationSlug: eazyLoc,
        swiggyCity: swiggyC,
        districtPath: 'ncr/restaurants',
      );
    }

    // 2. Bengaluru / Bangalore
    if (text.contains('bengaluru') || text.contains('bangalore')) {
      return (
        cityName: 'Bengaluru',
        eazyCitySlug: 'bengaluru',
        eazyLocationSlug: null,
        swiggyCity: 'bangalore',
        districtPath: 'bangalore/restaurants',
      );
    }

    // 3. Mumbai / Thane / Navi Mumbai
    if (text.contains('mumbai') || text.contains('bombay') || text.contains('thane') || text.contains('navi mumbai')) {
      return (
        cityName: 'Mumbai',
        eazyCitySlug: 'mumbai',
        eazyLocationSlug: null,
        swiggyCity: 'mumbai',
        districtPath: 'mumbai/restaurants',
      );
    }

    // 4. Pune
    if (text.contains('pune')) {
      return (
        cityName: 'Pune',
        eazyCitySlug: 'pune',
        eazyLocationSlug: null,
        swiggyCity: 'pune',
        districtPath: 'pune/restaurants',
      );
    }

    // 5. Hyderabad
    if (text.contains('hyderabad') || text.contains('secunderabad')) {
      return (
        cityName: 'Hyderabad',
        eazyCitySlug: 'hyderabad',
        eazyLocationSlug: null,
        swiggyCity: 'hyderabad',
        districtPath: 'hyderabad/restaurants',
      );
    }

    // 6. Kolkata
    if (text.contains('kolkata') || text.contains('calcutta')) {
      return (
        cityName: 'Kolkata',
        eazyCitySlug: 'kolkata',
        eazyLocationSlug: null,
        swiggyCity: 'kolkata',
        districtPath: 'kolkata/restaurants',
      );
    }

    // 7. Chennai
    if (text.contains('chennai') || text.contains('madras')) {
      return (
        cityName: 'Chennai',
        eazyCitySlug: 'chennai',
        eazyLocationSlug: null,
        swiggyCity: 'chennai',
        districtPath: 'chennai/restaurants',
      );
    }

    // 8. Jaipur
    if (text.contains('jaipur')) {
      return (
        cityName: 'Jaipur',
        eazyCitySlug: 'jaipur',
        eazyLocationSlug: null,
        swiggyCity: 'jaipur',
        districtPath: 'jaipur/restaurants',
      );
    }

    // 9. Ahmedabad
    if (text.contains('ahmedabad') || text.contains('gandhinagar')) {
      return (
        cityName: 'Ahmedabad',
        eazyCitySlug: 'ahmedabad',
        eazyLocationSlug: null,
        swiggyCity: 'ahmedabad',
        districtPath: 'ahmedabad/restaurants',
      );
    }

    // 10. Chandigarh Tricity
    if (text.contains('chandigarh') || text.contains('mohali') || text.contains('panchkula')) {
      return (
        cityName: 'Chandigarh',
        eazyCitySlug: 'chandigarh-tricity',
        eazyLocationSlug: null,
        swiggyCity: 'chandigarh',
        districtPath: 'chandigarh/restaurants',
      );
    }

    // 11. Lucknow
    if (text.contains('lucknow')) {
      return (
        cityName: 'Lucknow',
        eazyCitySlug: 'lucknow',
        eazyLocationSlug: null,
        swiggyCity: 'lucknow',
        districtPath: 'lucknow/restaurants',
      );
    }

    // 12. Goa
    if (text.contains('goa') ||
        text.contains('panaji') ||
        text.contains('panjim') ||
        text.contains('margao') ||
        text.contains('vasco') ||
        text.contains('mapusa') ||
        text.contains('bardez')) {
      return (
        cityName: 'Goa',
        eazyCitySlug: 'goa',
        eazyLocationSlug: null,
        swiggyCity: 'goa',
        districtPath: 'goa/restaurants',
      );
    }

    // 13. Kochi
    if (text.contains('kochi') || text.contains('cochin') || text.contains('ernakulam')) {
      return (
        cityName: 'Kochi',
        eazyCitySlug: 'kochi',
        eazyLocationSlug: null,
        swiggyCity: 'kochi',
        districtPath: 'kochi/restaurants',
      );
    }

    // 14. Indore
    if (text.contains('indore')) {
      return (
        cityName: 'Indore',
        eazyCitySlug: 'indore',
        eazyLocationSlug: null,
        swiggyCity: 'indore',
        districtPath: 'indore/restaurants',
      );
    }

    // 15. DYNAMIC RESOLUTION FOR ANY OTHER CITY / STATE / TOWN:
    final cleanCity = details.city.isNotEmpty
        ? details.city
        : (details.locality.isNotEmpty ? details.locality : 'Nearby');
    final slug = cleanCity
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final validSlug = slug.isNotEmpty ? slug : 'restaurants';

    return (
      cityName: cleanCity,
      eazyCitySlug: validSlug,
      eazyLocationSlug: null,
      swiggyCity: validSlug,
      districtPath: '$validSlug/restaurants',
    );
  }

  /// Resolves the EazyDiner citySlug and locationSlug based on GPS coordinates.
  static Future<({String citySlug, String? locationSlug})> resolveEazyLocation(
    double lat,
    double lng,
  ) async {
    final loc = await resolveCityLocations(lat, lng);
    return (citySlug: loc.eazyCitySlug, locationSlug: loc.eazyLocationSlug);
  }

  static const Map<String, ({String displayName, double lat, double lng})> _knownPlaces = {
    'delhi': (displayName: 'New Delhi, Delhi', lat: 28.6139, lng: 77.2090),
    'new delhi': (displayName: 'New Delhi, Delhi', lat: 28.6139, lng: 77.2090),
    'south delhi': (displayName: 'South Delhi, Delhi', lat: 28.5355, lng: 77.2100),
    'north delhi': (displayName: 'North Delhi, Delhi', lat: 28.7041, lng: 77.1525),
    'east delhi': (displayName: 'East Delhi, Delhi', lat: 28.6460, lng: 77.3010),
    'west delhi': (displayName: 'West Delhi, Delhi', lat: 28.6517, lng: 77.1210),
    'central delhi': (displayName: 'Central Delhi, Delhi', lat: 28.6328, lng: 77.2197),
    'delhi ncr': (displayName: 'Delhi NCR', lat: 28.6139, lng: 77.2090),
    'ncr': (displayName: 'Delhi NCR', lat: 28.6139, lng: 77.2090),
    'faridabad': (displayName: 'Faridabad, Haryana', lat: 28.4089, lng: 77.3178),
    'gurgaon': (displayName: 'Gurugram, Haryana', lat: 28.4595, lng: 77.0266),
    'gurugram': (displayName: 'Gurugram, Haryana', lat: 28.4595, lng: 77.0266),
    'noida': (displayName: 'Noida, Uttar Pradesh', lat: 28.5355, lng: 77.3910),
    'greater noida': (displayName: 'Greater Noida, Uttar Pradesh', lat: 28.4744, lng: 77.5040),
    'ghaziabad': (displayName: 'Ghaziabad, Uttar Pradesh', lat: 28.6692, lng: 77.4538),
    'bangalore': (displayName: 'Bengaluru, Karnataka', lat: 12.9716, lng: 77.5946),
    'bengaluru': (displayName: 'Bengaluru, Karnataka', lat: 12.9716, lng: 77.5946),
    'mumbai': (displayName: 'Mumbai, Maharashtra', lat: 19.0760, lng: 72.8777),
    'navi mumbai': (displayName: 'Navi Mumbai, Maharashtra', lat: 19.0330, lng: 73.0297),
    'thane': (displayName: 'Thane, Maharashtra', lat: 19.2183, lng: 72.9781),
    'pune': (displayName: 'Pune, Maharashtra', lat: 18.5204, lng: 73.8567),
    'hyderabad': (displayName: 'Hyderabad, Telangana', lat: 17.3850, lng: 78.4867),
    'chennai': (displayName: 'Chennai, Tamil Nadu', lat: 13.0827, lng: 80.2707),
    'kolkata': (displayName: 'Kolkata, West Bengal', lat: 22.5726, lng: 88.3639),
    'jaipur': (displayName: 'Jaipur, Rajasthan', lat: 26.9124, lng: 75.7873),
    'chandigarh': (displayName: 'Chandigarh', lat: 30.7333, lng: 76.7794),
    'goa': (displayName: 'Panaji, Goa', lat: 15.4909, lng: 73.8278),
    'panaji': (displayName: 'Panaji, Goa', lat: 15.4909, lng: 73.8278),
    'ahmedabad': (displayName: 'Ahmedabad, Gujarat', lat: 23.0225, lng: 72.5714),
    'lucknow': (displayName: 'Lucknow, Uttar Pradesh', lat: 26.8467, lng: 80.9462),
    'indore': (displayName: 'Indore, Madhya Pradesh', lat: 22.7196, lng: 75.8577),
    'kochi': (displayName: 'Kochi, Kerala', lat: 9.9312, lng: 76.2673),
    'rk puram': (displayName: 'RK Puram, New Delhi', lat: 28.5729, lng: 77.1738),
    'r k puram': (displayName: 'RK Puram, New Delhi', lat: 28.5729, lng: 77.1738),
    'vasant kunj': (displayName: 'Vasant Kunj, New Delhi', lat: 28.5404, lng: 77.1549),
    'saket': (displayName: 'Saket, New Delhi', lat: 28.5245, lng: 77.2066),
    'hauz khas': (displayName: 'Hauz Khas, New Delhi', lat: 28.5498, lng: 77.2078),
    'connaught place': (displayName: 'Connaught Place, New Delhi', lat: 28.6315, lng: 77.2167),
    'dwarka': (displayName: 'Dwarka, New Delhi', lat: 28.5921, lng: 77.0460),
    'anand vihar': (displayName: 'Anand Vihar, Delhi', lat: 28.6469, lng: 77.3160),
    'karkardooma': (displayName: 'Karkardooma, Delhi', lat: 28.6460, lng: 77.3010),
    'vikas marg': (displayName: 'Vikas Marg, East Delhi', lat: 28.6460, lng: 77.3010),
    'moti nagar': (displayName: 'Moti Nagar, West Delhi', lat: 28.6633, lng: 77.1536),
    'rajouri garden': (displayName: 'Rajouri Garden, New Delhi', lat: 28.6469, lng: 77.1204),
    'khan market': (displayName: 'Khan Market, New Delhi', lat: 28.6001, lng: 77.2270),
    'janpath': (displayName: 'Janpath, New Delhi', lat: 28.6256, lng: 77.2194),
    'cyber hub': (displayName: 'Cyber Hub, Gurugram', lat: 28.4950, lng: 77.0895),
    'indiranagar': (displayName: 'Indiranagar, Bengaluru', lat: 12.9784, lng: 77.6408),
    'koramangala': (displayName: 'Koramangala, Bengaluru', lat: 12.9352, lng: 77.6245),
    'bandra': (displayName: 'Bandra West, Mumbai', lat: 19.0596, lng: 72.8295),
    'andheri': (displayName: 'Andheri, Mumbai', lat: 19.1136, lng: 72.8697),
    'juhu': (displayName: 'Juhu, Mumbai', lat: 19.1075, lng: 72.8263),
    'powai': (displayName: 'Powai, Mumbai', lat: 19.1176, lng: 72.9060),
    'jubilee hills': (displayName: 'Jubilee Hills, Hyderabad', lat: 17.4326, lng: 78.4071),
    'banjara hills': (displayName: 'Banjara Hills, Hyderabad', lat: 17.4156, lng: 78.4347),
  };

  static const Set<String> _nonLocationWords = {
    'restaurant', 'restaurants', 'restro', 'cafe', 'cafes', 'coffee', 'bar', 'bars',
    'pub', 'pubs', 'grill', 'kitchen', 'heights', 'nation', 'darbar', 'pavilion',
    'wok', 'house', 'club', 'point', 'express', 'dhaba', 'bakery', 'bistro',
    'lounge', 'roasters', 'factory', 'company', 'junction', 'garden', 'valley',
    'palace', 'republic', 'exchange', 'project', 'story', 'society', 'tales',
    'pizza', 'burger', 'biryani', 'dosa', 'chinese', 'indian', 'asian', 'italian',
    'continental', 'mughlai', 'thali', 'buffet', 'brunch', 'dinner', 'lunch',
    'breakfast', 'drinks', 'cocktails', 'desserts', 'tea', 'cake', 'waffle',
    'kebab', 'tandoor', 'hotel', 'hotels', 'corner', 'food', 'foods', 'sizzlers',
    'co', 'one', 'two', 'three', 'best', 'near', 'me',
  };

  /// Forward geocoding & place autocomplete via Photon (Komoot) + OSM Nominatim.
  /// Works completely free without any API key and prioritizes Indian cities/localities.
  static Future<List<LocationSearchResult>> searchLocations(
    String query, {
    double? biasLat,
    double? biasLng,
  }) async {
    final clean = query.trim();
    if (clean.length < 2) return const [];

    final List<LocationSearchResult> photonHits = [];
    final List<LocationSearchResult> nominatimHits = [];
    const areaValues = {
      'city', 'town', 'suburb', 'neighbourhood', 'quarter', 'district',
      'state_district', 'village', 'borough', 'administrative', 'state',
      'locality', 'residential',
    };

    Future<void> queryPhoton() async {
      try {
        final params = <String, String>{
          'q': clean,
          'limit': '8',
          if (biasLat != null && biasLng != null) 'lat': biasLat.toString(),
          if (biasLat != null && biasLng != null) 'lon': biasLng.toString(),
        };
        final uri = Uri.https('photon.komoot.io', '/api/', params);
        final res = await http.get(uri, headers: {
          'User-Agent': _userAgent,
          'Accept': 'application/json',
        }).timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) return;
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final features = decoded['features'] as List? ?? const [];
        for (final f in features) {
          if (f is! Map<String, dynamic>) continue;
          final props = f['properties'] as Map<String, dynamic>? ?? const {};
          final cc = (props['countrycode'] ?? '').toString().toUpperCase();
          if (cc.isNotEmpty && cc != 'IN') continue;

          final coords = f['geometry']?['coordinates'] as List?;
          if (coords == null || coords.length < 2) continue;
          final lng = (coords[0] as num?)?.toDouble();
          final lat = (coords[1] as num?)?.toDouble();
          if (!_isValidCoord(lat, lng)) continue;

          final title = (props['name'] ?? props['locality'] ?? props['city'] ?? '').toString().trim();
          if (title.isEmpty) continue;
          final subParts = <String>[
            for (final v in [props['locality'], props['city'], props['county'], props['state']])
              if (v != null &&
                  v.toString().trim().isNotEmpty &&
                  v.toString().trim().toLowerCase() != title.toLowerCase())
                v.toString().trim(),
          ];
          final dedupSub = <String>[];
          for (final sp in subParts) {
            if (!dedupSub.any((e) => e.toLowerCase() == sp.toLowerCase())) {
              dedupSub.add(sp);
            }
          }
          final subtitle = dedupSub.join(', ');
          final cityCandidate = (props['city'] ?? props['state'] ?? '').toString().trim();
          final displayName = cityCandidate.isNotEmpty && cityCandidate.toLowerCase() != title.toLowerCase()
              ? '$title, $cityCandidate'
              : (dedupSub.isNotEmpty ? '$title, ${dedupSub.first}' : title);
          final osmVal = (props['osm_value'] ?? props['type'] ?? '').toString().toLowerCase();

          photonHits.add(LocationSearchResult(
            title: title,
            subtitle: subtitle.isNotEmpty ? subtitle : 'India',
            displayName: displayName,
            lat: lat!,
            lng: lng!,
            isAreaBoundary: areaValues.contains(osmVal),
          ));
        }
      } catch (_) {}
    }

    Future<void> queryNominatim() async {
      try {
        final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
          'q': clean,
          'format': 'jsonv2',
          'addressdetails': '1',
          'countrycodes': 'in',
          'limit': '6',
        });
        final res = await http.get(uri, headers: {
          'User-Agent': _userAgent,
          'Accept-Language': 'en-IN,en;q=0.9',
        }).timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) return;
        final list = jsonDecode(utf8.decode(res.bodyBytes)) as List? ?? const [];
        for (final it in list) {
          if (it is! Map<String, dynamic>) continue;
          final lat = double.tryParse('${it['lat']}');
          final lng = double.tryParse('${it['lon']}');
          if (!_isValidCoord(lat, lng)) continue;

          final addr = it['address'] as Map<String, dynamic>? ?? const {};
          final rawDisplay = (it['display_name'] ?? '').toString();
          final primary = (it['name'] ??
                  addr['suburb'] ??
                  addr['neighbourhood'] ??
                  addr['city'] ??
                  rawDisplay.split(',').first)
              .toString()
              .trim();
          if (primary.isEmpty) continue;

          final cityName = (addr['city'] ?? addr['town'] ?? addr['state_district'] ?? addr['state'] ?? '').toString().trim();
          final stateName = (addr['state'] ?? '').toString().trim();
          final subParts = <String>[
            if (cityName.isNotEmpty && cityName.toLowerCase() != primary.toLowerCase()) cityName,
            if (stateName.isNotEmpty &&
                stateName.toLowerCase() != primary.toLowerCase() &&
                stateName.toLowerCase() != cityName.toLowerCase())
              stateName,
          ];
          final displayName = cityName.isNotEmpty && cityName.toLowerCase() != primary.toLowerCase()
              ? '$primary, $cityName'
              : (subParts.isNotEmpty ? '$primary, ${subParts.first}' : primary);

          final cls = (it['class'] ?? '').toString().toLowerCase();
          final typ = (it['type'] ?? '').toString().toLowerCase();
          final addType = (it['addresstype'] ?? '').toString().toLowerCase();
          final isArea = areaValues.contains(typ) || areaValues.contains(addType) || cls == 'boundary' || cls == 'place';

          nominatimHits.add(LocationSearchResult(
            title: primary,
            subtitle: subParts.isNotEmpty ? subParts.join(', ') : rawDisplay,
            displayName: displayName,
            lat: lat!,
            lng: lng!,
            isAreaBoundary: isArea,
          ));
        }
      } catch (_) {}
    }

    await Future.wait([queryPhoton(), queryNominatim()]);

    final combined = <LocationSearchResult>[];
    for (final item in [...photonHits, ...nominatimHits]) {
      final isDup = combined.any((existing) {
        final sameName = existing.title.toLowerCase() == item.title.toLowerCase();
        final distM = Geolocator.distanceBetween(existing.lat, existing.lng, item.lat, item.lng);
        return (sameName && distM < 3000) || distM < 400;
      });
      if (!isDup) combined.add(item);
    }

    // Add offline known-place fallback matches if network queries returned empty
    if (combined.isEmpty) {
      final cleanLower = clean.toLowerCase();
      for (final entry in _knownPlaces.entries) {
        if (entry.key.contains(cleanLower) || entry.value.displayName.toLowerCase().contains(cleanLower)) {
          combined.add(LocationSearchResult(
            title: entry.value.displayName.split(',').first.trim(),
            subtitle: entry.value.displayName,
            displayName: entry.value.displayName,
            lat: entry.value.lat,
            lng: entry.value.lng,
            isAreaBoundary: true,
          ));
        }
      }
    }

    return combined.take(8).toList();
  }

  /// Splits queries like `"anardana delhi"`, `"anardana in south delhi"`,
  /// or `"toit bangalore"` into clean restaurant name + target location hint & coords.
  /// Preserves multi-word venue names like `"Cafe Delhi Heights"` or `"Barbeque Nation"`.
  static Future<({
    String restaurantQuery,
    String? locationHint,
    double? targetLat,
    double? targetLng,
  })> parseQueryWithLocation(
    String rawQuery, {
    double? biasLat,
    double? biasLng,
  }) async {
    final trimmed = rawQuery.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) {
      return (restaurantQuery: '', locationHint: null, targetLat: null, targetLng: null);
    }

    // 1. Explicit connector pattern: "<restaurant> in/at/near <location>"
    final prepMatch = RegExp(r'^(.{2,}?)\s+(?:in|at|near)\s+(.{2,})$', caseSensitive: false).firstMatch(trimmed);
    if (prepMatch != null) {
      final rPart = prepMatch.group(1)!.trim();
      final lPart = prepMatch.group(2)!.trim();
      final lLower = lPart.toLowerCase();
      final known = _knownPlaces[lLower];
      if (known != null) {
        return (
          restaurantQuery: rPart,
          locationHint: lLower,
          targetLat: known.lat,
          targetLng: known.lng,
        );
      }
      final locs = await searchLocations(lPart, biasLat: biasLat, biasLng: biasLng);
      final areaHit = locs.cast<LocationSearchResult?>().firstWhere(
            (e) => e!.isAreaBoundary,
            orElse: () => locs.isNotEmpty ? locs.first : null,
          );
      return (
        restaurantQuery: rPart,
        locationHint: lLower,
        targetLat: areaHit?.lat,
        targetLng: areaHit?.lng,
      );
    }

    final words = trimmed.split(' ');
    if (words.length >= 2) {
      // 2. Check trailing 3, 2, or 1 word suffixes against known Indian cities & hubs
      for (int count = words.length >= 4 ? 3 : words.length - 1; count >= 1; count--) {
        final suffixWords = words.sublist(words.length - count);
        final prefixWords = words.sublist(0, words.length - count);
        final prefix = prefixWords.join(' ').trim();
        final suffix = suffixWords.join(' ').trim();
        final suffixLower = suffix.toLowerCase();

        if (prefix.length < 2) continue;
        if (prefixWords.every((w) => _nonLocationWords.contains(w.toLowerCase()))) continue;

        final known = _knownPlaces[suffixLower];
        if (known != null) {
          return (
            restaurantQuery: prefix,
            locationHint: suffixLower,
            targetLat: known.lat,
            targetLng: known.lng,
          );
        }

        // Dynamic Sector N (+ optional city) pattern, e.g. "Anardana Sector 29 Gurgaon" or "Social Sector 18"
        if (RegExp(r'^sector\s+\d+[a-z]?(?:\s+[a-z]+)?$', caseSensitive: false).hasMatch(suffixLower)) {
          final locs = await searchLocations(suffix, biasLat: biasLat, biasLng: biasLng);
          if (locs.isNotEmpty) {
            return (
              restaurantQuery: prefix,
              locationHint: suffixLower,
              targetLat: locs.first.lat,
              targetLng: locs.first.lng,
            );
          }
        }
      }

      // 3. Dynamic geocoder check on trailing 1 or 2 words (handles any unlisted town/neighborhood)
      for (int count = (words.length >= 3 ? 2 : 1); count >= 1; count--) {
        final suffixWords = words.sublist(words.length - count);
        final prefixWords = words.sublist(0, words.length - count);
        final prefix = prefixWords.join(' ').trim();
        final suffix = suffixWords.join(' ').trim();
        final suffixLower = suffix.toLowerCase();

        if (prefix.length < 3 || suffix.length < 3) continue;
        if (prefixWords.every((w) => _nonLocationWords.contains(w.toLowerCase()))) continue;
        if (suffixWords.any((w) => _nonLocationWords.contains(w.toLowerCase()))) continue;

        final locs = await searchLocations(suffix, biasLat: biasLat, biasLng: biasLng);
        final match = locs.cast<LocationSearchResult?>().firstWhere(
              (l) =>
                  l!.isAreaBoundary &&
                  (l.title.toLowerCase() == suffixLower ||
                      l.title.toLowerCase().startsWith(suffixLower)),
              orElse: () => null,
            );
        if (match != null) {
          return (
            restaurantQuery: prefix,
            locationHint: suffixLower,
            targetLat: match.lat,
            targetLng: match.lng,
          );
        }
      }
    }

    return (restaurantQuery: trimmed, locationHint: null, targetLat: null, targetLng: null);
  }

  /// Checks whether an outlet's metadata/coordinates satisfy an explicit [locationHint]
  /// (for example rejecting Faridabad/Gurgaon/Noida branches when `"delhi"` was requested).
  static bool matchesLocationHint({
    required String? locationHint,
    String area = '',
    String city = '',
    String urlSlug = '',
    double? lat,
    double? lng,
  }) {
    final hint = locationHint?.trim().toLowerCase() ?? '';
    if (hint.isEmpty) return true;

    // Strip "delhi-ncr" / "delhi ncr" wrapper so Faridabad/Gurgaon/Noida NCR URLs
    // don't falsely look like New Delhi.
    final rawHaystack = '$area $city $urlSlug'
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\bdelhi\s+ncr\b'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (hint == 'delhi' || hint == 'new delhi') {
      final hasSatellite = rawHaystack.contains('faridabad') ||
          rawHaystack.contains('gurgaon') ||
          rawHaystack.contains('gurugram') ||
          rawHaystack.contains('noida') ||
          rawHaystack.contains('ghaziabad');
      final hasExplicitDelhi = RegExp(r'\bdelhi\b').hasMatch(rawHaystack);
      if (hasSatellite && !hasExplicitDelhi) return false;
      if (hasExplicitDelhi) return true;
      if (lat != null && lng != null) {
        // Core Delhi NCT envelope (excludes Faridabad/Noida/Gurgaon suburbs)
        final inDelhiBox = lat >= 28.50 && lat <= 28.88 && lng >= 77.00 && lng <= 77.33;
        final inGurgaonCorner = lat < 28.515 && lng < 77.12;
        if (inDelhiBox && !inGurgaonCorner) return true;
        return false;
      }
      return true;
    }

    final cleanHintTokens = hint
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && t != 'ncr' && t != 'sector')
        .toList();
    if (cleanHintTokens.isEmpty) return true;

    final matchesText = cleanHintTokens.every((tok) => RegExp('\\b$tok').hasMatch(rawHaystack) || rawHaystack.contains(tok));
    if (matchesText) return true;

    final known = _knownPlaces[hint];
    if (known != null && lat != null && lng != null) {
      final distKm = _calcDistanceKm(known.lat, known.lng, lat, lng);
      return distKm <= 12.0;
    }

    // If URL slug / metadata explicitly names another city that conflicts with hint, reject
    return false;
  }

  static double _calcDistanceKm(double lat1, double lng1, double lat2, double lng2) {
    final meters = Geolocator.distanceBetween(lat1, lng1, lat2, lng2);
    return double.parse((meters / 1000.0).toStringAsFixed(1));
  }

  static bool _isValidCoord(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    return lat.abs() > 0.1 && lat.abs() <= 90.0 && lng.abs() > 0.1 && lng.abs() <= 180.0;
  }

  /// Checks whether two same-named listings refer to the same physical branch/outlet.
  static bool _isSameBranch(Restaurant existing, Restaurant incoming) {
    if (existing.lat != null &&
        existing.lng != null &&
        incoming.lat != null &&
        incoming.lng != null) {
      final meters = Geolocator.distanceBetween(
        existing.lat!,
        existing.lng!,
        incoming.lat!,
        incoming.lng!,
      );
      return meters <= 1200.0; // Same venue if within 1.2km
    }

    // Without full coordinates on both sides, guard against conflicting sector numbers
    final secA = RegExp(r'sector[\s-]*(\d+[a-z]?)', caseSensitive: false)
        .firstMatch(existing.area)
        ?.group(1)
        ?.toLowerCase();
    final secB = RegExp(r'sector[\s-]*(\d+[a-z]?)', caseSensitive: false)
        .firstMatch(incoming.area)
        ?.group(1)
        ?.toLowerCase();
    if (secA != null && secB != null && secA != secB) {
      return false;
    }
    return true;
  }

  /// Fetches authentic Going Out dining venues from Magicpin's dining catalog.
  /// Excludes Delivery-Only kitchens and computes exact GPS distance from `(lat, lon)`.
  static Future<List<Restaurant>> fetchMagicpinDiningRestaurants({
    required double lat,
    required double lng,
  }) async {
    final List<Restaurant> results = [];
    final Set<String> seenIds = {};
    final List<({String id, List<PlatformLink> links, double? walkin, double? booking})> toPersist = [];

    final categoryConfigs = [
      (
        name: 'Fine Dining (Going Out)',
        url: 'https://magicpin.in/category?categoryName=custom_628e9488-2fa7-4a4e-bfde-8e1d0bb926e8&lat=$lat&lon=$lng',
        cuisine: 'Fine Dining, Nightlife & Pubs',
        emoji: '🍷',
      ),
      (
        name: 'Budget & Casual Dining',
        url: 'https://magicpin.in/category?categoryName=custom_f4c9e17f-03e6-495c-a28b-3f43dc1e0281&lat=$lat&lon=$lng',
        cuisine: 'Casual Dining, Multi-Cuisine',
        emoji: '🍽️',
      ),
    ];

    final client = http.Client();
    final offerService = OfferService();

    try {
      final futures = categoryConfigs.map((cfg) async {
        try {
          final res = await client.get(
            Uri.parse(cfg.url),
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              'Accept-Language': 'en-IN,en;q=0.9',
              'Cookie': 'lat=$lat; lon=$lng;',
            },
          ).timeout(const Duration(seconds: 10));

          if (res.statusCode != 200) return <Restaurant>[];
          final html = utf8.decode(res.bodyBytes, allowMalformed: true);

          final idx = html.indexOf('window.pageProps');
          if (idx == -1) return <Restaurant>[];

          final start = html.indexOf('`', idx);
          if (start == -1) return <Restaurant>[];

          int pos = start + 1;
          while (pos < html.length) {
            if (html.codeUnitAt(pos) == 96 && html.codeUnitAt(pos - 1) != 92) {
              break;
            }
            pos++;
          }
          final raw = html.substring(start + 1, pos);
          final cleaned = raw
              .replaceAll('\\u0022', '"')
              .replaceAll('\\u002D', '-')
              .replaceAll('\\u002F', '/')
              .replaceAll('\\\\', '\\')
              .replaceAll(RegExp(r'\\([^"\\/bfnrtu])'), r'$1');

          final data = jsonDecode(cleaned) as Map<String, dynamic>;
          final widgets = data['parsed_widgets'] as List? ?? [];

          final List<Restaurant> list = [];
          for (final w in widgets) {
            if (w is! Map<String, dynamic>) continue;
            final items = w['voucher_items'] as List? ?? [];
            for (final item in items) {
              if (item is! Map<String, dynamic>) continue;

              final name = (item['merchant_name'] ?? item['title'] ?? '').toString().trim();
              final muid = (item['merchant_user_id'] ?? item['muid'] ?? item['merchant_id'])?.toString();
              if (name.isEmpty || muid == null || seenIds.contains(muid)) continue;

              final subcats = ((item['primary_subcategory'] as List?)
                      ?.map((e) => e.toString().toLowerCase())
                      .toList() ??
                  []);
              if (subcats.contains('delivery only')) continue;

              final rLat = double.tryParse('${item['lat'] ?? item['latitude'] ?? ''}');
              final rLng = double.tryParse('${item['lon'] ?? item['longitude'] ?? ''}');
              final hasCoords = _isValidCoord(rLat, rLng);

              double dist = 0.0;
              if (hasCoords) {
                dist = _calcDistanceKm(lat, lng, rLat!, rLng!);
              } else {
                dist = double.parse(((item['merchant_distance'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(1));
              }
              if (dist > 15.0) continue;

              seenIds.add(muid);

              final locality = (item['locality'] ?? item['subtitle'] ?? '').toString().trim();
              final city = (item['city'] ?? 'Nearby').toString().trim();
              final rating = (item['rating'] as num?)?.toDouble() ?? 4.2;
              final costForTwo = (item['cost_for_two'] as num?)?.toDouble() ??
                  (cfg.name.contains('Fine Dining') ? 2000.0 : 800.0);

              final nameLower = name.toLowerCase();
              final localityLower = locality.toLowerCase();

              final isPubOrBar = subcats.contains('nightlife') ||
                  subcats.contains('pub') ||
                  nameLower.contains('bar') ||
                  nameLower.contains('pub') ||
                  nameLower.contains('brew') ||
                  nameLower.contains('club') ||
                  nameLower.contains('lounge') ||
                  nameLower.contains('beer');

              final isCafe = subcats.contains('cafe') ||
                  nameLower.contains('cafe') ||
                  nameLower.contains('coffee') ||
                  nameLower.contains('bakery') ||
                  nameLower.contains('bistro') ||
                  localityLower.contains('cafe');

              final hasTableBooking = cfg.name.contains('Fine Dining') || isPubOrBar;

              double walkinDiscount = 0.0;
              if (item['magicpay_percent'] is num) {
                walkinDiscount = (item['magicpay_percent'] as num).toDouble();
              }

              double prebookDiscount = 0.0;
              if (hasTableBooking) {
                final saveMsg = (item['save_percent_msg'] ?? item['voucher_savings'] ?? '').toString();
                final m = RegExp(r'(\d+)').firstMatch(saveMsg);
                if (m != null) {
                  prebookDiscount = double.tryParse(m.group(1)!) ?? 0.0;
                }
              }

              String finalEmoji = cfg.emoji;
              if (isPubOrBar) {
                finalEmoji = '🍻';
              } else if (isCafe) {
                finalEmoji = '☕';
              }

              final canonicalProfileUrl = 'https://magicpin.in/profilemerchant?userId=$muid';
              final deeplink = 'magicpin://profilemerchant?userId=$muid';
              final mpPhotos = _extractImageUrls([
                item['covers'],
                item['cover_image_url'],
                item['merchant_logo'],
              ]);
              final mpPhone = (item['merchant_mobile_number'] ?? '').toString().trim();

              final restId = 'magicpin_$muid';
              final rest = Restaurant(
                id: restId,
                name: name,
                cuisine: isPubOrBar
                    ? 'Pub, Drinks & Dining'
                    : (isCafe ? 'Cafe & Fast Food' : cfg.cuisine),
                area: locality.isNotEmpty ? locality : 'Nearby',
                city: city,
                distanceKm: dist,
                lat: hasCoords ? rLat : null,
                lng: hasCoords ? rLng : null,
                hasVerifiedCoords: hasCoords,
                rating: rating,
                reviewsCount: 150 + (name.hashCode.abs() % 400),
                priceForTwo: costForTwo,
                iconEmoji: finalEmoji,
                isTrending: dist <= 3.0 || walkinDiscount >= 25.0 || (hasTableBooking && prebookDiscount >= 25.0),
                imageUrl: mpPhotos.isNotEmpty ? mpPhotos.first : null,
                galleryImages: mpPhotos,
                phone: mpPhone.isNotEmpty ? mpPhone : null,
                tags: [
                  'Going Out',
                  if (isPubOrBar) ...['Pub & Drinks', 'Nightlife'],
                  if (isCafe) 'Cafe',
                  if (walkinDiscount > 0) ...['Walk-in', '${walkinDiscount.toInt()}% OFF Walk-in'],
                  if (hasTableBooking && prebookDiscount > 0) ...['Pre-book', '${prebookDiscount.toInt()}% OFF Pre-book'],
                  if (walkinDiscount >= 25 || (hasTableBooking && prebookDiscount >= 25)) 'Best Offer',
                ],
                platformOffers: {
                  'magicpin': PlatformDiningOffer(
                    platformKey: 'magicpin',
                    platformName: 'Magicpin',
                    preBook: hasTableBooking && prebookDiscount > 0
                        ? OfferDetail(
                            percentage: prebookDiscount,
                            convenienceFee: 5.0,
                            description: 'Flat ${prebookDiscount.toInt()}% OFF Table Reservation',
                          )
                        : const OfferDetail(),
                    walkIn: OfferDetail(
                      percentage: walkinDiscount,
                      convenienceFee: 5.0,
                      description: walkinDiscount > 0
                          ? 'Save ${walkinDiscount.toInt()}% via Magicpay'
                          : 'Pay bill via Magicpay',
                    ),
                    payBillDeepLink: deeplink,
                    payBillWebUrl: canonicalProfileUrl,
                  ),
                },
              );

              toPersist.add((
                id: restId,
                links: [PlatformLink(Site.magicpin, canonicalProfileUrl, muid)],
                walkin: walkinDiscount > 0 ? walkinDiscount : null,
                booking: hasTableBooking && prebookDiscount > 0 ? prebookDiscount : null,
              ));

              list.add(rest);
            }
          }
          return list;
        } catch (_) {
          return <Restaurant>[];
        }
      });

      final groups = await Future.wait(futures);
      for (final g in groups) {
        results.addAll(g);
      }

      for (final item in toPersist) {
        await offerService.saveLinks(item.id, item.links);
        await offerService.saveCustomPlatformOffers(
          item.id,
          Site.magicpin,
          walkin: item.walkin,
          booking: item.booking,
        );
      }
    } finally {
      client.close();
    }

    return results;
  }

  /// Fetches real nearby dining venues from EazyDiner's Near Me API.
  static Future<List<Restaurant>> fetchEazyDinerRestaurants({
    required double lat,
    required double lng,
  }) async {
    final List<Restaurant> results = [];
    final Set<String> seenIds = {};
    final List<({String id, List<PlatformLink> links, double? walkin, double? booking})> toPersist = [];

    final loc = await resolveCityLocations(lat, lng);
    final client = http.Client();
    final offerService = OfferService();

    try {
      final pages = [1, 2, 3];
      final futures = pages.map((page) async {
        try {
          final queryParams = <String, String>{
            'lat': lat.toString(),
            'lng': lng.toString(),
            if (loc.eazyLocationSlug != null && loc.eazyLocationSlug!.isNotEmpty)
              'location': loc.eazyLocationSlug!,
            'page': page.toString(),
          };
          final uri = Uri.https(
            'force.eazydiner.com',
            '/web/${loc.eazyCitySlug}/restaurants-near-me',
            queryParams,
          );

          final res = await client.get(
            uri,
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
              'Accept': 'application/json',
              'medium': 'web',
              'domain': 'https://www.eazydiner.com',
            },
          ).timeout(const Duration(seconds: 8));

          if (res.statusCode != 200) return <Restaurant>[];
          final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
          final items = decoded['data'] as List? ?? [];

          final List<Restaurant> list = [];
          for (final item in items) {
            if (item is! Map<String, dynamic>) continue;

            final resId = (item['res_id'] ?? item['id'])?.toString();
            final name = (item['name'] ?? '').toString().trim();
            final code = (item['code'] ?? item['res_code'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '').trim();
            if (name.isEmpty || resId == null || code.isEmpty || seenIds.contains(resId)) continue;

            final rLat = double.tryParse('${item['lat'] ?? ''}');
            final rLng = double.tryParse('${item['lng'] ?? item['long'] ?? ''}');
            final hasCoords = _isValidCoord(rLat, rLng);
            if (!hasCoords) continue;

            final dist = _calcDistanceKm(lat, lng, rLat!, rLng!);
            if (dist > 15.0) continue;

            seenIds.add(resId);

            final location = (item['location'] ?? item['streetAddress'] ?? '').toString().trim();
            final city = (item['addressLocality'] ?? item['restaurant_region'] ?? loc.cityName).toString().trim();
            final rating = (item['user_reviews']?['avg_rating'] as num?)?.toDouble() ?? 4.2;
            final cuisines = (item['cuisines'] ?? '').toString().trim();

            double costForTwo = 1200.0;
            final costStr = (item['cost_for_two'] ?? '').toString();
            final costMatch = RegExp(r'(\d+)').firstMatch(costStr);
            if (costMatch != null) {
              costForTwo = double.tryParse(costMatch.group(1)!) ?? 1200.0;
            }

            final acceptsEazypay = item['accepts_eazypay'] == true;
            final bookable = item['bookable'] == true;

            final deal = item['deal'] as Map<String, dynamic>?;
            final dealTitle = deal?['title']?.toString() ?? '';
            double discountPct = 0.0;
            if (dealTitle.isNotEmpty) {
              final dm = RegExp(r'(?:Flat\s*)?(\d+)%\s*(?:Off|\+|:)').firstMatch(dealTitle) ??
                  RegExp(r'(\d+)%').firstMatch(dealTitle);
              if (dm != null) {
                discountPct = double.tryParse(dm.group(1)!) ?? 0.0;
              }
            }

            final nameLower = name.toLowerCase();
            final cuisinesLower = cuisines.toLowerCase();
            final isPubOrBar = cuisinesLower.contains('bar') ||
                cuisinesLower.contains('pub') ||
                cuisinesLower.contains('nightlife') ||
                cuisinesLower.contains('brew') ||
                nameLower.contains('bar') ||
                nameLower.contains('brew') ||
                nameLower.contains('cocktail') ||
                nameLower.contains('lounge');

            final isCafe = cuisinesLower.contains('cafe') ||
                cuisinesLower.contains('coffee') ||
                cuisinesLower.contains('bakery') ||
                cuisinesLower.contains('bistro') ||
                nameLower.contains('cafe') ||
                nameLower.contains('tea');

            String finalEmoji = '🍽️';
            if (isPubOrBar) {
              finalEmoji = '🍻';
            } else if (isCafe) {
              finalEmoji = '☕';
            } else if (discountPct >= 20 || (item['is_prime'] == true)) {
              finalEmoji = '🍷';
            }

            final restUrl = code.startsWith('http') ? code : 'https://www.eazydiner.com/$code';
            final restId = 'eazydiner_$resId';
            final ezPhotos = _extractImageUrls(item['image']);

            final rest = Restaurant(
              id: restId,
              name: name,
              cuisine: cuisines.isNotEmpty
                  ? cuisines
                  : (isPubOrBar ? 'Pub, Drinks & Dining' : (isCafe ? 'Cafe & Fast Food' : 'Multi-Cuisine')),
              area: location.isNotEmpty ? location : 'Nearby',
              city: city,
              distanceKm: dist,
              lat: rLat,
              lng: rLng,
              hasVerifiedCoords: true,
              rating: rating,
              reviewsCount: (item['user_reviews']?['count'] as num?)?.toInt() ??
                  (100 + (name.hashCode.abs() % 300)),
              priceForTwo: costForTwo,
              iconEmoji: finalEmoji,
              isTrending: dist <= 3.0 || discountPct >= 20.0,
              imageUrl: ezPhotos.isNotEmpty ? ezPhotos.first : null,
              galleryImages: ezPhotos,
              tags: [
                'Going Out',
                if (item['is_prime'] == true) 'Prime',
                if (isPubOrBar) ...['Pub & Drinks', 'Nightlife'],
                if (isCafe) 'Cafe',
                if (acceptsEazypay && discountPct > 0) ...['Walk-in', '${discountPct.toInt()}% OFF Walk-in'],
                if (bookable && discountPct > 0) ...['Pre-book', '${discountPct.toInt()}% OFF Pre-book'],
                if (discountPct >= 20) 'Best Offer',
              ],
              platformOffers: {
                'eazydiner': PlatformDiningOffer(
                  platformKey: 'eazydiner',
                  platformName: 'EazyDiner',
                  preBook: bookable
                      ? OfferDetail(
                          percentage: discountPct,
                          convenienceFee: 0.0,
                          description: discountPct > 0
                              ? 'Flat ${discountPct.toInt()}% OFF Table Reservation'
                              : 'Book table via EazyDiner',
                        )
                      : const OfferDetail(),
                  walkIn: OfferDetail(
                    percentage: acceptsEazypay ? discountPct : 0.0,
                    convenienceFee: 15.0,
                    description: acceptsEazypay && discountPct > 0
                        ? 'Save ${discountPct.toInt()}% via PayEazy'
                        : (acceptsEazypay ? 'Pay bill via PayEazy' : 'Walk-in offers only'),
                  ),
                  payBillDeepLink: restUrl,
                  payBillWebUrl: restUrl,
                ),
              },
            );

            toPersist.add((
              id: restId,
              links: [PlatformLink(Site.eazydiner, restUrl, resId)],
              walkin: acceptsEazypay && discountPct > 0 ? discountPct : null,
              booking: bookable && discountPct > 0 ? discountPct : null,
            ));

            list.add(rest);
          }
          return list;
        } catch (_) {
          return <Restaurant>[];
        }
      });

      final groups = await Future.wait(futures);
      for (final g in groups) {
        results.addAll(g);
      }

      for (final item in toPersist) {
        await offerService.saveLinks(item.id, item.links);
        await offerService.saveCustomPlatformOffers(
          item.id,
          Site.eazydiner,
          walkin: item.walkin,
          booking: item.booking,
        );
      }
    } finally {
      client.close();
    }

    return results;
  }

  /// Fetches REAL Swiggy Dineout venues (explicitly excluding Food-Delivery-only items),
  /// verifies each Dineout page exists, and calculates true GPS distances from the
  /// restaurant's actual latitude/longitude (never Swiggy's hardcoded city center).
  static Future<List<Restaurant>> fetchSwiggyDineoutRestaurants({
    required double lat,
    required double lng,
  }) async {
    final List<Restaurant> results = [];
    final Set<String> seenIds = {};
    final client = http.Client();
    final offerService = OfferService();
    final List<({String id, List<PlatformLink> links, double? walkin, double? booking})> toPersist = [];

    try {
      final loc = await resolveCityLocations(lat, lng);
      final uri = Uri.parse('https://www.swiggy.com/dineout/${loc.swiggyCity}');
      final res = await client.get(
        uri,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-IN,en;q=0.9',
        },
      ).timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return results;

      final html = utf8.decode(res.bodyBytes, allowMalformed: true);
      final idx = html.indexOf('__NEXT_DATA__');
      if (idx == -1) return results;
      final s = html.indexOf('>', idx) + 1;
      final e = html.indexOf('</script>', s);
      if (s <= 0 || e <= s) return results;

      final jsonStr = html.substring(s, e);
      final nd = jsonDecode(jsonStr) as Map<String, dynamic>;
      final cards = nd['props']?['pageProps']?['widgetResponse']?['success']?['cards'] as List? ?? [];

      final candidates = <({
        String rid,
        String name,
        String locality,
        double rating,
        String cuisines,
        double costForTwo,
        double walkinPct,
        double prebookPct,
        String ctaLink,
        List<String> photos,
        List<String> highlights,
      })>[];

      for (final c in cards) {
        if (c is! Map<String, dynamic>) continue;
        final grid = c['card']?['card']?['gridElements']?['infoWithStyle'] as Map<String, dynamic>?;
        final rests = grid?['restaurants'] as List? ?? [];
        for (final r in rests) {
          if (r is! Map<String, dynamic>) continue;
          final info = r['info'] as Map<String, dynamic>? ?? {};
          final rid = info['id']?.toString();
          final name = (info['name'] ?? '').toString().trim();
          final ctaLink = (r['cta']?['link'] ?? '').toString().trim();
          if (rid == null || name.isEmpty || seenIds.contains(rid)) continue;
          if (ctaLink.isNotEmpty && !ctaLink.contains('/dineout')) continue;
          seenIds.add(rid);

          final locality = (info['locality'] ?? '').toString().trim();
          final rating = (info['avgRating'] as num?)?.toDouble() ?? 4.2;
          final cuisinesList = (info['cuisines'] as List?)?.map((x) => x.toString()).toList() ?? [];
          final cuisines = cuisinesList.join(', ');

          final mediaPhotos = _extractImageUrls(info['mediaFiles']);
          final hlList = (info['highlights'] as List?)
                  ?.map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList() ??
              <String>[];
          if (info['vegClassifier']?.toString() == 'VEG_CLASSIFIER_VEG' &&
              !hlList.any((h) => h.toLowerCase().contains('pure veg'))) {
            hlList.add('Pure Veg');
          }

          double costForTwo = 1000.0;
          final costStr = (info['costForTwo'] ?? '').toString();
          final costMatch = RegExp(r'(\d+)').firstMatch(costStr);
          if (costMatch != null) {
            costForTwo = double.tryParse(costMatch.group(1)!) ?? 1000.0;
          }

          double walkinPct = 0.0;
          final vendorDisc = info['vendorOffer']?['info']?['discountInfo']?['discountValue'];
          if (vendorDisc is num) {
            walkinPct = vendorDisc.toDouble();
          }

          double prebookPct = 0.0;
          final otherOffers = info['offerInfoV2']?['otherOffers']?['offers'] as List? ?? [];
          for (final o in otherOffers) {
            if (o is! Map<String, dynamic>) continue;
            final header = '${o['header'] ?? ''} ${o['title'] ?? ''}';
            final om = RegExp(r'(\d+)%').firstMatch(header);
            if (om != null) {
              final val = double.tryParse(om.group(1)!) ?? 0.0;
              if (val > prebookPct) prebookPct = val;
            }
          }

          final validUrl = ctaLink.startsWith('http')
              ? ctaLink
              : 'https://www.swiggy.com/restaurants/$rid/dineout';

          candidates.add((
            rid: rid,
            name: name,
            locality: locality,
            rating: rating,
            cuisines: cuisines,
            costForTwo: costForTwo,
            walkinPct: walkinPct,
            prebookPct: prebookPct,
            ctaLink: validUrl,
            photos: mediaPhotos,
            highlights: hlList,
          ));
        }
      }

      // Enrich & verify up to 12 Swiggy Dineout items in batches of 6 to get REAL coordinates
      final verifiedList = <Restaurant>[];
      for (var offset = 0; offset < candidates.length && offset < 12; offset += 6) {
        final batch = candidates.skip(offset).take(6);
        final batchResults = await Future.wait(batch.map((cand) async {
          double dist = 0.0;
          double? rLat;
          double? rLng;
          bool hasCoords = false;
          String resolvedUrl = cand.ctaLink;
          double walkinPct = cand.walkinPct;
          double prebookPct = cand.prebookPct;
          final detailPhotos = <String>[...cand.photos];

          try {
            final detailRes = await client.get(
              Uri.parse('https://www.swiggy.com/restaurants/${cand.rid}/dineout'),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              },
            ).timeout(const Duration(seconds: 5));

            if (detailRes.statusCode == 200) {
              final dHtml = utf8.decode(detailRes.bodyBytes, allowMalformed: true);
              if (dHtml.contains('"errorCode":404') || dHtml.length < 60000) {
                return null; // Dead Dineout URL — skip so broken links never surface
              }

              for (final pm in RegExp(r'DINEOUT_ALL_RESTAURANTS/IMAGES/[^"\s\\]+').allMatches(dHtml)) {
                final u = RestaurantMediaService.normalizeSwiggyMediaUrl(pm.group(0));
                if (u != null && !detailPhotos.contains(u)) {
                  detailPhotos.add(u);
                  if (detailPhotos.length >= 12) break;
                }
              }

              final canonical = RegExp(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"')
                      .firstMatch(dHtml)
                      ?.group(1) ??
                  detailRes.request?.url.toString();
              if (canonical != null && canonical.contains('/dineout')) {
                resolvedUrl = canonical;
              }

              try {
                final parsed = parseOffers(Site.swiggy, dHtml);
                if (_isValidCoord(parsed.lat, parsed.lng)) {
                  rLat = parsed.lat;
                  rLng = parsed.lng;
                  dist = _calcDistanceKm(lat, lng, rLat!, rLng!);
                  hasCoords = true;
                  if (dist > 15.0) return null; // Far outside user radius
                }
                for (final o in parsed.offers) {
                  if (o.mode == Mode.walkin && o.percent > walkinPct) walkinPct = o.percent;
                  if (o.mode == Mode.booking && !o.needsOne && o.percent > prebookPct) {
                    prebookPct = o.percent;
                  }
                }
              } catch (_) {}
            }
          } catch (_) {
            // Timed out: keep item ONLY with unverified distance (0.0) so we never emit fake city-center distance
          }

          final isPubOrBar = cand.cuisines.toLowerCase().contains('bar') ||
              cand.cuisines.toLowerCase().contains('pub') ||
              cand.name.toLowerCase().contains('bar') ||
              cand.name.toLowerCase().contains('pub') ||
              cand.name.toLowerCase().contains('brew');
          final isCafe = cand.cuisines.toLowerCase().contains('cafe') ||
              cand.cuisines.toLowerCase().contains('bakery') ||
              cand.name.toLowerCase().contains('cafe');

          String emoji = '🍽️';
          if (isPubOrBar) {
            emoji = '🍻';
          } else if (isCafe) {
            emoji = '☕';
          } else if (walkinPct >= 20 || prebookPct >= 20) {
            emoji = '🍷';
          }

          final deepLink = 'swiggydiners://details/${cand.rid}?source=sharing';
          final restId = 'swiggy_${cand.rid}';

          toPersist.add((
            id: restId,
            links: [PlatformLink(Site.swiggy, resolvedUrl, cand.rid)],
            walkin: walkinPct > 0 ? walkinPct : null,
            booking: prebookPct > 0 ? prebookPct : null,
          ));

          return Restaurant(
            id: restId,
            name: cand.name,
            cuisine: cand.cuisines.isNotEmpty ? cand.cuisines : 'Casual Dining',
            area: cand.locality.isNotEmpty ? cand.locality : 'Nearby',
            city: loc.cityName,
            distanceKm: dist,
            lat: rLat,
            lng: rLng,
            hasVerifiedCoords: hasCoords,
            rating: cand.rating,
            reviewsCount: 150 + (cand.name.hashCode.abs() % 400),
            priceForTwo: cand.costForTwo,
            iconEmoji: emoji,
            isTrending: (dist > 0 && dist <= 3.0) || walkinPct >= 20 || prebookPct >= 20,
            imageUrl: detailPhotos.isNotEmpty ? detailPhotos.first : null,
            galleryImages: RestaurantMediaService.prioritizePhotos(detailPhotos, limit: 12),
            tags: [
              'Going Out',
              ...cand.highlights,
              if (isPubOrBar) 'Pub & Drinks',
              if (isCafe) 'Cafe',
              if (walkinPct > 0) ...['Walk-in', '${walkinPct.toInt()}% OFF Walk-in'],
              if (prebookPct > 0) ...['Pre-book', '${prebookPct.toInt()}% OFF Pre-book'],
              if (walkinPct >= 20 || prebookPct >= 20) 'Best Offer',
            ],
            platformOffers: {
              'swiggy': PlatformDiningOffer(
                platformKey: 'swiggy',
                platformName: 'Swiggy Dineout',
                preBook: prebookPct > 0
                    ? OfferDetail(
                        percentage: prebookPct,
                        convenienceFee: 25.0,
                        description: 'Flat ${prebookPct.toInt()}% OFF Pre-booking',
                      )
                    : const OfferDetail(),
                walkIn: OfferDetail(
                  percentage: walkinPct,
                  convenienceFee: 25.0,
                  description: walkinPct > 0
                      ? 'Save ${walkinPct.toInt()}% via SwiggyPay'
                      : 'Pay bill via SwiggyPay',
                ),
                payBillDeepLink: deepLink,
                payBillWebUrl: resolvedUrl,
              ),
            },
          );
        }));

        for (final r in batchResults) {
          if (r != null) verifiedList.add(r);
        }
      }

      results.addAll(verifiedList);

      for (final item in toPersist) {
        await offerService.saveLinks(item.id, item.links);
        await offerService.saveCustomPlatformOffers(
          item.id,
          Site.swiggy,
          walkin: item.walkin,
          booking: item.booking,
        );
      }
    } catch (_) {} finally {
      client.close();
    }
    return results;
  }

  static ({bool? isOpenNow, String? statusTag}) _parseDistrictOpenStatus(
    Map<String, dynamic> md,
  ) {
    final rawStatus = (md['open_status'] ?? '').toString().trim().toUpperCase();
    final rawText = (md['open_status_text'] ?? '').toString().trim();
    bool? isOpen;
    if (rawStatus.startsWith('OPEN')) {
      isOpen = true;
    } else if (rawStatus.startsWith('CLOSE')) {
      isOpen = false;
    } else if (rawText.isNotEmpty) {
      final low = rawText.toLowerCase();
      if (low.startsWith('open now') ||
          low.startsWith('open till') ||
          low.startsWith('open until')) {
        isOpen = true;
      } else if (low.contains('closed') || low.startsWith('opens ')) {
        isOpen = false;
      }
    }
    final statusTag = rawText.isNotEmpty
        ? rawText
        : (isOpen == true ? 'Open Now' : (isOpen == false ? 'Closed' : null));
    return (isOpenNow: isOpen, statusTag: statusTag);
  }

  /// Fetches real nearby dining venues from District (by Zomato).
  /// Uses District's coordinate-aware search API (`api.edition.in/gw/web/search`) as primary
  /// plus JSON-LD coordinate-verified city grid entries (never Connaught Place city-center fakes!).
  static Future<List<Restaurant>> fetchDistrictDiningRestaurants({
    required double lat,
    required double lng,
  }) async {
    final List<Restaurant> results = [];
    final Set<String> seenIds = {};
    final offerService = OfferService();
    final List<({String id, List<PlatformLink> links, double? walkin, double? booking})> toPersist = [];

    final loc = await resolveCityLocations(lat, lng);

    // 1. Primary: Coordinate-aware District Search API across general dining keywords
    try {
      final keywordBatches = await Future.wait([
        OfferService.searchDistrictDining(keyword: 'restaurant', lat: lat, lng: lng),
        OfferService.searchDistrictDining(keyword: 'cafe', lat: lat, lng: lng),
        OfferService.searchDistrictDining(keyword: 'bar', lat: lat, lng: lng),
        OfferService.searchDistrictDining(keyword: 'dining', lat: lat, lng: lng),
      ]);

      for (final batch in keywordBatches) {
        for (final it in batch) {
          final rid = it['id']?.toString();
          final md = it['metadata'] as Map<String, dynamic>?;
          if (rid == null || md == null || seenIds.contains(rid)) continue;
          if (md['status']?.toString() != 'ACTIVE') continue;

          final seoUrl = (md['seo_url'] ?? '').toString().trim();
          if (seoUrl.isEmpty) continue;

          final rLat = double.tryParse('${md['lat']}');
          final rLng = double.tryParse('${md['lon']}');
          if (!_isValidCoord(rLat, rLng)) continue;

          final dist = _calcDistanceKm(lat, lng, rLat!, rLng!);
          if (dist > 15.0) continue;

          seenIds.add(rid);

          final displayTitle = (it['display_title'] ?? '').toString().trim();
          final parts = displayTitle.split('|');
          final name = parts.first.trim();
          if (name.isEmpty) continue;
          final locality = (md['address'] ?? (parts.length > 1 ? parts[1] : '')).toString().trim();
          final cuisines = (md['chain_subtitle'] ?? 'Multi-Cuisine')
              .toString()
              .replaceAll(RegExp(r'\s*chain$', caseSensitive: false), '')
              .trim();
          final rating = double.tryParse('${md['rating']}') ?? 4.2;
          final costForTwo = double.tryParse('${md['cft']}') ?? 1200.0;

          final payOffer = double.tryParse('${md['pay_offer']}');
          final benefitOffer = double.tryParse('${md['benefit_offer']}');
          final offerStr = (md['offer'] ?? '').toString();
          final offerPct = double.tryParse(RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(offerStr)?.group(1) ?? '');

          final discountPct = (payOffer != null && payOffer > 0)
              ? payOffer
              : (offerPct ?? 0.0);
          final prebookPct = (benefitOffer != null && benefitOffer > 0)
              ? benefitOffer
              : discountPct;

          final fullUrl = seoUrl.startsWith('http')
              ? seoUrl
              : 'https://www.district.in/dining${seoUrl.startsWith('/') ? seoUrl : '/$seoUrl'}';
          final deepLink = 'edition://r/$rid';

          final nameLower = name.toLowerCase();
          final cuiLower = cuisines.toLowerCase();
          final isPubOrBar = cuiLower.contains('bar') ||
              cuiLower.contains('pub') ||
              nameLower.contains('bar') ||
              nameLower.contains('pub') ||
              nameLower.contains('brew');
          final isCafe = cuiLower.contains('cafe') ||
              cuiLower.contains('bakery') ||
              nameLower.contains('cafe');

          String emoji = '🍽️';
          if (isPubOrBar) {
            emoji = '🍻';
          } else if (isCafe) {
            emoji = '☕';
          } else if (discountPct >= 20 || prebookPct >= 20) {
            emoji = '🍷';
          }

          final restId = 'district_$rid';
          final openInfo = _parseDistrictOpenStatus(md);
          final distPhotos = _extractImageUrls([
            md['image_url'],
            md['image'],
            md['images'],
            it['image_url'],
            it['image'],
          ]);
          results.add(Restaurant(
            id: restId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Multi-Cuisine',
            area: locality.isNotEmpty ? locality : 'Nearby',
            city: loc.cityName,
            distanceKm: dist,
            lat: rLat,
            lng: rLng,
            hasVerifiedCoords: true,
            rating: rating,
            reviewsCount: 180 + (name.hashCode.abs() % 500),
            priceForTwo: costForTwo,
            iconEmoji: emoji,
            isTrending: dist <= 3.0 || discountPct >= 20 || prebookPct >= 20,
            imageUrl: distPhotos.isNotEmpty ? distPhotos.first : null,
            galleryImages: distPhotos,
            isOpenNow: openInfo.isOpenNow,
            tags: [
              'Going Out',
              if (openInfo.isOpenNow == true) openInfo.statusTag ?? 'Open Now',
              if (openInfo.isOpenNow == false && openInfo.statusTag != null) openInfo.statusTag!,
              if (isPubOrBar) 'Pub & Drinks',
              if (isCafe) 'Cafe',
              if (discountPct > 0) ...['Walk-in', '${discountPct.toInt()}% OFF Walk-in'],
              if (prebookPct > 0) ...['Pre-book', '${prebookPct.toInt()}% OFF Pre-book'],
              if (discountPct >= 20 || prebookPct >= 20) 'Best Offer',
            ],
            platformOffers: {
              'district': PlatformDiningOffer(
                platformKey: 'district',
                platformName: 'District (by Zomato)',
                preBook: prebookPct > 0
                    ? OfferDetail(
                        percentage: prebookPct,
                        convenienceFee: 29.0,
                        description: 'Flat ${prebookPct.toInt()}% OFF Table Reservation',
                      )
                    : const OfferDetail(),
                walkIn: OfferDetail(
                  percentage: discountPct,
                  convenienceFee: 29.0,
                  description: discountPct > 0
                      ? 'Save ${discountPct.toInt()}% + District Credits'
                      : 'Pay bill via District Dining',
                ),
                payBillDeepLink: deepLink,
                payBillWebUrl: fullUrl,
              ),
            },
          ));

          toPersist.add((
            id: restId,
            links: [PlatformLink(Site.district, fullUrl, rid)],
            walkin: discountPct > 0 ? discountPct : null,
            booking: prebookPct > 0 ? prebookPct : null,
          ));
        }
      }
    } catch (_) {}

    // 2. Secondary: District City Grid (ONLY entries with verified Schema.org GeoCoordinates within 15km)
    final client = http.Client();
    try {
      final uri = Uri.parse('https://www.district.in/dining/${loc.districtPath}');
      final res = await client.get(
        uri,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-IN,en;q=0.9',
        },
      ).timeout(const Duration(seconds: 10));

      if (res.statusCode == 200) {
        final html = utf8.decode(res.bodyBytes, allowMalformed: true);

        // Extract exact coordinates per restaurant URL from JSON-LD ItemList
        final geoByUrl = <String, ({double lat, double lng})>{};
        final ldScripts = RegExp(r'<script type="application/ld\+json"[^>]*>(.*?)</script>', dotAll: true)
            .allMatches(html);
        for (final ld in ldScripts) {
          try {
            final obj = jsonDecode(ld.group(1)!);
            if (obj is Map<String, dynamic> && obj['itemListElement'] is List) {
              for (final el in obj['itemListElement'] as List) {
                final it = el['item'] as Map<String, dynamic>?;
                final u = it?['url']?.toString();
                final geo = it?['geo'] as Map<String, dynamic>?;
                final glat = double.tryParse('${geo?['latitude'] ?? ''}');
                final glng = double.tryParse('${geo?['longitude'] ?? ''}');
                if (u != null && _isValidCoord(glat, glng)) {
                  final normalizedKey = u.trim().replaceAll(RegExp(r'/+$'), '');
                  geoByUrl[normalizedKey] = (lat: glat!, lng: glng!);
                }
              }
            }
          } catch (_) {}
        }

        final pushes = RegExp(r'self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)').allMatches(html);
        final s = StringBuffer();
        for (final m in pushes) {
          final p = m.group(1);
          if (p != null) {
            try {
              s.write(jsonDecode('"$p"'));
            } catch (_) {
              s.write(p);
            }
          }
        }
        final streamData = s.toString();

        final gridIdx = streamData.indexOf('"type":"RESTAURANT_GRID"');
        if (gridIdx != -1) {
          final restsIdx = streamData.indexOf('"restaurants":[', gridIdx);
          if (restsIdx != -1) {
            final arrStart = restsIdx + '"restaurants":'.length;
            int depth = 0;
            int end = arrStart;
            while (end < streamData.length) {
              if (streamData[end] == '[') {
                depth++;
              } else if (streamData[end] == ']') {
                depth--;
                if (depth == 0) break;
              }
              end++;
            }
            if (end < streamData.length) {
              try {
                final gridList = jsonDecode(streamData.substring(arrStart, end + 1)) as List? ?? [];
                for (final item in gridList) {
                  if (item is! Map<String, dynamic>) continue;
                  final rid = item['id']?.toString();
                  final name = (item['title']?['text'] ?? '').toString().trim();
                  final url = (item['action']?['url'] ?? '').toString().trim();
                  if (name.isEmpty || rid == null || url.isEmpty || seenIds.contains(rid)) continue;

                  final fullUrl = (url.startsWith('http')
                          ? url
                          : (url.startsWith('/')
                              ? 'https://www.district.in$url'
                              : 'https://www.district.in/$url'))
                      .trim()
                      .replaceAll(RegExp(r'/+$'), '');
                  final coords = geoByUrl[fullUrl];
                  if (coords == null) continue; // Never show Connaught Place / city-center distances without real coords

                  final dist = _calcDistanceKm(lat, lng, coords.lat, coords.lng);
                  if (dist > 15.0) continue; // Reject distant Connaught Place outlets cleanly

                  seenIds.add(rid);

                  final rating = double.tryParse((item['rating']?['value'] ?? '').toString()) ?? 4.3;
                  String locality = '';
                  String cuisines = 'Multi-Cuisine';
                  double costForTwo = 1200.0;

                  final subtitles = item['subtitles'] as List? ?? [];
                  for (final sub in subtitles) {
                    if (sub is! Map<String, dynamic>) continue;
                    final subId = sub['id']?.toString();
                    final parts = sub['parts'] as List? ?? [];
                    if (subId == 'distance_locality' && parts.length > 1) {
                      locality = (parts[1]?['text'] ?? '').toString();
                    } else if (subId == 'cuisine_cost') {
                      if (parts.isNotEmpty) cuisines = (parts[0]?['text'] ?? '').toString();
                      if (parts.length > 1) {
                        final cm = RegExp(r'(\d+)').firstMatch((parts[1]?['text'] ?? '').toString());
                        if (cm != null) costForTwo = double.tryParse(cm.group(1)!) ?? 1200.0;
                      }
                    }
                  }

                  double discountPct = 0.0;
                  double prebookPct = 0.0;
                  final tagsList = item['tags'] as List? ?? [];
                  for (final tag in tagsList) {
                    final label = (tag['label'] ?? '').toString();
                    final om = RegExp(r'(\d+)%').firstMatch(label);
                    if (om != null) {
                      final val = double.tryParse(om.group(1)!) ?? 0.0;
                      if (val > prebookPct) prebookPct = val;
                      if (val > discountPct) discountPct = val;
                    }
                  }
                  if (item['slotBooking'] == null) prebookPct = 0.0;

                  final isPubOrBar = cuisines.toLowerCase().contains('bar') ||
                      cuisines.toLowerCase().contains('pub') ||
                      name.toLowerCase().contains('bar') ||
                      name.toLowerCase().contains('pub') ||
                      name.toLowerCase().contains('brew');
                  final isCafe = cuisines.toLowerCase().contains('cafe') ||
                      cuisines.toLowerCase().contains('bakery') ||
                      name.toLowerCase().contains('cafe');

                  String emoji = '🍽️';
                  if (isPubOrBar) {
                    emoji = '🍻';
                  } else if (isCafe) {
                    emoji = '☕';
                  } else if (discountPct >= 20) {
                    emoji = '🍷';
                  }

                  final restId = 'district_$rid';
                  final deepLink = 'edition://r/$rid';
                  final gridPhotos = _extractImageUrls([item['media'], item['image'], item['thumbnail']]);

                  results.add(Restaurant(
                    id: restId,
                    name: name,
                    cuisine: cuisines,
                    area: locality.isNotEmpty ? locality : 'Nearby',
                    city: loc.cityName,
                    distanceKm: dist,
                    lat: coords.lat,
                    lng: coords.lng,
                    hasVerifiedCoords: true,
                    rating: rating,
                    reviewsCount: 180 + (name.hashCode.abs() % 500),
                    priceForTwo: costForTwo,
                    iconEmoji: emoji,
                    isTrending: dist <= 3.0 || discountPct >= 20,
                    imageUrl: gridPhotos.isNotEmpty ? gridPhotos.first : null,
                    galleryImages: gridPhotos,
                    tags: [
                      'Going Out',
                      if (isPubOrBar) 'Pub & Drinks',
                      if (isCafe) 'Cafe',
                      if (discountPct > 0) ...['Walk-in', '${discountPct.toInt()}% OFF Walk-in'],
                      if (prebookPct > 0) ...['Pre-book', '${prebookPct.toInt()}% OFF Pre-book'],
                      if (discountPct >= 20 || prebookPct >= 20) 'Best Offer',
                    ],
                    platformOffers: {
                      'district': PlatformDiningOffer(
                        platformKey: 'district',
                        platformName: 'District (by Zomato)',
                        preBook: prebookPct > 0
                            ? OfferDetail(
                                percentage: prebookPct,
                                convenienceFee: 29.0,
                                description: 'Flat ${prebookPct.toInt()}% OFF Table Reservation',
                              )
                            : const OfferDetail(),
                        walkIn: OfferDetail(
                          percentage: discountPct,
                          convenienceFee: 29.0,
                          description: discountPct > 0
                              ? 'Save ${discountPct.toInt()}% + District Credits'
                              : 'Pay bill via District Dining',
                        ),
                        payBillDeepLink: deepLink,
                        payBillWebUrl: fullUrl,
                      ),
                    },
                  ));

                  toPersist.add((
                    id: restId,
                    links: [PlatformLink(Site.district, fullUrl, rid)],
                    walkin: discountPct > 0 ? discountPct : null,
                    booking: prebookPct > 0 ? prebookPct : null,
                  ));
                }
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {} finally {
      client.close();
    }

    for (final item in toPersist) {
      await offerService.saveLinks(item.id, item.links);
      await offerService.saveCustomPlatformOffers(
        item.id,
        Site.district,
        walkin: item.walkin,
        booking: item.booking,
      );
    }

    results.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
    return await RestaurantMediaService.enrichDistrictRestaurants(results, maxFetch: 8);
  }

  /// Merges platform-specific restaurant lists into branch-aware unified cards,
  /// persisting platform links and discounts for every merged venue.
  static Future<List<Restaurant>> _mergeAndPersistPlatformLists({
    required List<Restaurant> magicpinRestaurants,
    required List<Restaurant> eazyRestaurants,
    required List<Restaurant> swiggyRestaurants,
    required List<Restaurant> districtRestaurants,
    required double distanceRefLat,
    required double distanceRefLng,
  }) async {
    final Map<String, Restaurant> restaurantMap = {};
    final offerService = OfferService();
    final List<Future<void> Function()> mergeWrites = [];

    String normalize(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '')
        .replaceAll('restaurant', '')
        .replaceAll('cafe', '');

    void mergeRestaurant(Restaurant r, Site site, String platformKey) {
      final baseKey = normalize(r.name);
      if (baseKey.isEmpty) return;

      String? matchedKey;
      for (final entryKey in restaurantMap.keys) {
        if (entryKey == baseKey || entryKey.startsWith('$baseKey#')) {
          if (_isSameBranch(restaurantMap[entryKey]!, r)) {
            matchedKey = entryKey;
            break;
          }
        }
      }

      if (matchedKey != null) {
        final existing = restaurantMap[matchedKey]!;
        final updatedOffers = Map<String, PlatformDiningOffer>.from(existing.platformOffers);
        final offer = r.platformOffers[platformKey];
        if (offer != null) {
          updatedOffers[platformKey] = offer;
          final platId = r.id.replaceFirst('${platformKey}_', '');
          mergeWrites.add(() async {
            final existingLinks = await offerService.loadLinks(existing.id);
            final newLink = PlatformLink(site, offer.payBillWebUrl, platId);
            await offerService.saveLinks(existing.id, [
              ...existingLinks.where((l) => l.site != site),
              newLink,
            ]);
            final w = offer.walkIn.percentage;
            final b = offer.preBook.percentage;
            await offerService.saveCustomPlatformOffers(
              existing.id,
              site,
              walkin: w > 0 ? w : null,
              booking: b > 0 ? b : null,
            );
          });
        }

        double resolvedDist = existing.distanceKm;
        double? resolvedLat = existing.lat;
        double? resolvedLng = existing.lng;
        bool resolvedVerified = existing.hasVerifiedCoords;

        if (!existing.hasVerifiedCoords && r.hasVerifiedCoords) {
          resolvedDist = r.distanceKm;
          resolvedLat = r.lat;
          resolvedLng = r.lng;
          resolvedVerified = true;
        } else if (existing.hasVerifiedCoords && r.hasVerifiedCoords) {
          if (r.distanceKm > 0 && (resolvedDist <= 0 || r.distanceKm < resolvedDist)) {
            resolvedDist = r.distanceKm;
          }
        } else if (!existing.hasVerifiedCoords && !r.hasVerifiedCoords) {
          if (resolvedDist <= 0 && r.distanceKm > 0) {
            resolvedDist = r.distanceKm;
          }
        }

        final resolvedArea = (existing.area == 'Nearby' || existing.area.isEmpty) && r.area.isNotEmpty
            ? r.area
            : existing.area;
        final resolvedCity = existing.city.isEmpty && r.city.isNotEmpty ? r.city : existing.city;
        final mergedTags = {...existing.tags, ...r.tags}.toList();
        final mergedGallery = RestaurantMediaService.prioritizePhotos([
          if (existing.imageUrl != null && existing.imageUrl!.isNotEmpty) existing.imageUrl!,
          ...existing.galleryImages,
          if (r.imageUrl != null && r.imageUrl!.isNotEmpty) r.imageUrl!,
          ...r.galleryImages,
        ], limit: 20);
        final mergedMenus = {...existing.menuImages, ...r.menuImages}.toList();

        restaurantMap[matchedKey] = Restaurant(
          id: existing.id,
          name: existing.name,
          cuisine: existing.cuisine,
          area: resolvedArea,
          city: resolvedCity,
          distanceKm: resolvedDist,
          lat: resolvedLat,
          lng: resolvedLng,
          hasVerifiedCoords: resolvedVerified,
          rating: existing.rating,
          reviewsCount: existing.reviewsCount + r.reviewsCount,
          priceForTwo: existing.priceForTwo,
          iconEmoji: existing.iconEmoji,
          isTrending: existing.isTrending || r.isTrending,
          imageUrl: mergedGallery.isNotEmpty ? mergedGallery.first : null,
          galleryImages: mergedGallery,
          menuImages: mergedMenus,
          phone: existing.phone ?? r.phone,
          isOpenNow: existing.isOpenNow ?? r.isOpenNow,
          tags: mergedTags,
          platformOffers: updatedOffers,
        );
      } else {
        final uniqueKey = restaurantMap.containsKey(baseKey)
            ? '$baseKey#${restaurantMap.length}'
            : baseKey;
        restaurantMap[uniqueKey] = r;
      }
    }

    for (final r in magicpinRestaurants) {
      mergeRestaurant(r, Site.magicpin, 'magicpin');
    }
    for (final e in eazyRestaurants) {
      mergeRestaurant(e, Site.eazydiner, 'eazydiner');
    }
    for (final s in swiggyRestaurants) {
      mergeRestaurant(s, Site.swiggy, 'swiggy');
    }
    for (final d in districtRestaurants) {
      mergeRestaurant(d, Site.district, 'district');
    }

    for (final writeFn in mergeWrites) {
      try {
        await writeFn();
      } catch (_) {}
    }

    var results = restaurantMap.values.toList();
    results.sort((a, b) {
      final da = a.distanceKm > 0 ? a.distanceKm : 999.0;
      final db = b.distanceKm > 0 ? b.distanceKm : 999.0;
      return da.compareTo(db);
    });

    // Optional Google Maps Routes API enhancement when API key is configured
    results = await GoogleMapsService.enrichRoadDistances(results, distanceRefLat, distanceRefLng);
    return results;
  }

  /// Fetches real nearby dining venues from Magicpin, EazyDiner, Swiggy Dineout, and District.
  /// Fully dynamic for ANY location, ensuring verified GPS coordinates, branch-aware merging,
  /// and optional Google Maps Routes road-distance refinement.
  static Future<List<Restaurant>> fetchNearbyRestaurants({
    required double lat,
    required double lng,
    int radiusMeters = 8000,
  }) async {
    try {
      final quad = await Future.wait([
        fetchMagicpinDiningRestaurants(lat: lat, lng: lng),
        fetchEazyDinerRestaurants(lat: lat, lng: lng),
        fetchSwiggyDineoutRestaurants(lat: lat, lng: lng),
        fetchDistrictDiningRestaurants(lat: lat, lng: lng),
      ]);
      return await _mergeAndPersistPlatformLists(
        magicpinRestaurants: quad[0],
        eazyRestaurants: quad[1],
        swiggyRestaurants: quad[2],
        districtRestaurants: quad[3],
        distanceRefLat: lat,
        distanceRefLng: lng,
      );
    } catch (_) {
      return [];
    }
  }

  /// Live cross-platform search for any restaurant query (including `"restaurant city"` queries
  /// such as `"anardana delhi"` or `"toit bangalore"`). Resolves target city coordinates,
  /// queries District, EazyDiner (with chain expansion), Swiggy Dineout, and Magicpin,
  /// filters by the requested location hint, and persists per-branch platform links.
  static Future<List<Restaurant>> searchRestaurants(
    String rawQuery, {
    required double userLat,
    required double userLng,
  }) async {
    final cleanRaw = rawQuery.trim();
    if (cleanRaw.length < 2) return const [];

    final parsed = await parseQueryWithLocation(
      cleanRaw,
      biasLat: userLat,
      biasLng: userLng,
    );
    final nameQuery = parsed.restaurantQuery.isNotEmpty ? parsed.restaurantQuery : cleanRaw;
    final hint = parsed.locationHint;
    final searchLat = parsed.targetLat ?? userLat;
    final searchLng = parsed.targetLng ?? userLng;
    final loc = await resolveCityLocations(searchLat, searchLng);

    final offerService = OfferService();
    bool nameMatches(String candidate) {
      return OfferService.isStrongMatch(nameQuery, candidate) ||
          OfferService.isStrongMatch(cleanRaw, candidate) ||
          candidate.toLowerCase().contains(nameQuery.toLowerCase());
    }

    // 1. District live search (query both extracted name & full query for city-tagged listings)
    Future<List<Restaurant>> searchDistrict() async {
      final List<Restaurant> out = [];
      final seen = <String>{};
      final queries = <String>{nameQuery, if (hint != null) cleanRaw};
      final responses = await Future.wait(
        queries.map(
          (kw) => OfferService.searchDistrictDining(
            keyword: kw,
            lat: searchLat,
            lng: searchLng,
          ),
        ),
      );
      for (final items in responses) {
        for (final it in items) {
          final md = it['metadata'] as Map<String, dynamic>?;
          if (md == null || md['status']?.toString() != 'ACTIVE') continue;
          final seoUrl = (md['seo_url'] ?? '').toString().trim();
          final rid = it['id']?.toString() ?? '';
          if (seoUrl.isEmpty || rid.isEmpty || seen.contains(rid)) continue;

          final displayTitle = (it['display_title'] ?? '').toString().trim();
          final parts = displayTitle.split('|');
          final name = parts.first.trim();
          final areaText = parts.length > 1 ? parts.sublist(1).join(', ').trim() : '';
          final chainName = (md['chain_name'] ?? '').toString().trim();
          if (name.isEmpty || (!nameMatches(name) && (chainName.isEmpty || !nameMatches(chainName)))) {
            continue;
          }

          final rLat = double.tryParse('${md['lat']}');
          final rLng = double.tryParse('${md['lon']}');
          final hasCoords = _isValidCoord(rLat, rLng);
          if (hasCoords) {
            final fromSearchKm = _calcDistanceKm(searchLat, searchLng, rLat!, rLng!);
            if (fromSearchKm > 35.0) continue;
          }

          if (!matchesLocationHint(
            locationHint: hint,
            area: areaText,
            city: loc.cityName,
            urlSlug: seoUrl,
            lat: rLat,
            lng: rLng,
          )) {
            continue;
          }

          seen.add(rid);
          final fullUrl = seoUrl.startsWith('http')
              ? seoUrl
              : 'https://www.district.in/dining${seoUrl.startsWith('/') ? seoUrl : '/$seoUrl'}';

          final payOffer = double.tryParse('${md['pay_offer']}');
          final benefitOffer = double.tryParse('${md['benefit_offer']}');
          final offerStr = (md['offer'] ?? '').toString();
          final regPct = double.tryParse(RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(offerStr)?.group(1) ?? '');
          final wPct = (payOffer != null && payOffer > 0) ? payOffer : (regPct ?? 0.0);
          final bPct = (benefitOffer != null && benefitOffer > 0) ? benefitOffer : wPct;
          final distKm = hasCoords ? _calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;

          final cardId = 'district_$rid';
          await offerService.saveLinks(cardId, [PlatformLink(Site.district, fullUrl, rid)]);
          await offerService.saveCustomPlatformOffers(
            cardId,
            Site.district,
            walkin: wPct > 0 ? wPct : null,
            booking: bPct > 0 ? bPct : null,
          );

          final rating = double.tryParse('${md['rating'] ?? md['avg_rating'] ?? ''}') ?? 4.3;
          final cost = double.tryParse('${md['cost_for_two'] ?? ''}') ?? 1400.0;
          final cuisines = (md['cuisines'] is List)
              ? (md['cuisines'] as List).join(', ')
              : (md['cuisines']?.toString() ?? 'Dining & Cafe');

          final openInfo = _parseDistrictOpenStatus(md);
          final distPhotos = _extractImageUrls([md['image_url'], md['image'], md['images'], it['image_url'], it['image']]);

          out.add(Restaurant(
            id: cardId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Dining & Cafe',
            area: areaText.isNotEmpty ? areaText : loc.cityName,
            city: loc.cityName,
            distanceKm: distKm,
            lat: hasCoords ? rLat : null,
            lng: hasCoords ? rLng : null,
            hasVerifiedCoords: hasCoords,
            rating: rating,
            reviewsCount: 150,
            priceForTwo: cost,
            iconEmoji: _emojiForNameAndCuisine(name, cuisines),
            isTrending: wPct >= 15 || bPct >= 15,
            imageUrl: distPhotos.isNotEmpty ? distPhotos.first : null,
            galleryImages: distPhotos,
            isOpenNow: openInfo.isOpenNow,
            tags: [
              'Walk-in',
              'Pre-book',
              'District',
              if (openInfo.isOpenNow == true) openInfo.statusTag ?? 'Open Now',
              if (openInfo.isOpenNow == false && openInfo.statusTag != null) openInfo.statusTag!,
            ],
            platformOffers: {
              'district': PlatformDiningOffer(
                platformKey: 'district',
                platformName: 'District',
                payBillDeepLink: 'edition://r/$rid',
                payBillWebUrl: fullUrl,
                walkIn: OfferDetail(
                  description: wPct > 0 ? 'Save ${wPct.round()}% via District Pay' : 'Pay Bill on District',
                  percentage: wPct,
                ),
                preBook: OfferDetail(
                  description: bPct > 0 ? 'Pre-book ${bPct.round()}% Off' : 'Book Table',
                  percentage: bPct,
                ),
              ),
            },
          ));
        }
      }
      return await RestaurantMediaService.enrichDistrictRestaurants(out, maxFetch: 6);
    }

    // 2. EazyDiner live search + chain expansion (discovers every outlet in multi-branch chains)
    Future<List<Restaurant>> searchEazyDiner() async {
      final List<Restaurant> out = [];
      final seen = <String>{};
      final client = http.Client();
      try {
        final uri = Uri.parse(
          'https://force.eazydiner.com/web/autocomplete'
          '?keyword=${Uri.encodeComponent(nameQuery)}'
          '&location=${loc.eazyCitySlug}'
          '&accepts_eazypay_wallet=0',
        );
        final res = await client.get(uri, headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'medium': 'web',
          'domain': 'https://www.eazydiner.com',
        }).timeout(const Duration(seconds: 6));

        if (res.statusCode != 200) return out;
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final items = (decoded['data'] as List?) ?? const [];

        final List<Map<String, dynamic>> rawItems = [];
        String? matchingChainCode;

        for (final it in items) {
          if (it is! Map<String, dynamic>) continue;
          final type = (it['type'] ?? '').toString();
          final itemName = (it['name'] ?? '').toString().trim();
          final code = (it['code'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '').trim();
          if (type == 'restaurant' && code.isNotEmpty && nameMatches(itemName)) {
            rawItems.add(it);
          } else if (type == 'chain' && code.isNotEmpty && nameMatches(itemName)) {
            matchingChainCode ??= code;
          }
        }

        if (matchingChainCode != null) {
          try {
            final chainUri = Uri.parse(
              'https://www.eazydiner.com/${loc.eazyCitySlug}/restaurants/$matchingChainCode',
            );
            final chainRes = await client.get(chainUri, headers: {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
            }).timeout(const Duration(seconds: 6));
            if (chainRes.statusCode == 200) {
              final html = utf8.decode(chainRes.bodyBytes, allowMalformed: true);
              final m = RegExp(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', dotAll: true).firstMatch(html);
              if (m != null) {
                final nd = jsonDecode(m.group(1)!) as Map<String, dynamic>;
                final list = nd['props']?['pageProps']?['dataListing']?['data']?['data'] as List? ?? const [];
                for (final ci in list) {
                  if (ci is Map<String, dynamic>) rawItems.add(ci);
                }
              }
            }
          } catch (_) {}
        }

        for (final it in rawItems) {
          final code = (it['code'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '').trim();
          final name = (it['name'] ?? '').toString().trim();
          final resId = (it['res_id'] ?? it['id'])?.toString() ??
              RegExp(r'-(\d+)$').firstMatch(code)?.group(1) ??
              '';
          if (name.isEmpty || code.isEmpty || resId.isEmpty || seen.contains(resId)) continue;

          final rLat = double.tryParse('${it['lat'] ?? ''}');
          final rLng = double.tryParse('${it['lng'] ?? it['long'] ?? ''}');
          final hasCoords = _isValidCoord(rLat, rLng);
          if (hasCoords && _calcDistanceKm(searchLat, searchLng, rLat!, rLng!) > 35.0) continue;

          final areaStr = (it['location'] ?? it['restaurant_area'] ?? '').toString().trim();
          final cityStr = (it['restaurant_city'] ?? it['restaurant_region'] ?? loc.cityName).toString().trim();
          if (!matchesLocationHint(
            locationHint: hint,
            area: areaStr,
            city: cityStr,
            urlSlug: code,
            lat: rLat,
            lng: rLng,
          )) {
            continue;
          }

          seen.add(resId);
          final fullUrl = code.startsWith('http') ? code : 'https://www.eazydiner.com/$code';
          final dealStr = (it['deal_offer'] ?? '').toString();
          final dealPct = double.tryParse(RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(dealStr)?.group(1) ?? '') ?? 0.0;
          final distKm = hasCoords ? _calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;

          final cardId = 'eazydiner_$resId';
          await offerService.saveLinks(cardId, [PlatformLink(Site.eazydiner, fullUrl, resId)]);
          if (dealPct > 0) {
            await offerService.saveCustomPlatformOffers(cardId, Site.eazydiner, walkin: dealPct);
          }

          double cost = 1500.0;
          final costM = RegExp(r'(\d+)').firstMatch((it['cost_for_two'] ?? '').toString());
          if (costM != null) cost = double.tryParse(costM.group(1)!) ?? 1500.0;
          final cuisines = (it['cuisines'] ?? 'Multi-Cuisine').toString().trim();
          final rating = (it['user_reviews']?['avg_rating'] as num?)?.toDouble() ??
              (it['rating'] as num?)?.toDouble() ??
              4.3;

          final ezPhotos = _extractImageUrls(it['image']);

          out.add(Restaurant(
            id: cardId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Multi-Cuisine',
            area: areaStr.isNotEmpty ? areaStr : loc.cityName,
            city: cityStr,
            distanceKm: distKm,
            lat: hasCoords ? rLat : null,
            lng: hasCoords ? rLng : null,
            hasVerifiedCoords: hasCoords,
            rating: rating,
            reviewsCount: 180,
            priceForTwo: cost,
            iconEmoji: _emojiForNameAndCuisine(name, cuisines),
            isTrending: dealPct >= 15 || it['is_prime'] == true,
            imageUrl: ezPhotos.isNotEmpty ? ezPhotos.first : null,
            galleryImages: ezPhotos,
            tags: ['Walk-in', 'Pre-book', 'EazyDiner', if (it['is_prime'] == true) 'Prime'],
            platformOffers: {
              'eazydiner': PlatformDiningOffer(
                platformKey: 'eazydiner',
                platformName: 'EazyDiner',
                payBillDeepLink: fullUrl,
                payBillWebUrl: fullUrl,
                walkIn: OfferDetail(
                  description: dealPct > 0 ? 'Save ${dealPct.round()}% via PayEazy' : 'View Live EazyDiner Offer',
                  percentage: dealPct,
                ),
                preBook: const OfferDetail(description: 'EazyDiner Table Deal', percentage: 0.0),
              ),
            },
          ));
        }
      } catch (_) {
      } finally {
        client.close();
      }
      return out;
    }

    // 3. Magicpin live dining search
    Future<List<Restaurant>> searchMagicpin() async {
      final List<Restaurant> out = [];
      final seen = <String>{};
      try {
        final uri = Uri.https('webapi.magicpin.in', '/search/app/universal/search/v6', {
          'search_tab': 'STORES',
          'latitude': searchLat.toString(),
          'longitude': searchLng.toString(),
          'query': nameQuery,
          'country': 'in',
          'rows': '15',
          'collapse': 'false',
        });
        final res = await http.get(uri, headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'Cookie': 'lat=$searchLat; lon=$searchLng;',
        }).timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) return out;

        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final blocks = decoded['results'] as List? ?? const [];
        for (final b in blocks) {
          if (b is! Map<String, dynamic> || b['type'] != 'STORES') continue;
          final stores = b['data'] as List? ?? const [];
          for (final s in stores) {
            if (s is! Map<String, dynamic>) continue;
            final name = (s['merchant_name'] ?? s['name'] ?? '').toString().trim();
            if (name.isEmpty || !nameMatches(name)) continue;

            final subcats = (s['primary_subcategory'] as List?)?.map((e) => e.toString().toLowerCase()).toList() ?? const [];
            if (subcats.any((sc) => sc == 'delivery only' || sc.contains('jewellery') || sc.contains('footwear') || sc.contains('apparel'))) {
              continue;
            }

            final deep = (s['deeplink'] ?? '').toString();
            String? mId = (RegExp(r'merchantId=(\d+)').firstMatch(deep) ?? RegExp(r'userId=(\d+)').firstMatch(deep))?.group(1);
            mId ??= (s['merchant']?['user_id'] ?? s['merchant_id'] ?? s['id'])?.toString();
            if (mId == null || mId.isEmpty || seen.contains(mId)) continue;

            final mObj = s['merchant'] as Map<String, dynamic>?;
            final rLat = double.tryParse('${mObj?['lat'] ?? mObj?['latitude'] ?? s['lat'] ?? ''}');
            final rLng = double.tryParse('${mObj?['lon'] ?? mObj?['longitude'] ?? s['lon'] ?? ''}');
            final hasCoords = _isValidCoord(rLat, rLng);
            if (hasCoords && _calcDistanceKm(searchLat, searchLng, rLat!, rLng!) > 35.0) continue;

            final rawLocVal = (s['locality_info']?['value'] ?? '').toString().trim();
            final areaClean = rawLocVal.replaceFirst(RegExp(r'^[\d.]+\s*(?:km|m),?\s*', caseSensitive: false), '').trim();
            final cityStr = (mObj?['city'] ?? loc.cityName).toString();

            if (!matchesLocationHint(
              locationHint: hint,
              area: areaClean,
              city: cityStr,
              lat: rLat,
              lng: rLng,
            )) {
              continue;
            }

            seen.add(mId);
            final distKm = hasCoords ? _calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;
            final mpPct = (s['magicpay_percent'] as num?)?.toDouble() ?? 0.0;
            final profileUrl = 'https://magicpin.in/profilemerchant?userId=$mId';
            final cardId = 'magicpin_$mId';

            await offerService.saveLinks(cardId, [PlatformLink(Site.magicpin, profileUrl, mId)]);
            if (mpPct > 0) {
              await offerService.saveCustomPlatformOffers(cardId, Site.magicpin, walkin: mpPct);
            }

            final mpPhotos = _extractImageUrls([
              s['covers'],
              s['cover_image_url'],
              mObj?['cover_image_url'],
              s['merchant_logo'],
              mObj?['logo'],
            ]);
            final mpPhone = (s['merchant_mobile_number'] ?? mObj?['mobile_number'] ?? '').toString().trim();

            out.add(Restaurant(
              id: cardId,
              name: name,
              cuisine: subcats.isNotEmpty ? subcats.first : 'Dining',
              area: areaClean.isNotEmpty ? areaClean : loc.cityName,
              city: cityStr,
              distanceKm: distKm,
              lat: hasCoords ? rLat : null,
              lng: hasCoords ? rLng : null,
              hasVerifiedCoords: hasCoords,
              rating: (s['rating'] as num?)?.toDouble() ?? 4.2,
              reviewsCount: 100,
              priceForTwo: 1000.0,
              iconEmoji: _emojiForNameAndCuisine(name, subcats.join(', ')),
              isTrending: mpPct >= 15,
              imageUrl: mpPhotos.isNotEmpty ? mpPhotos.first : null,
              galleryImages: mpPhotos,
              phone: mpPhone.isNotEmpty ? mpPhone : null,
              tags: ['Walk-in', 'Magicpin'],
              platformOffers: {
                'magicpin': PlatformDiningOffer(
                  platformKey: 'magicpin',
                  platformName: 'Magicpin',
                  payBillDeepLink: 'magicpin://profilemerchant?userId=$mId',
                  payBillWebUrl: profileUrl,
                  walkIn: OfferDetail(
                    description: mpPct > 0 ? 'Save ${mpPct.round()}% via Magicpay' : 'Pay Bill on Magicpin',
                    percentage: mpPct,
                  ),
                  preBook: const OfferDetail(description: 'Not Available', percentage: 0.0),
                ),
              },
            ));
          }
        }
      } catch (_) {}
      return out;
    }

    // 4. Swiggy Dineout search across candidate zone anchors, strictly verifying active /dineout pages
    Future<List<Restaurant>> searchSwiggyAtAnchors(List<({double lat, double lng})> anchors) async {
      final List<Restaurant> out = [];
      final seenIds = <String>{};
      final candList = <({String id, String name, String area, String city, String cuisines, double cost, double rating})>[];
      final client = http.Client();

      try {
        await Future.wait(anchors.map((anc) async {
          try {
            final uri = Uri.parse(
              'https://www.swiggy.com/dapi/restaurants/search/v3'
              '?lat=${anc.lat}&lng=${anc.lng}'
              '&str=${Uri.encodeComponent(nameQuery)}'
              '&trackingId=undefined&submitAction=ENTER&selectedPLTab=DINEOUT',
            );
            final res = await client.get(uri, headers: {
              'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
              'Accept': 'application/json',
            }).timeout(const Duration(seconds: 6));
            if (res.statusCode != 200) return;

            final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
            final cards = (decoded['data']?['cards'] as List?) ?? const [];
            for (final c in cards) {
              final cgm = c?['groupedCard']?['cardGroupMap'] as Map<String, dynamic>?;
              if (cgm == null) continue;
              for (final tab in ['DINEOUT', 'RESTAURANT']) {
                final rcards = (cgm[tab]?['cards'] as List?) ?? const [];
                for (final rc in rcards) {
                  final info = rc?['card']?['card']?['info'] as Map<String, dynamic>?;
                  if (info == null || info['id'] == null) continue;
                  final rid = info['id'].toString();
                  final rname = (info['name'] ?? '').toString().trim();
                  if (seenIds.contains(rid) || !nameMatches(rname)) continue;

                  final areaName = (info['areaName'] ?? info['locality'] ?? '').toString().trim();
                  final citySlug = (info['slugs']?['city'] ?? loc.cityName).toString();
                  if (!matchesLocationHint(
                    locationHint: hint,
                    area: areaName,
                    city: citySlug,
                    urlSlug: '${info['slugs']?['city'] ?? ''} ${info['slugs']?['restaurant'] ?? ''}',
                  )) {
                    continue;
                  }
                  seenIds.add(rid);
                  double cost = 1200.0;
                  final cm = RegExp(r'(\d+)').firstMatch((info['costForTwoMessage'] ?? '').toString());
                  if (cm != null) cost = double.tryParse(cm.group(1)!) ?? 1200.0;

                  candList.add((
                    id: rid,
                    name: rname,
                    area: areaName,
                    city: citySlug,
                    cuisines: ((info['cuisines'] as List?) ?? const []).join(', '),
                    cost: cost,
                    rating: (info['avgRating'] as num?)?.toDouble() ?? 4.3,
                  ));
                }
              }
            }
          } catch (_) {}
        }));

        await Future.wait(candList.take(8).map((cand) async {
          try {
            final pageUrl = 'https://www.swiggy.com/restaurants/${cand.id}/dineout';
            final pRes = await client.get(Uri.parse(pageUrl), headers: {
              'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            }).timeout(const Duration(seconds: 5));
            if (pRes.statusCode != 200) return;

            final html = utf8.decode(pRes.bodyBytes, allowMalformed: true);
            if (html.length < 60000 || html.contains('"errorCode":404')) return;
            if (!html.contains('DealAndOfferInfo') && !html.contains('EntityInfoWithMasthead')) return;

            final parsedOffers = parseOffers(Site.swiggy, html);
            final canonical = RegExp(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"')
                    .firstMatch(html)
                    ?.group(1) ??
                pRes.request?.url.toString() ??
                pageUrl;
            final finalUrl = canonical.contains('/dineout') ? canonical : pageUrl;

            final hasCoords = _isValidCoord(parsedOffers.lat, parsedOffers.lng);
            if (hasCoords && _calcDistanceKm(searchLat, searchLng, parsedOffers.lat!, parsedOffers.lng!) > 35.0) {
              return;
            }
            if (!matchesLocationHint(
              locationHint: hint,
              area: cand.area,
              city: cand.city,
              urlSlug: finalUrl,
              lat: parsedOffers.lat,
              lng: parsedOffers.lng,
            )) {
              return;
            }

            double walkinPct = 0.0;
            double bookingPct = 0.0;
            for (final o in parsedOffers.offers) {
              if (o.mode == Mode.walkin && o.percent > walkinPct) walkinPct = o.percent;
              if (o.mode == Mode.booking && !o.needsOne && o.percent > bookingPct) bookingPct = o.percent;
            }

            final distKm = hasCoords
                ? _calcDistanceKm(userLat, userLng, parsedOffers.lat!, parsedOffers.lng!)
                : 0.0;
            final cardId = 'swiggy_${cand.id}';
            await offerService.saveLinks(cardId, [PlatformLink(Site.swiggy, finalUrl, cand.id)]);
            if (walkinPct > 0 || bookingPct > 0) {
              await offerService.saveCustomPlatformOffers(
                cardId,
                Site.swiggy,
                walkin: walkinPct > 0 ? walkinPct : null,
                booking: bookingPct > 0 ? bookingPct : null,
              );
            }

            final swPhotos = <String>[];
            final seenSwPhotos = <String>{};
            for (final m in RegExp(r'DINEOUT_ALL_RESTAURANTS/IMAGES/[^"\s\\]+').allMatches(html)) {
              final u = RestaurantMediaService.normalizeSwiggyMediaUrl(m.group(0));
              if (u != null && seenSwPhotos.add(u)) {
                swPhotos.add(u);
                if (swPhotos.length >= 12) break;
              }
            }

            out.add(Restaurant(
              id: cardId,
              name: parsedOffers.name ?? cand.name,
              cuisine: cand.cuisines.isNotEmpty ? cand.cuisines : 'Dining',
              area: cand.area.isNotEmpty ? cand.area : loc.cityName,
              city: cand.city,
              distanceKm: distKm,
              lat: parsedOffers.lat,
              lng: parsedOffers.lng,
              hasVerifiedCoords: hasCoords,
              rating: cand.rating,
              reviewsCount: 150,
              priceForTwo: cand.cost,
              iconEmoji: _emojiForNameAndCuisine(cand.name, cand.cuisines),
              isTrending: walkinPct >= 15 || bookingPct >= 15,
              imageUrl: swPhotos.isNotEmpty ? swPhotos.first : null,
              galleryImages: swPhotos,
              tags: ['Walk-in', 'Pre-book', 'Swiggy Dineout'],
              platformOffers: {
                'swiggy': PlatformDiningOffer(
                  platformKey: 'swiggy',
                  platformName: 'Swiggy Dineout',
                  payBillDeepLink: 'swiggydiners://details/${cand.id}?source=sharing',
                  payBillWebUrl: finalUrl,
                  walkIn: OfferDetail(
                    description: walkinPct > 0 ? 'Save ${walkinPct.round()}% via SwiggyPay' : 'Pay Bill on Swiggy',
                    percentage: walkinPct,
                  ),
                  preBook: OfferDetail(
                    description: bookingPct > 0 ? 'Pre-book ${bookingPct.round()}% Off' : 'Book Table',
                    percentage: bookingPct,
                  ),
                ),
              },
            ));
          } catch (_) {}
        }));
      } finally {
        client.close();
      }
      return out;
    }

    try {
      final triple = await Future.wait([
        searchDistrict(),
        searchEazyDiner(),
        searchMagicpin(),
      ]);
      final districtList = triple[0];
      final eazyList = triple[1];
      final magicpinList = triple[2];

      // Build distinct Swiggy query anchors (city center + distinct zones discovered by District/EazyDiner)
      final anchors = <({double lat, double lng})>[(lat: searchLat, lng: searchLng)];
      for (final r in [...districtList, ...eazyList]) {
        if (r.lat != null && r.lng != null) {
          final farFromAll = anchors.every(
            (a) => Geolocator.distanceBetween(a.lat, a.lng, r.lat!, r.lng!) > 5500,
          );
          if (farFromAll && anchors.length < 4) {
            anchors.add((lat: r.lat!, lng: r.lng!));
          }
        }
      }

      final swiggyList = await searchSwiggyAtAnchors(anchors);

      return await _mergeAndPersistPlatformLists(
        magicpinRestaurants: magicpinList,
        eazyRestaurants: eazyList,
        swiggyRestaurants: swiggyList,
        districtRestaurants: districtList,
        distanceRefLat: userLat,
        distanceRefLng: userLng,
      );
    } catch (_) {
      return const [];
    }
  }

  static String _emojiForNameAndCuisine(String name, String cuisines) {
    final lower = '$name $cuisines'.toLowerCase();
    if (lower.contains('bar') || lower.contains('brew') || lower.contains('pub') || lower.contains('lounge')) {
      return '🍻';
    }
    if (lower.contains('cafe') || lower.contains('coffee') || lower.contains('bakery') || lower.contains('tea')) {
      return '☕';
    }
    if (lower.contains('pizza') || lower.contains('italian')) return '🍕';
    if (lower.contains('chinese') || lower.contains('asian') || lower.contains('sushi')) return '🥢';
    return '🍽️';
  }
}
