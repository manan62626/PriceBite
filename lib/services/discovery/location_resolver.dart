import 'dart:async';
import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import '../../core/http_client.dart';
import '../google_maps_service.dart';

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
  final String? googlePlaceId;

  const LocationSearchResult({
    required this.title,
    required this.subtitle,
    required this.displayName,
    required this.lat,
    required this.lng,
    this.isAreaBoundary = false,
    this.googlePlaceId,
  });

  bool get hasCoordinates => LocationResolver.isValidCoord(lat, lng);
}

/// Resolves device GPS position, reverse geocoded city/hub slugs, forward geocoding,
/// and query location extraction (e.g., `"anardana south delhi"`).
class LocationResolver {
  static const userAgent = 'PriceBite/1.0 (Mobile App; contact@pricebite.internal)';
  static const _nominatimUrl = 'https://nominatim.openstreetmap.org';

  static double calcDistanceKm(double lat1, double lng1, double lat2, double lng2) {
    final meters = Geolocator.distanceBetween(lat1, lng1, lat2, lng2);
    return double.parse((meters / 1000.0).toStringAsFixed(1));
  }

  static bool isValidCoord(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    return lat.abs() > 0.1 && lat.abs() <= 90.0 && lng.abs() > 0.1 && lng.abs() <= 180.0;
  }

  static Future<Position?> getCurrentPosition({bool forceFresh = false}) async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        try {
          return await Geolocator.getLastKnownPosition();
        } catch (_) {
          return null;
        }
      }

      var permission = await Geolocator.checkPermission();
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

  static Future<LocationDetails> getAreaDetails(double lat, double lng) async {
    String locality = '';
    String city = '';
    String state = '';

    try {
      final bdcUri = Uri.parse(
        'https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=$lat&longitude=$lng&localityLanguage=en',
      );
      final bdcRes = await AppHttpClient.instance.get(bdcUri, headers: {
        'User-Agent': userAgent,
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

    try {
      final uri = Uri.parse('$_nominatimUrl/reverse?format=json&lat=$lat&lon=$lng&zoom=14&addressdetails=1');
      final res = await AppHttpClient.instance.get(uri, headers: {
        'User-Agent': userAgent,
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

  static Future<String?> getAreaName(double lat, double lng) async {
    final details = await getAreaDetails(lat, lng);
    return details.displayName;
  }

  static Future<({
    String cityName,
    String eazyCitySlug,
    String? eazyLocationSlug,
    String swiggyCity,
    String districtPath,
  })> resolveCityLocations(double lat, double lng) async {
    final details = await getAreaDetails(lat, lng);
    final text = '${details.locality} ${details.city} ${details.state}'.toLowerCase();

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

    const cityTable = <String, ({String name, String eazy, String swiggy, String dist})>{
      'bengaluru': (name: 'Bengaluru', eazy: 'bengaluru', swiggy: 'bangalore', dist: 'bangalore/restaurants'),
      'bangalore': (name: 'Bengaluru', eazy: 'bengaluru', swiggy: 'bangalore', dist: 'bangalore/restaurants'),
      'mumbai': (name: 'Mumbai', eazy: 'mumbai', swiggy: 'mumbai', dist: 'mumbai/restaurants'),
      'bombay': (name: 'Mumbai', eazy: 'mumbai', swiggy: 'mumbai', dist: 'mumbai/restaurants'),
      'thane': (name: 'Mumbai', eazy: 'mumbai', swiggy: 'mumbai', dist: 'mumbai/restaurants'),
      'navi mumbai': (name: 'Mumbai', eazy: 'mumbai', swiggy: 'mumbai', dist: 'mumbai/restaurants'),
      'pune': (name: 'Pune', eazy: 'pune', swiggy: 'pune', dist: 'pune/restaurants'),
      'hyderabad': (name: 'Hyderabad', eazy: 'hyderabad', swiggy: 'hyderabad', dist: 'hyderabad/restaurants'),
      'secunderabad': (name: 'Hyderabad', eazy: 'hyderabad', swiggy: 'hyderabad', dist: 'hyderabad/restaurants'),
      'kolkata': (name: 'Kolkata', eazy: 'kolkata', swiggy: 'kolkata', dist: 'kolkata/restaurants'),
      'calcutta': (name: 'Kolkata', eazy: 'kolkata', swiggy: 'kolkata', dist: 'kolkata/restaurants'),
      'chennai': (name: 'Chennai', eazy: 'chennai', swiggy: 'chennai', dist: 'chennai/restaurants'),
      'madras': (name: 'Chennai', eazy: 'chennai', swiggy: 'chennai', dist: 'chennai/restaurants'),
      'jaipur': (name: 'Jaipur', eazy: 'jaipur', swiggy: 'jaipur', dist: 'jaipur/restaurants'),
      'ahmedabad': (name: 'Ahmedabad', eazy: 'ahmedabad', swiggy: 'ahmedabad', dist: 'ahmedabad/restaurants'),
      'gandhinagar': (name: 'Ahmedabad', eazy: 'ahmedabad', swiggy: 'ahmedabad', dist: 'ahmedabad/restaurants'),
      'chandigarh': (name: 'Chandigarh', eazy: 'chandigarh-tricity', swiggy: 'chandigarh', dist: 'chandigarh/restaurants'),
      'mohali': (name: 'Chandigarh', eazy: 'chandigarh-tricity', swiggy: 'chandigarh', dist: 'chandigarh/restaurants'),
      'panchkula': (name: 'Chandigarh', eazy: 'chandigarh-tricity', swiggy: 'chandigarh', dist: 'chandigarh/restaurants'),
      'lucknow': (name: 'Lucknow', eazy: 'lucknow', swiggy: 'lucknow', dist: 'lucknow/restaurants'),
      'goa': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'panaji': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'panjim': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'margao': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'vasco': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'mapusa': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'bardez': (name: 'Goa', eazy: 'goa', swiggy: 'goa', dist: 'goa/restaurants'),
      'kochi': (name: 'Kochi', eazy: 'kochi', swiggy: 'kochi', dist: 'kochi/restaurants'),
      'cochin': (name: 'Kochi', eazy: 'kochi', swiggy: 'kochi', dist: 'kochi/restaurants'),
      'ernakulam': (name: 'Kochi', eazy: 'kochi', swiggy: 'kochi', dist: 'kochi/restaurants'),
      'indore': (name: 'Indore', eazy: 'indore', swiggy: 'indore', dist: 'indore/restaurants'),
    };

    for (final entry in cityTable.entries) {
      if (text.contains(entry.key)) {
        final cfg = entry.value;
        return (
          cityName: cfg.name,
          eazyCitySlug: cfg.eazy,
          eazyLocationSlug: null,
          swiggyCity: cfg.swiggy,
          districtPath: cfg.dist,
        );
      }
    }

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

  static const Set<String> _genericCityLabels = {
    'nearby',
    'delhi ncr',
    'ncr',
    'restaurants',
    'current location',
  };

  static const List<({String slug, String display})> _citySlugTable = [
    (slug: 'greater noida', display: 'Greater Noida'),
    (slug: 'central delhi', display: 'Central Delhi'),
    (slug: 'south delhi', display: 'South Delhi'),
    (slug: 'north delhi', display: 'North Delhi'),
    (slug: 'east delhi', display: 'East Delhi'),
    (slug: 'west delhi', display: 'West Delhi'),
    (slug: 'new delhi', display: 'New Delhi'),
    (slug: 'navi mumbai', display: 'Navi Mumbai'),
    (slug: 'gurugram', display: 'Gurugram'),
    (slug: 'gurgaon', display: 'Gurugram'),
    (slug: 'faridabad', display: 'Faridabad'),
    (slug: 'ghaziabad', display: 'Ghaziabad'),
    (slug: 'noida', display: 'Noida'),
    (slug: 'delhi', display: 'Delhi'),
    (slug: 'bengaluru', display: 'Bengaluru'),
    (slug: 'bangalore', display: 'Bengaluru'),
    (slug: 'mumbai', display: 'Mumbai'),
    (slug: 'thane', display: 'Thane'),
    (slug: 'pune', display: 'Pune'),
    (slug: 'hyderabad', display: 'Hyderabad'),
    (slug: 'secunderabad', display: 'Hyderabad'),
    (slug: 'kolkata', display: 'Kolkata'),
    (slug: 'chennai', display: 'Chennai'),
    (slug: 'jaipur', display: 'Jaipur'),
    (slug: 'ahmedabad', display: 'Ahmedabad'),
    (slug: 'gandhinagar', display: 'Gandhinagar'),
    (slug: 'chandigarh', display: 'Chandigarh'),
    (slug: 'mohali', display: 'Mohali'),
    (slug: 'panchkula', display: 'Panchkula'),
    (slug: 'lucknow', display: 'Lucknow'),
    (slug: 'indore', display: 'Indore'),
    (slug: 'kochi', display: 'Kochi'),
    (slug: 'panaji', display: 'Panaji'),
    (slug: 'goa', display: 'Goa'),
    (slug: 'panipat', display: 'Panipat'),
    (slug: 'kurukshetra', display: 'Kurukshetra'),
    (slug: 'ladwa', display: 'Ladwa'),
  ];

  static final RegExp _nonCityTailRe = RegExp(
    r'^(?:sector|sec|phase|block|pocket|floor|level|plot|sco|scf|shop|unit|mall|tower|building|road|marg|lane|street|avenue|market|complex|plaza|near|opp|opposite|behind|india|haryana|uttar\s+pradesh|maharashtra|karnataka|tamil\s+nadu|west\s+bengal|telangana|rajasthan|gujarat|punjab|kerala|madhya\s+pradesh|bihar|odisha|assam|uttarakhand|\d)',
    caseSensitive: false,
  );

  static String _titleCaseCity(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return cleaned;
    if (cleaned == cleaned.toLowerCase()) {
      return cleaned
          .split(RegExp(r'\s+'))
          .where((p) => p.isNotEmpty)
          .map((p) => '${p[0].toUpperCase()}${p.substring(1)}')
          .join(' ');
    }
    return cleaned;
  }

  /// Infers a venue's actual city/zone (e.g. `"West Delhi"` from `"Janakpuri, West Delhi"`
  /// or `"Noida"` from `"/ncr/the-barbeque-company-sector-75-noida"`) instead of blindly
  /// reusing the search query's target city slug.
  static String inferVenueCity({
    String? explicitCity,
    String? area,
    String? urlSlug,
    required String fallbackCity,
  }) {
    final cleanExplicit = (explicitCity ?? '').trim();
    if (cleanExplicit.isNotEmpty &&
        !_genericCityLabels.contains(cleanExplicit.toLowerCase())) {
      return _titleCaseCity(cleanExplicit);
    }

    final cleanArea = (area ?? '').trim();
    if (cleanArea.contains(',')) {
      final parts = cleanArea
          .split(',')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (parts.length >= 2) {
        final tail = parts.last;
        final tailLower = tail.toLowerCase();
        if (!_genericCityLabels.contains(tailLower) &&
            !_nonCityTailRe.hasMatch(tailLower) &&
            tail.length >= 3) {
          return _titleCaseCity(tail);
        }
      }
    }

    final cleanSlug = (urlSlug ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
    if (cleanSlug.isNotEmpty) {
      String? bestDisplay;
      int bestEnd = -1;
      int bestSlugLen = -1;
      for (final entry in _citySlugTable) {
        final m = RegExp('\\b${RegExp.escape(entry.slug)}\\b').allMatches(cleanSlug);
        for (final match in m) {
          if (match.end > bestEnd ||
              (match.end == bestEnd && entry.slug.length > bestSlugLen)) {
            bestEnd = match.end;
            bestSlugLen = entry.slug.length;
            bestDisplay = entry.display;
          }
        }
      }
      if (bestDisplay != null) return bestDisplay;
    }

    if (cleanExplicit.isNotEmpty) return _titleCaseCity(cleanExplicit);
    return _titleCaseCity(fallbackCity);
  }

  static Future<({String citySlug, String? locationSlug})> resolveEazyLocation(
    double lat,
    double lng,
  ) async {
    final loc = await resolveCityLocations(lat, lng);
    return (citySlug: loc.eazyCitySlug, locationSlug: loc.eazyLocationSlug);
  }

  static const Map<String, ({String displayName, double lat, double lng})> knownPlaces = {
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
    'sector 18 noida': (displayName: 'Sector 18, Noida', lat: 28.5708, lng: 77.3261),
    'sector 62 noida': (displayName: 'Sector 62, Noida', lat: 28.6279, lng: 77.3649),
    'sector 63 noida': (displayName: 'Sector 63, Noida', lat: 28.6280, lng: 77.3812),
    'sector 104 noida': (displayName: 'Sector 104, Noida', lat: 28.5416, lng: 77.3665),
    'sector 125 noida': (displayName: 'Sector 125, Noida', lat: 28.5450, lng: 77.3340),
    'sector 126 noida': (displayName: 'Sector 126, Noida', lat: 28.5389, lng: 77.3396),
    'sector 127 noida': (displayName: 'Sector 127, Noida', lat: 28.5335, lng: 77.3458),
    'sector 132 noida': (displayName: 'Sector 132, Noida', lat: 28.5149, lng: 77.3765),
    'sector 135 noida': (displayName: 'Sector 135, Noida', lat: 28.4979, lng: 77.4005),
    'panipat': (displayName: 'Panipat, Haryana', lat: 29.3909, lng: 76.9635),
    'kurukshetra': (displayName: 'Kurukshetra, Haryana', lat: 29.9695, lng: 76.8783),
    'ladwa': (displayName: 'Ladwa, Kurukshetra', lat: 29.9930, lng: 77.0430),
    'panchkula': (displayName: 'Panchkula, Haryana', lat: 30.6942, lng: 76.8606),
    'mohali': (displayName: 'Mohali, Punjab', lat: 30.7046, lng: 76.7179),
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
    'co', 'one', 'two', 'three', 'best', 'near', 'me', 'buzz',
  };

  /// Resolves final `(lat, lng)` for a picked [LocationSearchResult] (fetching Place Details once
  /// on tap when sourced from Google Places Autocomplete).
  static Future<LocationSearchResult?> resolveSearchResultCoordinates(
    LocationSearchResult hit,
  ) async {
    if (hit.hasCoordinates) return hit;
    final pid = hit.googlePlaceId;
    if (pid == null || pid.isEmpty) return null;
    final details = await GoogleMapsService.fetchPlaceDetailsById(pid);
    if (details == null || !isValidCoord(details.lat, details.lng)) return null;
    return LocationSearchResult(
      title: hit.title,
      subtitle: details.formattedAddress ?? hit.subtitle,
      displayName: hit.displayName,
      lat: details.lat!,
      lng: details.lng!,
      isAreaBoundary: hit.isAreaBoundary,
      googlePlaceId: pid,
    );
  }

  static Future<List<LocationSearchResult>> searchLocations(
    String query, {
    double? biasLat,
    double? biasLng,
  }) async {
    final clean = query.trim();
    if (clean.length < 2) return const [];

    final googleHits = <LocationSearchResult>[];
    final photonHits = <LocationSearchResult>[];
    final nominatimHits = <LocationSearchResult>[];
    const areaValues = {
      'city', 'town', 'suburb', 'neighbourhood', 'quarter', 'district',
      'state_district', 'village', 'borough', 'administrative', 'state',
      'locality', 'residential',
    };

    Future<void> queryGoogleAutocomplete() async {
      try {
        final preds = await GoogleMapsService.autocompletePlaces(
          clean,
          biasLat: biasLat,
          biasLng: biasLng,
        );
        for (final p in preds) {
          googleHits.add(LocationSearchResult(
            title: p.title,
            subtitle: p.subtitle,
            displayName: p.displayName,
            lat: 0.0,
            lng: 0.0,
            isAreaBoundary: p.isAreaBoundary,
            googlePlaceId: p.placeId,
          ));
        }
      } catch (_) {}
    }

    Future<void> queryPhoton() async {
      try {
        final params = <String, String>{
          'q': clean,
          'limit': '8',
          if (biasLat != null && biasLng != null) 'lat': biasLat.toString(),
          if (biasLat != null && biasLng != null) 'lon': biasLng.toString(),
        };
        final uri = Uri.https('photon.komoot.io', '/api/', params);
        final res = await AppHttpClient.instance.get(uri, headers: {
          'User-Agent': userAgent,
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
          if (!isValidCoord(lat, lng)) continue;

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
        final res = await AppHttpClient.instance.get(uri, headers: {
          'User-Agent': userAgent,
          'Accept-Language': 'en-IN,en;q=0.9',
        }).timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) return;
        final list = jsonDecode(utf8.decode(res.bodyBytes)) as List? ?? const [];
        for (final it in list) {
          if (it is! Map<String, dynamic>) continue;
          final lat = double.tryParse('${it['lat']}');
          final lng = double.tryParse('${it['lon']}');
          if (!isValidCoord(lat, lng)) continue;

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

    await Future.wait([queryGoogleAutocomplete(), queryPhoton(), queryNominatim()]);

    final cleanLower = clean.toLowerCase();
    final combined = <LocationSearchResult>[];

    // 1. Google Places Autocomplete hits first (covers Sector 126 Noida, local hubs, colonies)
    for (final g in googleHits) {
      final isDup = combined.any((existing) =>
          existing.title.toLowerCase() == g.title.toLowerCase() &&
          existing.displayName.toLowerCase() == g.displayName.toLowerCase());
      if (!isDup) combined.add(g);
    }

    // 2. Known local hubs matching query (guaranteed coords if Place Details isn't called yet)
    for (final entry in knownPlaces.entries) {
      if (entry.key.contains(cleanLower) || entry.value.displayName.toLowerCase().contains(cleanLower)) {
        final kTitle = entry.value.displayName.split(',').first.trim();
        final isDup = combined.any((e) => e.title.toLowerCase() == kTitle.toLowerCase());
        if (!isDup) {
          combined.add(LocationSearchResult(
            title: kTitle,
            subtitle: entry.value.displayName,
            displayName: entry.value.displayName,
            lat: entry.value.lat,
            lng: entry.value.lng,
            isAreaBoundary: true,
          ));
        }
      }
    }

    // 3. OpenStreetMap Photon + Nominatim hits as rich coordinate-backed supplements/fallback
    for (final item in [...photonHits, ...nominatimHits]) {
      final isDup = combined.any((existing) {
        final sameName = existing.title.toLowerCase() == item.title.toLowerCase();
        if (!existing.hasCoordinates) return sameName;
        final distM = Geolocator.distanceBetween(existing.lat, existing.lng, item.lat, item.lng);
        return (sameName && distM < 3000) || distM < 400;
      });
      if (!isDup) combined.add(item);
    }

    return combined.take(8).toList();
  }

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

    final prepMatch = RegExp(r'^(.{2,}?)\s+(?:in|at|near)\s+(.{2,})$', caseSensitive: false).firstMatch(trimmed);
    if (prepMatch != null) {
      final rPart = prepMatch.group(1)!.trim();
      final lPart = prepMatch.group(2)!.trim();
      final lLower = lPart.toLowerCase();
      final known = knownPlaces[lLower];
      if (known != null) {
        return (
          restaurantQuery: rPart,
          locationHint: lLower,
          targetLat: known.lat,
          targetLng: known.lng,
        );
      }
      final locs = await searchLocations(lPart, biasLat: biasLat, biasLng: biasLng);
      final rawHit = locs.cast<LocationSearchResult?>().firstWhere(
            (e) => e!.isAreaBoundary,
            orElse: () => locs.isNotEmpty ? locs.first : null,
          );
      final areaHit = rawHit != null ? (await resolveSearchResultCoordinates(rawHit) ?? rawHit) : null;
      return (
        restaurantQuery: rPart,
        locationHint: lLower,
        targetLat: areaHit != null && areaHit.hasCoordinates ? areaHit.lat : null,
        targetLng: areaHit != null && areaHit.hasCoordinates ? areaHit.lng : null,
      );
    }

    final words = trimmed.split(' ');
    if (words.length >= 2) {
      for (int count = words.length >= 4 ? 3 : words.length - 1; count >= 1; count--) {
        final suffixWords = words.sublist(words.length - count);
        final prefixWords = words.sublist(0, words.length - count);
        final prefix = prefixWords.join(' ').trim();
        final suffix = suffixWords.join(' ').trim();
        final suffixLower = suffix.toLowerCase();

        if (prefix.length < 2) continue;
        if (prefixWords.every((w) => _nonLocationWords.contains(w.toLowerCase()))) continue;

        final known = knownPlaces[suffixLower];
        if (known != null) {
          return (
            restaurantQuery: prefix,
            locationHint: suffixLower,
            targetLat: known.lat,
            targetLng: known.lng,
          );
        }

        if (RegExp(r'^sector\s+\d+[a-z]?(?:\s+[a-z]+)?$', caseSensitive: false).hasMatch(suffixLower)) {
          final locs = await searchLocations(suffix, biasLat: biasLat, biasLng: biasLng);
          if (locs.isNotEmpty) {
            final resolved = await resolveSearchResultCoordinates(locs.first);
            if (resolved != null && resolved.hasCoordinates) {
              return (
                restaurantQuery: prefix,
                locationHint: suffixLower,
                targetLat: resolved.lat,
                targetLng: resolved.lng,
              );
            }
          }
        }
      }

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
          final resolved = await resolveSearchResultCoordinates(match);
          if (resolved != null && resolved.hasCoordinates) {
            return (
              restaurantQuery: prefix,
              locationHint: suffixLower,
              targetLat: resolved.lat,
              targetLng: resolved.lng,
            );
          }
        }
      }
    }

    return (restaurantQuery: trimmed, locationHint: null, targetLat: null, targetLng: null);
  }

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
        final inDelhiBox = lat >= 28.50 && lat <= 28.88 && lng >= 77.00 && lng <= 77.33;
        final inGurgaonCorner = lat < 28.515 && lng < 77.12;
        return inDelhiBox && !inGurgaonCorner;
      }
      return true;
    }

    final cleanHintTokens = hint
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && t != 'ncr' && t != 'sector')
        .toList();
    if (cleanHintTokens.isEmpty) return true;

    final matchesText = cleanHintTokens.every(
      (tok) => RegExp('\\b$tok').hasMatch(rawHaystack) || rawHaystack.contains(tok),
    );
    if (matchesText) return true;

    final known = knownPlaces[hint];
    if (known != null && lat != null && lng != null) {
      final distKm = calcDistanceKm(known.lat, known.lng, lat, lng);
      return distKm <= 12.0;
    }

    return false;
  }
}
