import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../core/extractors.dart';
import '../core/fetcher.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../core/pricing.dart';
import '../core/state.dart';
import 'account_storage_service.dart';
import 'nearby_service.dart';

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

/// Bridges the core parsing engine to the Flutter app.
/// Handles persisting platform links, settings, wallet, and custom restaurant discounts via shared_preferences.
class OfferService {
  static const _linksKey = 'platform_links_v4';
  static const _settingsKey = 'user_settings_v1';
  static const _walletKey = 'wallet_v1';
  static const _customOffersKey = 'custom_restaurant_offers_v1';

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

  static const _stopwords = {
    'the', 'a', 'an', 'and', '&', 'restaurant', 'restro', 'cafe', 'bar',
    'kitchen', 'dhaba', 'lounge', 'hotel', 'bistro', 'delhi', 'ncr',
    'faridabad', 'corner', 'express', 'house', 'point', 'food', 'foods',
    'pure', 'veg', 'nonveg', 'non-veg', 'dining', 'dine'
  };

  static List<String> _significantTokens(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.length > 1 && !_stopwords.contains(t))
        .toList();
  }

  static bool isStrongMatch(String target, String candidate) {
    final tTokens = _significantTokens(target);
    final cTokens = _significantTokens(candidate);
    if (tTokens.isEmpty || cTokens.isEmpty) return false;
    final matches = tTokens.where((t) => cTokens.contains(t)).length;
    return (matches / tTokens.length) >= 0.6;
  }

  final OfferRepo _repo = OfferRepo();

  // District session cookies cache
  static Map<String, String> _cachedDistrictCookieMap = {};
  static String? _cachedGuestToken;
  static String? _cachedDeviceId;
  static DateTime? _districtCookieTime;

  // ── Settings ──────────────────────────────────────────────────────────────

  Future<Settings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_settingsKey);
    if (raw == null) return Settings();
    try {
      return Settings.fromJson(jsonDecode(raw) as Map);
    } catch (_) {
      return Settings();
    }
  }

  Future<void> saveSettings(Settings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_settingsKey, jsonEncode(s.toJson()));
  }

  // ── Wallet ─────────────────────────────────────────────────────────────────

  static const Map<String, Site> _walletSiteMap = {
    'swiggy': Site.swiggy,
    'eazydiner': Site.eazydiner,
    'district': Site.district,
    'magicpin': Site.magicpin,
  };

  Future<Wallet> loadWallet() async {
    final prefs = await SharedPreferences.getInstance();
    // Wipe deprecated legacy wallet key to permanently clear stale ghost credits
    if (prefs.containsKey(_walletKey)) {
      await prefs.remove(_walletKey);
    }
    final accounts = await AccountStorageService.loadAccounts();
    final lots = <CreditLot>[];
    for (final entry in accounts.entries) {
      final site = _walletSiteMap[entry.key];
      final credits = entry.value.availableCredits;
      if (site != null && credits > 0) {
        lots.add(CreditLot(
          id: '${entry.key}_credits',
          site: site,
          amount: credits,
          note: 'account_credits',
        ));
      }
    }
    return Wallet(lots);
  }

  Future<void> saveWallet(Wallet w) async {
    for (final entry in _walletSiteMap.entries) {
      final avail = w.available(entry.value, DateTime.now());
      await AccountStorageService.updateAccountCredits(entry.key, avail);
    }
  }

  // ── Custom Restaurant Discounts (per restaurant, per platform) ───────────

  Future<Map<String, double>> loadCustomDiscounts(String restaurantId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('${_customOffersKey}_$restaurantId');
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map.map((k, v) => MapEntry(k, (v as num).toDouble()));
    } catch (_) {
      return {};
    }
  }

  Future<void> saveCustomDiscount(String restaurantId, Site site, double percent) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadCustomDiscounts(restaurantId);
    current[site.name] = percent;
    await prefs.setString('${_customOffersKey}_$restaurantId', jsonEncode(current));
  }

  Future<void> saveCustomPlatformOffers(
    String restaurantId,
    Site site, {
    double? walkin,
    double? booking,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadCustomDiscounts(restaurantId);
    if (walkin != null) {
      current['${site.name}_walkin'] = walkin;
      current[site.name] = walkin;
    }
    if (booking != null) {
      current['${site.name}_booking'] = booking;
    } else {
      current.remove('${site.name}_booking');
    }
    await prefs.setString('${_customOffersKey}_$restaurantId', jsonEncode(current));
  }

  // ── Platform Links (per restaurant) ───────────────────────────────────────

  /// Load saved platform links for a given restaurant id.
  Future<List<PlatformLink>> loadLinks(String restaurantId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('${_linksKey}_$restaurantId');
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        return list.map((e) => PlatformLink.fromJson(e as Map)).toList();
      } catch (_) {}
    }
    if (restaurantId.startsWith('magicpin_')) {
      final muid = restaurantId.replaceFirst('magicpin_', '');
      return [
        PlatformLink(
          Site.magicpin,
          'https://magicpin.in/profilemerchant?userId=$muid',
          muid,
        ),
      ];
    }
    return [];
  }

  Future<void> saveLinks(String restaurantId, List<PlatformLink> links) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '${_linksKey}_$restaurantId',
      jsonEncode(links.map((l) => l.toJson()).toList()),
    );
  }

  /// Parse a pasted/shared URL and add it to the restaurant's saved links.
  Future<PlatformLink?> addLinkFromText(String restaurantId, String text) async {
    final link = parseLink(text);
    if (link == null) return null;
    final existing = await loadLinks(restaurantId);
    final updated = [
      ...existing.where((l) => l.site != link.site),
      link,
    ];
    await saveLinks(restaurantId, updated);
    return link;
  }

  // ── Auto-discovery Engines ────────────────────────────────────────────────

  static Future<void> _ensureDistrictSession() async {
    final now = DateTime.now();
    if (_cachedDistrictCookieMap.isNotEmpty &&
        _districtCookieTime != null &&
        now.difference(_districtCookieTime!).inMinutes < 25) {
      return;
    }
    try {
      final res0 = await http.get(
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
        if (k.toLowerCase() == 'expires' || k.toLowerCase() == 'path' || k.toLowerCase() == 'domain' || k.toLowerCase() == 'max-age') {
          continue;
        }
        if (v.isNotEmpty) {
          map[k] = v;
        }
      }
      _cachedGuestToken = map['x-guest-token'];
      _cachedDeviceId = map['x-device-id'];
      if (map.isNotEmpty) {
        _cachedDistrictCookieMap = map;
        _districtCookieTime = now;
      }
    } catch (_) {}
  }

  /// Queries District's coordinate-aware dining search API (`api.edition.in/gw/web/search`).
  /// Returns active `EntityTypeRes` items with exact `(lat, lon)`, `raw_dist`, `seo_url`, and offers.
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

      final res = await http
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

  Future<({
    String cleanRaw,
    String nameQuery,
    String? hint,
    double lat,
    double lng,
    double maxDistKm,
  })?> _resolveDiscoveryTarget(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    final cleanRaw = restaurantName.replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), ' ').trim();
    if (cleanRaw.length < 2) return null;

    final parsed = await NearbyService.parseQueryWithLocation(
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
        final pos = await NearbyService.getCurrentPosition();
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

  /// Auto-discover restaurant and live offer on District by Zomato
  Future<DiscoveredOfferInfo?> autoDiscoverDistrict(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await _resolveDiscoveryTarget(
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
        queries.map(
          (kw) => searchDistrictDining(
            keyword: kw,
            lat: userLat,
            lng: userLng,
          ),
        ),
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
        if (md == null) continue;
        if (md['status']?.toString() != 'ACTIVE') continue;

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

        if (!NearbyService.matchesLocationHint(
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

      final walkinPct = (payOffer != null && payOffer > 0) ? payOffer : offerRegexPct;
      final bookingPct = (benefitOffer != null && benefitOffer > 0) ? benefitOffer : walkinPct;
      final primaryPct = walkinPct ?? bookingPct;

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

  /// Verifies that a Swiggy Dineout link resolves to an active Dineout venue
  /// (not an `errorCode: 404` or empty-cards Food-Delivery-only page) and returns its canonical URL.
  Future<PlatformLink?> verifySwiggyLink(PlatformLink link) async {
    if (link.id == null || link.id!.isEmpty) return null;
    final url = 'https://www.swiggy.com/restaurants/${link.id}/dineout';
    late final http.Response res;
    try {
      res = await http.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      ).timeout(const Duration(seconds: 7));
    } catch (_) {
      return link; // Network error/timeout: don't spuriously erase a valid cached link
    }

    if (res.statusCode != 200) return null;
    final html = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (html.length < 60000 || html.contains('"errorCode":404')) return null;

    try {
      parseOffers(Site.swiggy, html);
    } catch (_) {
      return null; // Shell page without real Dineout cards/offers ("Link is broken")
    }

    final canonical = RegExp(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"')
            .firstMatch(html)
            ?.group(1) ??
        res.request?.url.toString() ??
        url;
    final finalUrl = canonical.contains('/dineout') ? canonical : url;
    return PlatformLink(Site.swiggy, finalUrl, link.id);
  }

  /// Auto-discover restaurant on Swiggy Dineout.
  /// Strictly verifies `/restaurants/<id>/dineout` actually loads as an active Dineout listing
  /// (never Food-Delivery-only listings with `errorCode: 404` that cause "Link is broken").
  Future<DiscoveredOfferInfo?> autoDiscoverSwiggy(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await _resolveDiscoveryTarget(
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
      final res = await http.get(Uri.parse(url), headers: {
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
            if (!NearbyService.matchesLocationHint(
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

      // Verify up to top 4 candidates against Swiggy Dineout page before accepting
      final client = http.Client();
      try {
        for (final cand in candidates.take(4)) {
          try {
            final testUrl = 'https://www.swiggy.com/restaurants/${cand.id}/dineout';
            final pageRes = await client.get(
              Uri.parse(testUrl),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              },
            ).timeout(const Duration(seconds: 5));

            if (pageRes.statusCode != 200) continue;
            final html = utf8.decode(pageRes.bodyBytes, allowMalformed: true);
            if (html.length < 60000 || html.contains('"errorCode":404')) continue;
            if (!html.contains('DealAndOfferInfo') && !html.contains('EntityInfoWithMasthead')) {
              continue;
            }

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
            final finalUrl = canonical.contains('/dineout') ? canonical : testUrl;

            double? distKm;
            if (parsed.lat != null && parsed.lng != null && parsed.lat!.abs() > 0.1) {
              distKm = haversineKm(userLat, userLng, parsed.lat!, parsed.lng!);
              if (distKm > target.maxDistKm) continue; // Wrong city/far branch
            }
            if (!NearbyService.matchesLocationHint(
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
      } finally {
        client.close();
      }
    } catch (_) {}
    return null;
  }

  /// Auto-discover restaurant on Swiggy Dineout (returns link)
  Future<PlatformLink?> autoDiscoverSwiggyLink(
    String restaurantName, {
    double? lat,
    double? lng,
  }) async {
    final info = await autoDiscoverSwiggy(restaurantName, lat: lat, lng: lng);
    return info?.link;
  }

  /// Auto-discover restaurant and live offers on EazyDiner using live city-resolved
  /// autocomplete API plus chain-page expansion for multi-outlet brands.
  Future<DiscoveredOfferInfo?> autoDiscoverEazyDiner(
    String restaurantName, {
    String? location,
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await _resolveDiscoveryTarget(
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
        final loc = await NearbyService.resolveCityLocations(userLat, userLng);
        citySlug = loc.eazyCitySlug;
      }

      final url = 'https://force.eazydiner.com/web/autocomplete'
          '?keyword=${Uri.encodeComponent(clean)}'
          '&location=$citySlug'
          '&accepts_eazypay_wallet=0';

      final res = await http.get(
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

          if (!NearbyService.matchesLocationHint(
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

        // If a matching chain exists and no direct autocomplete hit is close/matching, expand chain outlets
        final needsChainExpand = matchingChainCode != null &&
            (candidates.isEmpty || candidates.every((c) => c.distKm > 4.0));
        if (needsChainExpand) {
          try {
            final chainRes = await http.get(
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
                  if (ci is Map<String, dynamic>) {
                    considerItem(ci);
                  }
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
            if (match != null) {
              parsedPct = double.tryParse(match.group(1)!);
            }
          }

          double? walkinPct;
          double? bookingPct;
          bool verifiedPage = false;
          try {
            final pageRes = await http.get(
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
                      }
                      final bd = off['best_deals'];
                      if (bd is Map<String, dynamic>) {
                        final val = bd['discount']?['value'];
                        if (val is num) bookingPct = val.toDouble();
                      } else if (bd is List && bd.isNotEmpty && bd.first is Map<String, dynamic>) {
                        final val = bd.first['discount']?['value'];
                        if (val is num) bookingPct = val.toDouble();
                      }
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

          return DiscoveredOfferInfo(
            link: PlatformLink(Site.eazydiner, fullUrl, resId),
            offerText: (dealOffer != null && dealOffer.isNotEmpty) ? dealOffer : null,
            parsedPercent: walkinPct ?? bookingPct ?? parsedPct,
            walkinPercent: walkinPct ?? parsedPct,
            bookingPercent: bookingPct,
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

  Future<PlatformLink?> autoDiscoverEazyDinerLink(
    String restaurantName, {
    String? location,
    double? lat,
    double? lng,
  }) async {
    final info = await autoDiscoverEazyDiner(restaurantName, location: location, lat: lat, lng: lng);
    return info?.link;
  }

  /// Auto-discover restaurant on Magicpin using live universal search API.
  /// Excludes Delivery-Only stores, validates proximity and location hints,
  /// and verifies profile URL resolves cleanly.
  Future<DiscoveredOfferInfo?> autoDiscoverMagicpin(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) async {
    try {
      final target = await _resolveDiscoveryTarget(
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

      final res = await http.get(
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

            // Skip delivery-only kitchens and non-dining stores
            final subcats = (s['primary_subcategory'] as List?)?.map((e) => e.toString().toLowerCase()).toList() ?? const [];
            if (subcats.any((sc) => sc == 'delivery only' || sc.contains('jewellery') || sc.contains('footwear') || sc.contains('apparel'))) {
              continue;
            }

            final deep = (s['deeplink'] ?? '').toString();
            String? mId;
            final mMatch = RegExp(r'merchantId=(\d+)').firstMatch(deep) ??
                RegExp(r'userId=(\d+)').firstMatch(deep);
            if (mMatch != null) {
              mId = mMatch.group(1);
            }
            mId ??= (s['merchant']?['user_id'] ?? s['merchant_id'] ?? s['merchant_user_id'] ?? s['id'])?.toString();
            if (mId == null || mId.isEmpty) continue;

            final mObj = s['merchant'] as Map<String, dynamic>?;
            final rLat = double.tryParse('${mObj?['lat'] ?? mObj?['latitude'] ?? s['lat'] ?? ''}');
            final rLng = double.tryParse('${mObj?['lon'] ?? mObj?['longitude'] ?? s['lon'] ?? ''}');
            final locStr = (s['locality_info']?['value'] ?? '').toString();
            final areaStr = locStr.replaceFirst(RegExp(r'^[\d.]+\s*(?:km|m),?\s*', caseSensitive: false), '');
            final cityStr = (mObj?['city'] ?? '').toString();

            if (!NearbyService.matchesLocationHint(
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
            final profRes = await http.get(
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
                canonicalUrl = resolvedUri.startsWith('http') ? resolvedUri : profileUrl;
                final mpMatch = RegExp(r'"magicpayPercent":\s*(\d+)').firstMatch(pHtml) ??
                    RegExp(r'"magicpay_percentage":\s*(\d+)').firstMatch(pHtml);
                if (mpMatch != null) {
                  walkinPct = double.tryParse(mpMatch.group(1)!) ?? 0.0;
                }
                final bwMatch = RegExp(r'"bookingWidget":\s*\{.*?"value":\s*"Flat\s*(\d+)%\s*Off"').firstMatch(pHtml);
                if (bwMatch != null) {
                  bookingPct = double.tryParse(bwMatch.group(1)!);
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

  // ── Live Offer Fetching ───────────────────────────────────────────────────

  /// Fetch live offers for all saved platform links of a restaurant.
  Future<Map<Site, ({PageOffers? page, String? error})>> fetchOffers(
    String restaurantId, {
    bool forceRefresh = false,
  }) async {
    final links = await loadLinks(restaurantId);
    final results = <Site, ({PageOffers? page, String? error})>{};

    await Future.wait(links.map((link) async {
      try {
        final page = await _repo.load(link, force: forceRefresh);
        results[link.site] = (page: page, error: null);
      } on FetchError catch (e) {
        results[link.site] = (page: null, error: e.msg);
      } catch (e) {
        results[link.site] = (page: null, error: e.toString());
      }
    }));

    return results;
  }

  static PageOffers standardOffersForSite(
    Site site, {
    String name = 'Restaurant',
    double? customPercent,
    double? customWalkinPercent,
    double? customBookingPercent,
    String? customOfferTitle,
  }) {
    switch (site) {
      case Site.district:
        final walkinPct = customPercent ?? 0.0;
        final bookingPct = customPercent ?? 0.0;
        final hasDiscount = walkinPct > 0 || bookingPct > 0;
        return PageOffers(
          site: Site.district,
          name: name,
          offers: hasDiscount
              ? [
                  Offer(
                    site: Site.district,
                    mode: Mode.walkin,
                    title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF District Walk-in',
                    percent: walkinPct,
                    cap: walkinPct >= 25 ? 1000.0 : 500.0,
                    fee: 29.0,
                    note: '${walkinPct.toStringAsFixed(0)}% instant OFF + 10% Cashback as District Credits',
                  ),
                  Offer(
                    site: Site.district,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF District Pre-book',
                    percent: bookingPct,
                    cap: 1000.0,
                    fee: 29.0,
                    note: 'Up to ${bookingPct.toStringAsFixed(0)}% OFF on pre-booked table',
                  ),
                ]
              : [
                  Offer(
                    site: Site.district,
                    mode: Mode.walkin,
                    title: 'District Pay (No active discount)',
                    percent: 0.0,
                    cap: 0.0,
                    fee: 29.0,
                    note: 'Pay bill via District (₹29 fee + Bank discounts)',
                  ),
                ],
          bank: const [
            BankOffer(
              site: Site.district,
              title: 'HDFC Bank Cards 15% OFF',
              percent: 15.0,
              cap: 500.0,
              minBill: 2000.0,
              matchText: 'hdfc',
            ),
            BankOffer(
              site: Site.district,
              title: 'ICICI Bank Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'icici',
            ),
            BankOffer(
              site: Site.district,
              title: 'IndusInd Bank Cards 15% OFF',
              percent: 15.0,
              cap: 500.0,
              minBill: 2000.0,
              matchText: 'indusind',
            ),
            BankOffer(
              site: Site.district,
              title: 'Axis Bank Cards 15% OFF',
              percent: 15.0,
              cap: 400.0,
              minBill: 2000.0,
              matchText: 'axis',
            ),
            BankOffer(
              site: Site.district,
              title: 'Kotak Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'kotak',
            ),
            BankOffer(
              site: Site.district,
              title: 'SBI Credit Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'sbi',
            ),
            BankOffer(
              site: Site.district,
              title: 'UPI Payment 5% Cashback',
              percent: 5.0,
              cap: 100.0,
              minBill: 500.0,
              cashback: true,
              matchText: 'upi',
            ),
          ],
          earnPercent: 10.0,
        );
      case Site.swiggy:
        final walkinPct = customPercent ?? 0.0;
        final bookingPct = customPercent ?? 0.0;
        final hasDiscount = walkinPct > 0 || bookingPct > 0;
        return PageOffers(
          site: Site.swiggy,
          name: name,
          offers: hasDiscount
              ? [
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.walkin,
                    title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF Dineout Pay',
                    percent: walkinPct,
                    cap: 600.0,
                    fee: 25.0,
                    note: '${walkinPct.toStringAsFixed(0)}% instant OFF + 10% DineCash back',
                  ),
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Pre-booking',
                    percent: bookingPct,
                    cap: 800.0,
                    fee: 25.0,
                    note: '${bookingPct.toStringAsFixed(0)}% OFF on booking slots',
                  ),
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.booking,
                    title: '30% OFF with Swiggy One',
                    percent: 30.0,
                    cap: 1000.0,
                    fee: 25.0,
                    needsOne: true,
                    note: 'Exclusive 30% OFF for Swiggy One members',
                  ),
                ]
              : [
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.walkin,
                    title: 'Dineout Pay (No active discount)',
                    percent: 0.0,
                    cap: 0.0,
                    fee: 25.0,
                    note: 'Pay bill via Swiggy Dineout (₹25 fee + Bank discounts)',
                  ),
                ],
          bank: const [
            BankOffer(
              site: Site.swiggy,
              title: 'HDFC Swiggy Card 10% OFF',
              percent: 10.0,
              cap: 500.0,
              minBill: 1000.0,
              matchText: 'hdfc',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'ICICI Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'icici',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'IndusInd Bank Cards 15% OFF',
              percent: 15.0,
              cap: 400.0,
              minBill: 2000.0,
              matchText: 'indusind',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'Axis Bank 15% OFF',
              percent: 15.0,
              cap: 400.0,
              minBill: 2000.0,
              matchText: 'axis',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'Kotak Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'kotak',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'SBI Credit Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'sbi',
            ),
            BankOffer(
              site: Site.swiggy,
              title: 'UPI DineCash 5% Cashback',
              percent: 5.0,
              cap: 100.0,
              minBill: 500.0,
              cashback: true,
              matchText: 'upi',
            ),
          ],
          earnPercent: 10.0,
        );
      case Site.eazydiner:
        final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
        final bookingPct = customBookingPercent ?? (customPercent ?? 0.0);
        return PageOffers(
          site: Site.eazydiner,
          name: name,
          offers: [
            Offer(
              site: Site.eazydiner,
              mode: Mode.walkin,
              title: walkinPct > 0
                  ? (customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF PayEazy')
                  : 'PayEazy Walk-in',
              percent: walkinPct,
              cap: 1000.0,
              fee: 15.0,
              note: walkinPct > 0
                  ? 'Flat ${walkinPct.toStringAsFixed(0)}% OFF via PayEazy'
                  : 'Pay bill via EazyDiner (₹15 fee + Bank discounts)',
            ),
            Offer(
              site: Site.eazydiner,
              mode: Mode.booking,
              title: bookingPct > 0
                  ? (customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Prime Booking')
                  : 'EazyDiner Reservation',
              percent: bookingPct,
              cap: 1000.0,
              fee: 0.0,
              note: bookingPct > 0
                  ? 'Up to ${bookingPct.toStringAsFixed(0)}% OFF on table reservation'
                  : 'Table reservation via EazyDiner',
            ),
          ],
          bank: const [
            BankOffer(
              site: Site.eazydiner,
              title: 'IndusInd EazyDiner Card 25% OFF',
              percent: 25.0,
              cap: 1000.0,
              minBill: 2000.0,
              matchText: 'indusind',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'ICICI Bank 15% OFF',
              percent: 15.0,
              cap: 500.0,
              minBill: 2000.0,
              matchText: 'icici',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'Axis Bank Cards 15% OFF',
              percent: 15.0,
              cap: 400.0,
              minBill: 2000.0,
              matchText: 'axis',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'HDFC Bank Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'hdfc',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'Kotak Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'kotak',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'SBI Credit Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'sbi',
            ),
            BankOffer(
              site: Site.eazydiner,
              title: 'PayEazy UPI 5% Cashback',
              percent: 5.0,
              cap: 100.0,
              minBill: 500.0,
              cashback: true,
              matchText: 'upi',
            ),
          ],
          earnPercent: 0.0,
        );
      case Site.magicpin:
        final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
        final bookingPct = customBookingPercent ?? 0.0;
        final offers = <Offer>[];
        if (walkinPct > 0) {
          offers.add(Offer(
            site: Site.magicpin,
            mode: Mode.walkin,
            title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF Magicpay Dining',
            percent: walkinPct,
            cap: 500.0,
            fee: 5.0,
            note: 'Flat ${walkinPct.toStringAsFixed(0)}% instant OFF via Magicpay + 10% Magic Points',
          ));
        } else {
          offers.add(const Offer(
            site: Site.magicpin,
            mode: Mode.walkin,
            title: 'Magicpay (No active discount)',
            percent: 0.0,
            fee: 5.0,
            note: 'Pay bill via Magicpin (₹5 fee + Magic Points)',
          ));
        }
        if (bookingPct > 0) {
          offers.add(Offer(
            site: Site.magicpin,
            mode: Mode.booking,
            title: 'Flat ${bookingPct.toStringAsFixed(0)}% OFF Table Reservation',
            percent: bookingPct,
            cap: 10000.0,
            fee: 5.0,
            note: 'Book & Save on Magicpin (Table reservation discount)',
          ));
        }
        return PageOffers(
          site: Site.magicpin,
          name: name,
          offers: offers,
          bank: const [
            BankOffer(
              site: Site.magicpin,
              title: 'ICICI Bank 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1000.0,
              matchText: 'icici',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'HDFC Bank Cards 10% OFF',
              percent: 10.0,
              cap: 300.0,
              minBill: 1500.0,
              matchText: 'hdfc',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'IndusInd Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'indusind',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'Axis Bank Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'axis',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'Kotak Bank Cards 10% OFF',
              percent: 10.0,
              cap: 200.0,
              minBill: 1200.0,
              matchText: 'kotak',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'SBI Credit Cards 10% OFF',
              percent: 10.0,
              cap: 250.0,
              minBill: 1500.0,
              matchText: 'sbi',
            ),
            BankOffer(
              site: Site.magicpin,
              title: 'UPI Magicpay 5% Cashback',
              percent: 5.0,
              cap: 100.0,
              minBill: 500.0,
              cashback: true,
              matchText: 'upi',
            ),
          ],
          earnPercent: 10.0,
        );
    }
  }

  /// Get ranked quotes for a restaurant given a bill amount and mode.
  Future<List<QuoteResult>> getRankedQuotes({
    required String restaurantId,
    required double bill,
    required Mode mode,
    bool forceRefresh = false,
    String? restaurantName,
    double? lat,
    double? lng,
    String? locationHint,
    bool hasExactBranchCoords = false,
  }) async {
    final settings = await loadSettings();
    final wallet = await loadWallet();
    var links = await loadLinks(restaurantId);

    final target = restaurantName != null
        ? await _resolveDiscoveryTarget(
            restaurantName,
            lat: lat,
            lng: lng,
            locationHint: locationHint,
            maxDistKm: hasExactBranchCoords ? 3.5 : null,
          )
        : null;

    double? discoveryLat = target?.lat ?? lat;
    double? discoveryLng = target?.lng ?? lng;
    if (discoveryLat == null || discoveryLng == null) {
      try {
        final pos = await NearbyService.getCurrentPosition();
        if (pos != null) {
          discoveryLat = pos.latitude;
          discoveryLng = pos.longitude;
        }
      } catch (_) {}
    }

    DiscoveredOfferInfo? districtDiscovered;
    DiscoveredOfferInfo? swiggyDiscovered;
    DiscoveredOfferInfo? eazyDiscovered;
    DiscoveredOfferInfo? magicpinDiscovered;

    // Autonomous multi-platform discovery (race-free parallel map collection)
    if (restaurantName != null && discoveryLat != null && discoveryLng != null) {
      final discoveryName = target?.nameQuery ?? restaurantName;
      final discoveryHint = target?.hint ?? locationHint;
      final maxKm = target?.maxDistKm ?? (hasExactBranchCoords ? 3.5 : 15.0);
      final discoveryTasks = <Future<void>>[];
      final discoveredLinks = <Site, PlatformLink>{};

      // District auto-discovery
      if (!links.any((l) => l.site == Site.district)) {
        discoveryTasks.add(() async {
          final res = await autoDiscoverDistrict(
            discoveryName,
            lat: discoveryLat,
            lng: discoveryLng,
            locationHint: discoveryHint,
            maxDistKm: maxKm,
          );
          if (res != null) {
            districtDiscovered = res;
            discoveredLinks[Site.district] = res.link;
            final walkinPct = res.walkinPercent ?? (res.parsedPercent != null && res.parsedPercent! > 0 ? res.parsedPercent : null);
            await saveCustomPlatformOffers(
              restaurantId,
              Site.district,
              walkin: walkinPct,
              booking: res.bookingPercent,
            );
          }
        }());
      }

      // Swiggy auto-discovery
      final swLink = links.cast<PlatformLink?>().firstWhere((l) => l?.site == Site.swiggy, orElse: () => null);
      if (swLink == null || swLink.id == null) {
        discoveryTasks.add(() async {
          final res = await autoDiscoverSwiggy(
            discoveryName,
            lat: discoveryLat,
            lng: discoveryLng,
            locationHint: discoveryHint,
            maxDistKm: maxKm,
          );
          if (res != null) {
            swiggyDiscovered = res;
            discoveredLinks[Site.swiggy] = res.link;
            final walkinPct = res.walkinPercent ?? (res.parsedPercent != null && res.parsedPercent! > 0 ? res.parsedPercent : null);
            await saveCustomPlatformOffers(
              restaurantId,
              Site.swiggy,
              walkin: walkinPct,
              booking: res.bookingPercent,
            );
          }
        }());
      }

      // EazyDiner auto-discovery
      final ezLink = links.cast<PlatformLink?>().firstWhere((l) => l?.site == Site.eazydiner, orElse: () => null);
      if (ezLink == null || ezLink.id == null || !ezLink.url.contains('-')) {
        discoveryTasks.add(() async {
          final res = await autoDiscoverEazyDiner(
            discoveryName,
            lat: discoveryLat,
            lng: discoveryLng,
            locationHint: discoveryHint,
            maxDistKm: maxKm,
          );
          if (res != null) {
            eazyDiscovered = res;
            discoveredLinks[Site.eazydiner] = res.link;
            final walkinPct = res.walkinPercent ?? (res.parsedPercent != null && res.parsedPercent! > 0 ? res.parsedPercent : null);
            await saveCustomPlatformOffers(
              restaurantId,
              Site.eazydiner,
              walkin: walkinPct,
              booking: res.bookingPercent,
            );
          }
        }());
      }

      // Magicpin auto-discovery
      final mpLink = links.cast<PlatformLink?>().firstWhere((l) => l?.site == Site.magicpin, orElse: () => null);
      if (mpLink == null || mpLink.id == null) {
        discoveryTasks.add(() async {
          final res = await autoDiscoverMagicpin(
            discoveryName,
            lat: discoveryLat,
            lng: discoveryLng,
            locationHint: discoveryHint,
            maxDistKm: maxKm,
          );
          if (res != null) {
            magicpinDiscovered = res;
            discoveredLinks[Site.magicpin] = res.link;
            final walkinPct = res.walkinPercent ?? (res.parsedPercent != null && res.parsedPercent! > 0 ? res.parsedPercent : null);
            await saveCustomPlatformOffers(
              restaurantId,
              Site.magicpin,
              walkin: walkinPct,
              booking: res.bookingPercent,
            );
          }
        }());
      }

      if (discoveryTasks.isNotEmpty) {
        await Future.wait(discoveryTasks);
        if (discoveredLinks.isNotEmpty) {
          links = [
            ...links.where((l) => !discoveredLinks.containsKey(l.site)),
            ...discoveredLinks.values,
          ];
          await saveLinks(restaurantId, links);
        }
      }
    }

    final customDiscounts = await loadCustomDiscounts(restaurantId);
    final results = <QuoteResult>[];

    // Fetch live offers if links exist
    final offerMap = links.isNotEmpty
        ? await fetchOffers(restaurantId, forceRefresh: forceRefresh)
        : <Site, ({PageOffers? page, String? error})>{};

    bool linksPurged = false;

    for (final site in Site.values) {
      final fetched = offerMap[site];
      if (fetched != null && fetched.page != null) {
        results.add(quoteFor(
          page: fetched.page!,
          mode: mode,
          bill: bill,
          settings: settings,
          wallet: wallet,
          isEstimated: false,
        ));
      } else {
        // Detect dead/broken pages (e.g. Swiggy Food-Delivery ID returning errorCode 404 or HTTP 404)
        final err = (fetched?.error ?? '').toLowerCase();
        final isDeadLink = err.contains('404') ||
            err.contains('cards missing') ||
            err.contains('detail data missing') ||
            err.contains('unsupported non-http');

        if (isDeadLink && links.any((l) => l.site == site)) {
          links = links.where((l) => l.site != site).toList();
          linksPurged = true;
          results.add(QuoteResult(
            null,
            'Not listed on ${site.label}',
          ));
          continue;
        }

        final link = links.cast<PlatformLink?>().firstWhere((l) => l?.site == site, orElse: () => null);

        double? discoveredPercent = customDiscounts[site.name];
        String? discoveredTitle;
        if (site == Site.district && districtDiscovered != null) {
          discoveredPercent ??= districtDiscovered!.parsedPercent;
          discoveredTitle ??= districtDiscovered!.offerText;
        } else if (site == Site.swiggy && swiggyDiscovered != null) {
          discoveredPercent ??= swiggyDiscovered!.walkinPercent ?? swiggyDiscovered!.parsedPercent;
          discoveredTitle ??= swiggyDiscovered!.offerText;
        } else if (site == Site.eazydiner && eazyDiscovered != null) {
          discoveredPercent ??= eazyDiscovered!.walkinPercent ?? eazyDiscovered!.parsedPercent;
          discoveredTitle ??= eazyDiscovered!.offerText;
        } else if (site == Site.magicpin && magicpinDiscovered != null) {
          discoveredPercent ??= magicpinDiscovered!.walkinPercent ?? magicpinDiscovered!.parsedPercent;
          discoveredTitle ??= magicpinDiscovered!.offerText;
        }

        final customWalkin = customDiscounts['${site.name}_walkin'] ?? customDiscounts[site.name];
        final customBooking = customDiscounts['${site.name}_booking'] ??
            (site == Site.magicpin ? null : (mode == Mode.booking ? customDiscounts[site.name] : null));

        if (link != null || customDiscounts.containsKey(site.name) || customDiscounts.containsKey('${site.name}_walkin')) {
          final stdPage = standardOffersForSite(
            site,
            name: restaurantName ?? 'Restaurant',
            customPercent: discoveredPercent,
            customWalkinPercent: customWalkin ?? discoveredPercent,
            customBookingPercent: customBooking ?? (site == Site.magicpin ? null : discoveredPercent),
            customOfferTitle: discoveredTitle,
          );
          results.add(quoteFor(
            page: stdPage,
            mode: mode,
            bill: bill,
            settings: settings,
            wallet: wallet,
            isEstimated: discoveredPercent == null || discoveredPercent == 0.0,
          ));
        } else {
          results.add(QuoteResult(
            null,
            'Not listed on ${site.label}',
          ));
        }
      }
    }

    if (linksPurged) {
      await saveLinks(restaurantId, links);
    }

    // Sort: valid quotes (cheapest first)
    results.sort((a, b) {
      if (a.quote != null && b.quote != null) {
        return a.quote!.payNow.compareTo(b.quote!.payNow);
      }
      if (a.quote != null) return -1;
      if (b.quote != null) return 1;
      return 0;
    });

    return results;
  }
}
