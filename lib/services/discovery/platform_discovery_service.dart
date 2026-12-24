import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import '../../core/extractors.dart';
import '../../core/http_client.dart';
import '../../core/linking.dart';
import '../../core/models.dart';
import 'location_resolver.dart';

class DiscoveredOfferInfo {
  final PlatformLink link;
  final String? offerText;
  final double? parsedPercent;
  final double? walkinPercent;
  final double? bookingPercent;
  final String title;
  final double? lat;
  final double? lng;
  final double? distanceKm;

  const DiscoveredOfferInfo({
    required this.link,
    this.offerText,
    this.parsedPercent,
    this.walkinPercent,
    this.bookingPercent,
    required this.title,
    this.lat,
    this.lng,
    this.distanceKm,
  });
}

/// Cross-platform venue matching and live restaurant auto-discovery helpers.
class PlatformDiscoveryService {
  static double haversineKm(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  static String _generateSearchId() {
    final r = math.Random();
    String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }

  // Keep brand nouns (point, buzz, king, club, house, corner) significant so
  // e.g. "Burger Point" and "Burger Buzz" never falsely cross-match on "burger" alone.
  static const Set<String> _stopwords = {
    'the', 'a', 'an', 'and', '&', 'restaurant', 'restro', 'cafe', 'bar',
    'kitchen', 'dining', 'dine', 'hotel', 'lounge', 'bistro', 'delhi', 'ncr',
    'faridabad', 'pure', 'veg', 'nonveg', 'non-veg', 'food', 'foods',
  };

  static List<String> _significantTokens(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r"['’`´]"), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.length > 1 && !_stopwords.contains(t))
        .map((t) => t.length > 4 && t.endsWith('s') && !t.endsWith('ss') ? t.substring(0, t.length - 1) : t)
        .toList();
  }

  static bool isStrongMatch(String target, String candidate) {
    final tTokens = _significantTokens(target);
    final cTokens = _significantTokens(candidate);
    if (tTokens.isEmpty || cTokens.isEmpty) return false;
    final matches = tTokens.where((t) => cTokens.contains(t)).length;
    if ((matches / tTokens.length) < 0.65) return false;
    // Prevent 2-word distinct names like "Burger Buzz" matching "Burger Point" (only 1/2 = 0.5, plus ensure >=2 matches when >=2 target tokens)
    if (tTokens.length == 2 && matches < 2) {
      // Allow match only if one side is an abbreviation / single remaining token
      return cTokens.length == 1 && matches == 1;
    }
    return true;
  }

  static Map<String, String> _cachedDistrictCookieMap = {};
  static String? _cachedGuestToken;
  static String? _cachedDeviceId;
  static DateTime? _districtCookieTime;

  static Future<void> _ensureDistrictSession() async {
    final now = DateTime.now();
    if (_cachedDistrictCookieMap.isNotEmpty &&
        _districtCookieTime != null &&
        now.difference(_districtCookieTime!).inMinutes < 25) {
      return;
    }
    try {
      final res0 = await AppHttpClient.instance.get(
        Uri.parse('https://www.district.in/dining'),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/124.0.0.0 Safari/537.36',
        },
      ).timeout(const Duration(seconds: 5));

      final rawCookies = res0.headers['set-cookie'] ?? '';
      final map = <String, String>{};
      final cookieRe = RegExp(r'(?:^|,\s*)([A-Za-z0-9_\-]+)=([^;,]*)');
      for (final m in cookieRe.allMatches(rawCookies)) {
        final k = m.group(1)!.trim();
        final v = m.group(2)!.trim();
        final kl = k.toLowerCase();
        if (kl == 'expires' || kl == 'path' || kl == 'domain' || kl == 'max-age') continue;
        if (v.isNotEmpty) map[k] = v;
      }
      _cachedGuestToken = map['x-guest-token'];
      _cachedDeviceId = map['x-device-id'];
      if (map.isNotEmpty) {
        _cachedDistrictCookieMap = map;
        _districtCookieTime = now;
      }
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> searchDistrictDining({
    required String keyword,
    required double lat,
    required double lng,
  }) async {
    try {
      await _ensureDistrictSession();
      if (_cachedDistrictCookieMap.isEmpty) return const [];

      final cookieStr = _cachedDistrictCookieMap.entries.map((e) => '${e.key}=${e.value}').join('; ');
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/124.0.0.0 Safari/537.36',
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'Origin': 'https://www.district.in',
        'Referer': 'https://www.district.in/search?tab=dining',
        'Cookie': cookieStr,
        'x-user-lat': lat.toString(),
        'x-user-lng': lng.toString(),
        'x-gps-lat': lat.toString(),
        'x-gps-lng': lng.toString(),
        'x-country-id': '1',
        'x-is-dining-supported': 'true',
      };
      if (_cachedGuestToken != null) headers['x-guest-token'] = _cachedGuestToken!;
      if (_cachedDeviceId != null) headers['x-device-id'] = _cachedDeviceId!;

      final body = jsonEncode({
        'get_search_results_request_type': 1,
        'post_body': {'hp_selected_tab_id': 'home_v2'},
        'search_id': _generateSearchId(),
        'keyword': keyword,
        'tab_id': 'dining',
      });

      final res = await AppHttpClient.instance
          .post(
            Uri.parse('https://api.edition.in/gw/web/search'),
            headers: headers,
            body: body,
          )
          .timeout(const Duration(seconds: 6));

      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final rawResults = decoded['results'] as List? ?? const [];
      return rawResults
          .whereType<Map<String, dynamic>>()
          .where((it) => it['entity_type'] == 'EntityTypeRes')
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<({
    String cleanRaw,
    String nameQuery,
    String? hint,
    double lat,
    double lng,
    double maxDistKm,
  })?> resolveDiscoveryTarget(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    final cleanRaw = restaurantName.replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ').trim();
    if (cleanRaw.length < 2) return null;

    final parsed = await LocationResolver.parseQueryWithLocation(
      cleanRaw,
      biasLat: lat,
      biasLng: lng,
    );
    final nameQuery = parsed.restaurantQuery
        .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ')
        .trim();
    final effectiveName = nameQuery.length >= 2 ? nameQuery : cleanRaw;
    final effectiveHint = (locationHint != null && locationHint.trim().isNotEmpty)
        ? locationHint.trim().toLowerCase()
        : parsed.locationHint;

    double? targetLat = parsed.targetLat ?? lat;
    double? targetLng = parsed.targetLng ?? lng;
    if (targetLat == null || targetLng == null) {
      try {
        final pos = await LocationResolver.getCurrentPosition();
        if (pos == null) return null;
        targetLat = pos.latitude;
        targetLng = pos.longitude;
      } catch (_) {
        return null;
      }
    }

    final effectiveMaxDist = maxDistKm ?? ((effectiveHint != null && effectiveHint.isNotEmpty) ? 35.0 : 15.0);
    return (
      cleanRaw: cleanRaw,
      nameQuery: effectiveName,
      hint: effectiveHint,
      lat: targetLat,
      lng: targetLng,
      maxDistKm: effectiveMaxDist,
    );
  }

  static Future<DiscoveredOfferInfo?> autoDiscoverDistrict(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await resolveDiscoveryTarget(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );
      if (target == null) return null;

      final clean = target.nameQuery;
      final cleanRaw = target.cleanRaw;
      final userLat = target.lat;
      final userLng = target.lng;

      final queries = <String>{clean, if (cleanRaw.toLowerCase() != clean.toLowerCase()) cleanRaw};
      final responses = await Future.wait(
        queries.map((kw) => searchDistrictDining(keyword: kw, lat: userLat, lng: userLng)),
      );
      final items = <Map<String, dynamic>>[];
      final seenDistrictIds = <String>{};
      for (final batch in responses) {
        for (final it in batch) {
          final id = it['id']?.toString() ?? '';
          if (id.isEmpty || seenDistrictIds.add(id)) items.add(it);
        }
      }

      final candidates = <({
        Map<String, dynamic> item,
        String title,
        String seoUrl,
        double distKm,
        double? rLat,
        double? rLng,
      })>[];

      for (final it in items) {
        final md = it['metadata'] as Map<String, dynamic>?;
        if (md == null || md['status']?.toString() != 'ACTIVE') continue;

        final seoUrl = (md['seo_url'] ?? '').toString().trim();
        if (seoUrl.isEmpty) continue;

        final displayTitle = (it['display_title'] ?? '').toString().trim();
        final primaryName = displayTitle.split('|').first.trim();
        final areaPart = displayTitle.contains('|')
            ? displayTitle.split('|').sublist(1).join(' ').trim()
            : '';
        final chainName = (md['chain_name'] ?? '').toString().trim();
        final matchTarget = primaryName.isNotEmpty ? primaryName : chainName;

        final nameOk = isStrongMatch(clean, matchTarget) ||
            isStrongMatch(cleanRaw, matchTarget) ||
            (chainName.isNotEmpty && (isStrongMatch(clean, chainName) || isStrongMatch(cleanRaw, chainName)));
        if (!nameOk) continue;

        final rLat = double.tryParse('${md['lat']}');
        final rLng = double.tryParse('${md['lon']}');
        double distKm = 999.0;
        if (rLat != null && rLng != null && rLat.abs() > 0.1 && rLng.abs() > 0.1) {
          distKm = haversineKm(userLat, userLng, rLat, rLng);
        } else {
          final rawDist = double.tryParse('${md['raw_dist'] ?? md['dist']}');
          if (rawDist != null) distKm = rawDist;
        }

        if (!LocationResolver.matchesLocationHint(
          locationHint: target.hint,
          area: areaPart,
          urlSlug: seoUrl,
          lat: rLat,
          lng: rLng,
        )) {
          continue;
        }

        if (distKm <= target.maxDistKm) {
          candidates.add((
            item: it,
            title: primaryName.isNotEmpty ? primaryName : clean,
            seoUrl: seoUrl,
            distKm: distKm,
            rLat: rLat,
            rLng: rLng,
          ));
        }
      }

      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => a.distKm.compareTo(b.distKm));
      final best = candidates.first;
      final md = best.item['metadata'] as Map<String, dynamic>;
      final fullUrl = best.seoUrl.startsWith('http')
          ? best.seoUrl
          : 'https://www.district.in/dining${best.seoUrl.startsWith('/') ? best.seoUrl : '/${best.seoUrl}'}';
      final id = best.item['id']?.toString() ?? '';

      final payOffer = double.tryParse('${md['pay_offer']}');
      final benefitOffer = double.tryParse('${md['benefit_offer']}');
      final offerStr = (md['offer'] ?? '').toString();
      final offerRegexPct = double.tryParse(RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(offerStr)?.group(1) ?? '');

      double? walkinPct = (payOffer != null && payOffer > 0) ? payOffer : 0.0;
      double? bookingPct = (benefitOffer != null && benefitOffer > 0) ? benefitOffer : offerRegexPct;

      try {
        final pageRes = await AppHttpClient.instance.get(
          Uri.parse(fullUrl),
          headers: {
            'User-Agent': 'Mozilla/5.0 (Linux; Android 13; SM-G998B) Chrome/124.0.0.0 Mobile Safari/537.36',
            'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          },
        ).timeout(const Duration(seconds: 4));
        if (pageRes.statusCode == 200) {
          final html = utf8.decode(pageRes.bodyBytes, allowMalformed: true);
          final parsed = parseOffers(Site.district, html);
          double maxW = 0.0;
          double maxB = 0.0;
          var hasW = false;
          var hasB = false;
          for (final o in parsed.offers) {
            if (o.mode == Mode.walkin) {
              hasW = true;
              if (o.percent > maxW) maxW = o.percent;
            } else {
              hasB = true;
              if (o.percent > maxB) maxB = o.percent;
            }
          }
          if (hasW || hasB) {
            walkinPct = maxW;
            bookingPct = maxB > 0 ? maxB : bookingPct;
          }
        }
      } catch (_) {}

      final primaryPct = (walkinPct != null && walkinPct > 0) ? walkinPct : bookingPct;

      final offerText = offerStr.isNotEmpty
          ? offerStr
          : (primaryPct != null && primaryPct > 0 ? 'Flat ${primaryPct.round()}% OFF on District' : null);

      return DiscoveredOfferInfo(
        link: PlatformLink(Site.district, fullUrl, id.isNotEmpty ? id : null),
        offerText: offerText,
        parsedPercent: primaryPct,
        walkinPercent: walkinPct,
        bookingPercent: bookingPct,
        title: best.title,
        lat: best.rLat,
        lng: best.rLng,
        distanceKm: best.distKm < 900 ? double.parse(best.distKm.toStringAsFixed(1)) : null,
      );
    } catch (_) {}
    return null;
  }

  /// Ensures Swiggy Dineout URLs point to a specific restaurant page rather than
  /// a generic explore hub such as `/dineout` when the restaurant ID is known.
  static String? sanitizeSwiggyUrl(String? rawUrl, String? id) {
    final cleanRaw = (rawUrl ?? '').trim();
    if (cleanRaw.contains('/restaurants/') &&
        (cleanRaw.startsWith('http://') || cleanRaw.startsWith('https://'))) {
      return cleanRaw;
    }
    final cleanId = (id ?? '').trim();
    if (cleanId.isNotEmpty) {
      return 'https://www.swiggy.com/restaurants/$cleanId/dineout';
    }
    return null;
  }

  static Future<PlatformLink?> verifySwiggyLink(PlatformLink link) async {
    if (link.id == null || link.id!.isEmpty) return null;
    final url = 'https://www.swiggy.com/restaurants/${link.id}/dineout';
    late final http.Response res;
    try {
      res = await AppHttpClient.instance.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      ).timeout(const Duration(seconds: 7));
    } catch (_) {
      return link;
    }

    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) {
      return link.fetchUrl.contains('/restaurants/') ? link : PlatformLink(Site.swiggy, url, link.id);
    }
    final html = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (html.contains('"errorCode":404')) return null;
    if (html.length < 60000) {
      return link.fetchUrl.contains('/restaurants/') ? link : PlatformLink(Site.swiggy, url, link.id);
    }

    try {
      parseOffers(Site.swiggy, html);
    } catch (_) {
      return link.fetchUrl.contains('/restaurants/') ? link : PlatformLink(Site.swiggy, url, link.id);
    }

    final canonical = RegExp(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"')
            .firstMatch(html)
            ?.group(1) ??
        res.request?.url.toString() ??
        url;
    final finalUrl = sanitizeSwiggyUrl(canonical, link.id) ?? url;
    return PlatformLink(Site.swiggy, finalUrl, link.id);
  }

  static Future<DiscoveredOfferInfo?> autoDiscoverSwiggy(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await resolveDiscoveryTarget(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );
      if (target == null) return null;

      final clean = target.nameQuery;
      final cleanRaw = target.cleanRaw;
      final userLat = target.lat;
      final userLng = target.lng;

      final url = 'https://www.swiggy.com/dapi/restaurants/search/v3'
          '?lat=$userLat&lng=$userLng'
          '&str=${Uri.encodeComponent(clean)}'
          '&trackingId=undefined&submitAction=ENTER&selectedPLTab=DINEOUT';
      final res = await AppHttpClient.instance.get(Uri.parse(url), headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 5));

      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final cards = (decoded['data']?['cards'] as List?) ?? [];

      final candidates = <({String id, String name, String area, String slugText, double slaKm, int priority})>[];
      final seen = <String>{};

      void collectFromTab(Map<String, dynamic> cardGroupMap, String tabKey, int priority) {
        final rcards = (cardGroupMap[tabKey]?['cards'] as List?) ?? [];
        for (final rc in rcards) {
          final info = rc?['card']?['card']?['info'] as Map<String, dynamic>?;
          if (info != null && info['id'] != null) {
            final id = info['id'].toString();
            final name = (info['name'] as String? ?? '').trim();
            if (seen.contains(id) || (!isStrongMatch(clean, name) && !isStrongMatch(cleanRaw, name))) {
              continue;
            }
            final areaName = (info['areaName'] ?? info['locality'] ?? '').toString().trim();
            final slugText = '${info['slugs']?['city'] ?? ''} ${info['slugs']?['restaurant'] ?? ''}';
            if (!LocationResolver.matchesLocationHint(
              locationHint: target.hint,
              area: areaName,
              urlSlug: slugText,
            )) {
              continue;
            }
            final travel = (info['sla']?['lastMileTravel'] as num?)?.toDouble() ?? 5.0;
            if (travel <= target.maxDistKm + 3.0) {
              seen.add(id);
              candidates.add((
                id: id,
                name: name,
                area: areaName,
                slugText: slugText,
                slaKm: travel,
                priority: priority,
              ));
            }
          }
        }
      }

      for (final c in cards) {
        final cgm = c?['groupedCard']?['cardGroupMap'] as Map<String, dynamic>?;
        if (cgm == null) continue;
        collectFromTab(cgm, 'DINEOUT', 0);
        collectFromTab(cgm, 'RESTAURANT', 1);
      }

      if (candidates.isEmpty) return null;
      candidates.sort((a, b) {
        final p = a.priority.compareTo(b.priority);
        return p != 0 ? p : a.slaKm.compareTo(b.slaKm);
      });

      for (final cand in candidates.take(4)) {
        try {
          final testUrl = 'https://www.swiggy.com/restaurants/${cand.id}/dineout';
          final pageRes = await AppHttpClient.instance.get(
            Uri.parse(testUrl),
            headers: {
              'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            },
          ).timeout(const Duration(seconds: 5));

          if (pageRes.statusCode != 200) continue;
          final html = utf8.decode(pageRes.bodyBytes, allowMalformed: true);
          if (html.length < 60000 || html.contains('"errorCode":404')) continue;
          if (!html.contains('DealAndOfferInfo') && !html.contains('EntityInfoWithMasthead')) continue;

          PageOffers? parsed;
          try {
            parsed = parseOffers(Site.swiggy, html);
          } catch (_) {
            continue;
          }

          final canonical = RegExp(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"')
                  .firstMatch(html)
                  ?.group(1) ??
              pageRes.request?.url.toString() ??
              testUrl;
          final finalUrl = sanitizeSwiggyUrl(canonical, cand.id) ?? testUrl;

          double? distKm;
          if (parsed.lat != null && parsed.lng != null && parsed.lat!.abs() > 0.1) {
            distKm = haversineKm(userLat, userLng, parsed.lat!, parsed.lng!);
            if (distKm > target.maxDistKm) continue;
          }
          if (!LocationResolver.matchesLocationHint(
            locationHint: target.hint,
            area: cand.area,
            urlSlug: finalUrl,
            lat: parsed.lat,
            lng: parsed.lng,
          )) {
            continue;
          }

          double? bestWalkin;
          double? bestBooking;
          for (final o in parsed.offers) {
            if (o.mode == Mode.walkin && o.percent > 0) {
              if (bestWalkin == null || o.percent > bestWalkin) bestWalkin = o.percent;
            }
            if (o.mode == Mode.booking && o.percent > 0 && !o.needsOne) {
              if (bestBooking == null || o.percent > bestBooking) bestBooking = o.percent;
            }
          }

          return DiscoveredOfferInfo(
            link: PlatformLink(Site.swiggy, finalUrl, cand.id),
            walkinPercent: bestWalkin,
            bookingPercent: bestBooking,
            parsedPercent: bestWalkin ?? bestBooking,
            title: parsed.name ?? cand.name,
            lat: parsed.lat,
            lng: parsed.lng,
            distanceKm: distKm != null ? double.parse(distKm.toStringAsFixed(1)) : null,
            offerText: bestWalkin != null
                ? 'Save ${bestWalkin.round()}% via SwiggyPay'
                : (bestBooking != null ? 'Save ${bestBooking.round()}% Pre-book' : null),
          );
        } catch (_) {}
      }
    } catch (_) {}
    return null;
  }

  static Future<DiscoveredOfferInfo?> autoDiscoverEazyDiner(
    String restaurantName, {
    String? location,
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await resolveDiscoveryTarget(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );
      if (target == null) return null;

      final clean = target.nameQuery;
      final cleanRaw = target.cleanRaw;
      final userLat = target.lat;
      final userLng = target.lng;

      String citySlug = location ?? '';
      if (citySlug.isEmpty) {
        final loc = await LocationResolver.resolveCityLocations(userLat, userLng);
        citySlug = loc.eazyCitySlug;
      }

      final url = 'https://force.eazydiner.com/web/autocomplete'
          '?keyword=${Uri.encodeComponent(clean)}'
          '&location=$citySlug'
          '&accepts_eazypay_wallet=0';

      final res = await AppHttpClient.instance.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'medium': 'web',
          'domain': 'https://www.eazydiner.com',
        },
      ).timeout(const Duration(seconds: 5));

      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final items = (decoded['data'] as List?) ?? [];

        final candidates = <({Map<String, dynamic> item, double distKm, double? rLat, double? rLng, String code})>[];
        final seenCodes = <String>{};
        String? matchingChainCode;

        void considerItem(Map<String, dynamic> it) {
          final name = it['name'] as String? ?? '';
          final code = (it['code'] as String? ?? '').replaceFirst(RegExp(r'^/+'), '').trim();
          if (code.isEmpty || seenCodes.contains(code)) return;
          if (!isStrongMatch(clean, name) && !isStrongMatch(cleanRaw, name)) return;

          final rLat = double.tryParse('${it['lat']}');
          final rLng = double.tryParse('${it['long'] ?? it['lng']}');
          final areaStr = (it['location'] ?? it['restaurant_area'] ?? '').toString();
          final cityStr = (it['restaurant_city'] ?? it['restaurant_region'] ?? '').toString();

          if (!LocationResolver.matchesLocationHint(
            locationHint: target.hint,
            area: areaStr,
            city: cityStr,
            urlSlug: code,
            lat: rLat,
            lng: rLng,
          )) {
            return;
          }

          double distKm = 999.0;
          if (rLat != null && rLng != null && rLat.abs() > 0.1 && rLng.abs() > 0.1) {
            distKm = haversineKm(userLat, userLng, rLat, rLng);
          }
          if (distKm <= target.maxDistKm) {
            seenCodes.add(code);
            candidates.add((item: it, distKm: distKm, rLat: rLat, rLng: rLng, code: code));
          }
        }

        for (final it in items) {
          if (it is! Map<String, dynamic>) continue;
          final type = it['type'] as String?;
          final name = it['name'] as String? ?? '';
          final code = (it['code'] as String? ?? '').replaceFirst(RegExp(r'^/+'), '').trim();
          if (type == 'restaurant') {
            considerItem(it);
          } else if (type == 'chain' &&
              code.isNotEmpty &&
              (isStrongMatch(clean, name) || isStrongMatch(cleanRaw, name))) {
            matchingChainCode ??= code;
          }
        }

        final needsChainExpand = matchingChainCode != null &&
            (candidates.isEmpty || candidates.every((c) => c.distKm > 4.0));
        if (needsChainExpand) {
          try {
            final chainRes = await AppHttpClient.instance.get(
              Uri.parse('https://www.eazydiner.com/$citySlug/restaurants/$matchingChainCode'),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
              },
            ).timeout(const Duration(seconds: 6));
            if (chainRes.statusCode == 200) {
              final chainHtml = utf8.decode(chainRes.bodyBytes, allowMalformed: true);
              final m = RegExp(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', dotAll: true)
                  .firstMatch(chainHtml);
              if (m != null) {
                final nd = jsonDecode(m.group(1)!) as Map<String, dynamic>;
                final chainItems = nd['props']?['pageProps']?['dataListing']?['data']?['data'] as List? ?? const [];
                for (final ci in chainItems) {
                  if (ci is Map<String, dynamic>) considerItem(ci);
                }
              }
            }
          } catch (_) {}
        }

        if (candidates.isNotEmpty) {
          candidates.sort((a, b) => a.distKm.compareTo(b.distKm));
          final best = candidates.first;
          final fullUrl = best.code.startsWith('http')
              ? best.code
              : 'https://www.eazydiner.com/${best.code}';
          final dealOffer = best.item['deal_offer'] as String?;
          double? parsedPct;
          if (dealOffer != null && dealOffer.isNotEmpty) {
            final match = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(dealOffer);
            if (match != null) parsedPct = double.tryParse(match.group(1)!);
          }

          double? walkinPct;
          double? bookingPct;
          bool verifiedPage = false;
          try {
            final pageRes = await AppHttpClient.instance.get(
              Uri.parse(fullUrl),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
              },
            ).timeout(const Duration(seconds: 4));
            if (pageRes.statusCode == 200) {
              final html = utf8.decode(pageRes.bodyBytes, allowMalformed: true);
              final idx = html.indexOf('__NEXT_DATA__');
              if (idx != -1) {
                final s = html.indexOf('>', idx) + 1;
                final e = html.indexOf('</script>', s);
                if (s > 0 && e > s) {
                  final nd = jsonDecode(html.substring(s, e)) as Map<String, dynamic>;
                  final d = nd['props']?['pageProps']?['detailPageV2']?['data'] as Map<String, dynamic>?;
                  if (d != null) {
                    verifiedPage = true;
                    final off = d['offers'] as Map<String, dynamic>?;
                    if (off != null) {
                      final bw = off['best_walkin'] as Map<String, dynamic>?;
                      if (bw != null) {
                        final val = bw['discount']?['value'];
                        if (val is num) walkinPct = val.toDouble();
                      } else {
                        walkinPct = 0.0;
                      }
                      final bd = off['best_deals'];
                      if (bd is Map<String, dynamic>) {
                        final val = bd['discount']?['value'];
                        if (val is num) bookingPct = val.toDouble();
                      } else if (bd is List) {
                        for (final item in bd) {
                          if (item is Map<String, dynamic>) {
                            final val = item['discount']?['value'];
                            if (val is num && val.toDouble() > (bookingPct ?? 0.0)) {
                              bookingPct = val.toDouble();
                            }
                          }
                        }
                      }
                      bookingPct ??= 0.0;
                    }
                  }
                }
              }
            } else if (pageRes.statusCode == 404) {
              return null;
            }
          } catch (_) {}

          if (!verifiedPage && best.code.isEmpty) return null;

          final resId = best.item['res_id']?.toString() ??
              RegExp(r'-(\d+)$').firstMatch(best.code)?.group(1);
          final isPayEazyText = (dealOffer ?? '').toLowerCase().contains('payeazy');
          final effectiveWalkin = verifiedPage
              ? (walkinPct ?? 0.0)
              : (isPayEazyText ? parsedPct : null);
          final effectiveBooking = verifiedPage
              ? bookingPct
              : (!isPayEazyText ? parsedPct : null);

          return DiscoveredOfferInfo(
            link: PlatformLink(Site.eazydiner, fullUrl, resId),
            offerText: (dealOffer != null && dealOffer.isNotEmpty) ? dealOffer : null,
            parsedPercent: (effectiveWalkin != null && effectiveWalkin > 0) ? effectiveWalkin : effectiveBooking,
            walkinPercent: effectiveWalkin,
            bookingPercent: effectiveBooking,
            title: best.item['name'] as String? ?? clean,
            lat: best.rLat,
            lng: best.rLng,
            distanceKm: best.distKm < 900 ? double.parse(best.distKm.toStringAsFixed(1)) : null,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Resolves canonical `/store/` URL for Magicpin when available so mobile webViews
  /// land on the full dining reservation/deal page instead of the Vouchers-only shell.
  static String extractMagicpinCanonicalUrl(String html, String resolvedUri, String fallbackUrl) {
    if (resolvedUri.contains('/store/') && resolvedUri.startsWith('http')) {
      return resolvedUri;
    }
    final canonicalMatch = RegExp(r'<link[^>]+rel="canonical"[^>]+href="(https://magicpin\.in/[^"]+/store/[^"]+)"')
        .firstMatch(html);
    if (canonicalMatch != null) {
      return canonicalMatch.group(1)!;
    }
    final slugMatch = RegExp(r'"(?:storeUrl|merchantUrl|webUrl)"\s*:\s*"(https?://magicpin\.in/[^"]+/store/[^"]+)"')
        .firstMatch(html);
    if (slugMatch != null) {
      return slugMatch.group(1)!;
    }
    return resolvedUri.startsWith('http') ? resolvedUri : fallbackUrl;
  }

  static Future<DiscoveredOfferInfo?> autoDiscoverMagicpin(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await resolveDiscoveryTarget(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );
      if (target == null) return null;

      final clean = target.nameQuery;
      final cleanRaw = target.cleanRaw;
      final userLat = target.lat;
      final userLng = target.lng;

      final params = {
        'search_tab': 'STORES',
        'latitude': userLat.toString(),
        'longitude': userLng.toString(),
        'query': clean,
        'country': 'in',
        'rows': '15',
        'collapse': 'false',
      };
      final uri = Uri.parse('https://webapi.magicpin.in/search/app/universal/search/v6?${Uri(queryParameters: params).query}');

      final res = await AppHttpClient.instance.get(
        uri,
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'Cookie': 'lat=$userLat; lon=$userLng;',
        },
      ).timeout(const Duration(seconds: 5));

      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final results = decoded['results'] as List? ?? [];

        final candidates = <({Map<String, dynamic> store, String mId, String mname, double distKm, double? rLat, double? rLng})>[];

        for (final r in results) {
          if (r is! Map<String, dynamic> || r['type'] != 'STORES') continue;
          final stores = r['data'] as List? ?? [];
          for (final s in stores) {
            if (s is! Map<String, dynamic>) continue;
            final mname = (s['merchant_name'] ?? s['name'] ?? '').toString().trim();
            if (mname.isEmpty || (!isStrongMatch(clean, mname) && !isStrongMatch(cleanRaw, mname))) {
              continue;
            }

            final subcats = (s['primary_subcategory'] as List?)?.map((e) => e.toString().toLowerCase()).toList() ?? const [];
            if (subcats.any((sc) => sc == 'delivery only' || sc.contains('jewellery') || sc.contains('footwear') || sc.contains('apparel'))) {
              continue;
            }

            final deep = (s['deeplink'] ?? '').toString();
            String? mId;
            final mMatch = RegExp(r'merchantId=(\d+)').firstMatch(deep) ??
                RegExp(r'userId=(\d+)').firstMatch(deep);
            if (mMatch != null) mId = mMatch.group(1);
            mId ??= (s['merchant']?['user_id'] ?? s['merchant_id'] ?? s['merchant_user_id'] ?? s['id'])?.toString();
            if (mId == null || mId.isEmpty) continue;

            final mObj = s['merchant'] as Map<String, dynamic>?;
            final rLat = double.tryParse('${mObj?['lat'] ?? mObj?['latitude'] ?? s['lat'] ?? ''}');
            final rLng = double.tryParse('${mObj?['lon'] ?? mObj?['longitude'] ?? s['lon'] ?? ''}');
            final locStr = (s['locality_info']?['value'] ?? '').toString();
            final areaStr = locStr.replaceFirst(RegExp(r'^[\d.]+\s*(?:km|m),?\s*', caseSensitive: false), '');
            final cityStr = (mObj?['city'] ?? '').toString();

            if (!LocationResolver.matchesLocationHint(
              locationHint: target.hint,
              area: areaStr,
              city: cityStr,
              lat: rLat,
              lng: rLng,
            )) {
              continue;
            }

            double distKm = 999.0;
            if (rLat != null && rLng != null && rLat.abs() > 0.1 && rLng.abs() > 0.1) {
              distKm = haversineKm(userLat, userLng, rLat, rLng);
            } else {
              final dm = RegExp(r'^([\d.]+)\s*(km|m)\b', caseSensitive: false).firstMatch(locStr);
              if (dm != null) {
                final v = double.tryParse(dm.group(1)!) ?? 999.0;
                distKm = dm.group(2)!.toLowerCase() == 'm' ? v / 1000.0 : v;
              }
            }

            if (distKm <= target.maxDistKm) {
              candidates.add((store: s, mId: mId, mname: mname, distKm: distKm, rLat: rLat, rLng: rLng));
            }
          }
        }

        candidates.sort((a, b) => a.distKm.compareTo(b.distKm));

        for (final best in candidates.take(2)) {
          final mId = best.mId;
          final profileUrl = 'https://magicpin.in/profilemerchant?userId=$mId';
          String canonicalUrl = profileUrl;
          double walkinPct = 0.0;
          double? bookingPct;
          bool verified = false;

          try {
            final profRes = await AppHttpClient.instance.get(
              Uri.parse(profileUrl),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
                'Cookie': 'lat=$userLat; lon=$userLng;',
              },
            ).timeout(const Duration(seconds: 4));

            if (profRes.statusCode == 200) {
              final resolvedUri = profRes.request?.url.toString() ?? profileUrl;
              final pHtml = utf8.decode(profRes.bodyBytes, allowMalformed: true);
              if (resolvedUri.contains('/store/') || pHtml.contains('__NEXT_DATA__')) {
                verified = true;
                canonicalUrl = extractMagicpinCanonicalUrl(pHtml, resolvedUri, profileUrl);
                try {
                  final parsed = parseOffers(Site.magicpin, pHtml);
                  for (final o in parsed.offers) {
                    if (o.mode == Mode.walkin && o.percent > walkinPct) {
                      walkinPct = o.percent;
                    }
                    if (o.mode == Mode.booking && o.percent > (bookingPct ?? 0.0)) {
                      bookingPct = o.percent;
                    }
                  }
                  bookingPct ??= 0.0;
                } catch (_) {
                  final mpMatch = RegExp(r'"magicpayPercent":\s*(\d+)').firstMatch(pHtml) ??
                      RegExp(r'"magicpay_percentage":\s*(\d+)').firstMatch(pHtml);
                  if (mpMatch != null) walkinPct = double.tryParse(mpMatch.group(1)!) ?? 0.0;
                  final bwMatch = RegExp(r'"bookingWidget":\s*\{.*?"value":\s*"Flat\s*(\d+)%\s*Off"').firstMatch(pHtml);
                  if (bwMatch != null) bookingPct = double.tryParse(bwMatch.group(1)!);
                }
              }
            }
          } catch (_) {}

          if (!verified) continue;

          if (walkinPct == 0.0 && best.store['magicpay_percent'] is num) {
            walkinPct = (best.store['magicpay_percent'] as num).toDouble();
          }

          final primaryPct = walkinPct > 0 ? walkinPct : (bookingPct ?? 0.0);
          final offerText = walkinPct > 0
              ? 'Save ${walkinPct.toInt()}% via Magicpay'
              : (bookingPct != null && bookingPct > 0
                  ? 'Flat ${bookingPct.toInt()}% OFF Pre-book'
                  : null);

          return DiscoveredOfferInfo(
            link: PlatformLink(Site.magicpin, canonicalUrl, mId),
            offerText: offerText,
            parsedPercent: primaryPct > 0 ? primaryPct : null,
            walkinPercent: walkinPct > 0 ? walkinPct : null,
            bookingPercent: bookingPct,
            title: best.mname,
            lat: best.rLat,
            lng: best.rLng,
            distanceKm: best.distKm < 900 ? double.parse(best.distKm.toStringAsFixed(1)) : null,
          );
        }
      }
    } catch (_) {}
    return null;
  }
}
