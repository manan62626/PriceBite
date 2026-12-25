import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/fetcher.dart';
import '../core/linking.dart';
import '../core/logger.dart';
import '../core/models.dart';
import '../core/pricing.dart';
import '../core/state.dart';
import 'account_storage_service.dart';
import 'discovery/fallback_offers.dart';
import 'discovery/platform_discovery_service.dart';

export 'discovery/platform_discovery_service.dart' show DiscoveredOfferInfo;

/// Bridges the core parsing engine to the Flutter app.
/// Handles persisting platform links, settings, wallet, custom discounts, and ranking quotes.
class OfferService {
  static const _linksKey = 'platform_links_v4';
  static const _settingsKey = 'user_settings_v1';
  static const _walletKey = 'wallet_v1';
  static const _customOffersKey = 'custom_restaurant_offers_v2';
  static const _customOffersTsKey = 'custom_restaurant_offers_ts_v1';
  static const _cacheIndexKey = 'platform_cache_index_v1';
  static const int maxCachedRestaurants = 250;
  static const Duration maxCacheAge = Duration(days: 30);
  static const Duration customOfferTtl = Duration(hours: 12);
  static bool _prunedThisSession = false;

  static double haversineKm(double lat1, double lng1, double lat2, double lng2) =>
      PlatformDiscoveryService.haversineKm(lat1, lng1, lat2, lng2);

  static bool isStrongMatch(String target, String candidate) =>
      PlatformDiscoveryService.isStrongMatch(target, candidate);

  static Future<List<Map<String, dynamic>>> searchDistrictDining({
    required String keyword,
    required double lat,
    required double lng,
  }) =>
      PlatformDiscoveryService.searchDistrictDining(keyword: keyword, lat: lat, lng: lng);

  final OfferRepo _repo = OfferRepo();

  /// Returns the cached fetch timestamp for [link] if still fresh in memory.
  DateTime? lastCachedAt(PlatformLink link, {DateTime? now}) =>
      _repo.lastCachedAt(link, now: now);

  Future<Settings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final savedCards = await AccountStorageService.loadUserBankCards();
    final savedWallets = await AccountStorageService.loadUserWallets();
    final cardKeywords = savedCards.map((c) => c.toLowerCase()).toList();
    final walletKeywords = savedWallets.map((w) => w.toLowerCase()).toList();
    final defaultMode = cardKeywords.isNotEmpty
        ? PaymentMethodMode.cards
        : PaymentMethodMode.upi;

    final raw = prefs.getString(_settingsKey);
    if (raw != null) {
      try {
        final s = Settings.fromJson(jsonDecode(raw) as Map);
        s.cards = cardKeywords;
        s.wallets = walletKeywords;
        if (s.paymentMode == PaymentMethodMode.cards && s.cards.isEmpty) {
          s.paymentMode = PaymentMethodMode.upi;
        }
        return s;
      } catch (_) {}
    }
    return Settings(
      cards: cardKeywords,
      wallets: walletKeywords,
      paymentMode: defaultMode,
    );
  }

  Future<void> saveSettings(Settings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_settingsKey, jsonEncode(s.toJson()));
  }

  static const Map<String, Site> _walletSiteMap = {
    'swiggy': Site.swiggy,
    'eazydiner': Site.eazydiner,
    'district': Site.district,
    'magicpin': Site.magicpin,
  };

  Future<Wallet> loadWallet() async {
    final prefs = await SharedPreferences.getInstance();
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

  Future<Map<String, int>> _loadCustomOfferTimestamps(
    SharedPreferences prefs,
    String restaurantId,
  ) async {
    final raw = prefs.getString('${_customOffersTsKey}_$restaurantId');
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final e in decoded.entries)
          if (e.value is num) e.key: (e.value as num).toInt(),
      };
    } catch (_) {
      return {};
    }
  }

  Future<Map<String, double>> loadCustomDiscounts(
    String restaurantId, {
    Duration maxAge = customOfferTtl,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('${_customOffersKey}_$restaurantId');
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final timestamps = await _loadCustomOfferTimestamps(prefs, restaurantId);
      final cutoffMs = (now ?? DateTime.now()).millisecondsSinceEpoch - maxAge.inMilliseconds;
      final out = <String, double>{};
      var pruned = false;
      for (final e in map.entries) {
        final ts = timestamps[e.key];
        if (ts == null || ts < cutoffMs) {
          pruned = true;
          continue;
        }
        final val = (e.value as num).toDouble();
        if (val > 0) {
          out[e.key] = val;
        } else {
          pruned = true;
        }
      }
      if (pruned) {
        if (out.isEmpty) {
          await prefs.remove('${_customOffersKey}_$restaurantId');
          await prefs.remove('${_customOffersTsKey}_$restaurantId');
        } else {
          await prefs.setString('${_customOffersKey}_$restaurantId', jsonEncode(out));
          final keptTs = {
            for (final k in out.keys)
              if (timestamps.containsKey(k)) k: timestamps[k]!,
          };
          await prefs.setString('${_customOffersTsKey}_$restaurantId', jsonEncode(keptTs));
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _touchCacheIndex(SharedPreferences prefs, String restaurantId) async {
    try {
      final raw = prefs.getString(_cacheIndexKey);
      final Map<String, int> idx = {};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        decoded.forEach((k, v) {
          if (v is num) idx[k] = v.toInt();
        });
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      idx[restaurantId] = nowMs;
      if (!_prunedThisSession || idx.length > maxCachedRestaurants + 25) {
        _prunedThisSession = true;
        final cutoffMs = nowMs - maxCacheAge.inMilliseconds;
        final toRemove = <String>{
          for (final e in idx.entries)
            if (e.value < cutoffMs) e.key,
        };
        if (idx.length - toRemove.length > maxCachedRestaurants) {
          final sorted = idx.entries
              .where((e) => !toRemove.contains(e.key))
              .toList()
            ..sort((a, b) => a.value.compareTo(b.value));
          final excess = sorted.length - maxCachedRestaurants;
          for (final old in sorted.take(excess)) {
            toRemove.add(old.key);
          }
        }
        for (final id in toRemove) {
          idx.remove(id);
          await prefs.remove('${_linksKey}_$id');
          await prefs.remove('${_customOffersKey}_$id');
          await prefs.remove('${_customOffersTsKey}_$id');
        }
      }
      await prefs.setString(_cacheIndexKey, jsonEncode(idx));
    } catch (e) {
      appLog('OfferService', 'Cache index prune failed', e);
    }
  }

  /// Explicitly prunes cached per-restaurant link/offer prefs beyond [maxEntries] or [maxAge].
  static Future<int> pruneStalePlatformEntries({
    int maxEntries = maxCachedRestaurants,
    Duration maxAge = maxCacheAge,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_cacheIndexKey);
    if (raw == null || raw.isEmpty) return 0;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final idx = <String, int>{};
    decoded.forEach((k, v) {
      if (v is num) idx[k] = v.toInt();
    });
    final cutoffMs = (now ?? DateTime.now()).millisecondsSinceEpoch - maxAge.inMilliseconds;
    final toRemove = <String>{
      for (final e in idx.entries)
        if (e.value < cutoffMs) e.key,
    };
    if (idx.length - toRemove.length > maxEntries) {
      final sorted = idx.entries
          .where((e) => !toRemove.contains(e.key))
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final old in sorted.take(sorted.length - maxEntries)) {
        toRemove.add(old.key);
      }
    }
    for (final id in toRemove) {
      idx.remove(id);
      await prefs.remove('${_linksKey}_$id');
      await prefs.remove('${_customOffersKey}_$id');
      await prefs.remove('${_customOffersTsKey}_$id');
    }
    await prefs.setString(_cacheIndexKey, jsonEncode(idx));
    return toRemove.length;
  }

  Future<void> saveCustomDiscount(String restaurantId, Site site, double percent, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadCustomDiscounts(restaurantId, now: now);
    final timestamps = await _loadCustomOfferTimestamps(prefs, restaurantId);
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (percent <= 0) {
      final hadKey = current.remove(site.name) != null;
      timestamps.remove(site.name);
      if (!hadKey) return;
    } else {
      current[site.name] = percent;
      timestamps[site.name] = nowMs;
    }
    if (current.isEmpty) {
      await prefs.remove('${_customOffersKey}_$restaurantId');
      await prefs.remove('${_customOffersTsKey}_$restaurantId');
    } else {
      await prefs.setString('${_customOffersKey}_$restaurantId', jsonEncode(current));
      await prefs.setString('${_customOffersTsKey}_$restaurantId', jsonEncode(timestamps));
    }
    await _touchCacheIndex(prefs, restaurantId);
  }

  Future<void> saveCustomPlatformOffers(
    String restaurantId,
    Site site, {
    double? walkin,
    double? booking,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadCustomDiscounts(restaurantId, now: now);
    final timestamps = await _loadCustomOfferTimestamps(prefs, restaurantId);
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var changed = false;
    final walkinKey = '${site.name}_walkin';
    final bookingKey = '${site.name}_booking';

    if (walkin != null) {
      if (walkin <= 0) {
        if (current.remove(walkinKey) != null) changed = true;
        if (current.remove(site.name) != null) changed = true;
        timestamps.remove(walkinKey);
        timestamps.remove(site.name);
      } else {
        if (current[walkinKey] != walkin || current[site.name] != walkin) {
          changed = true;
        }
        current[walkinKey] = walkin;
        current[site.name] = walkin;
        timestamps[walkinKey] = nowMs;
        timestamps[site.name] = nowMs;
      }
    }
    if (booking != null) {
      if (booking <= 0) {
        if (current.remove(bookingKey) != null) changed = true;
        timestamps.remove(bookingKey);
      } else {
        if (current[bookingKey] != booking) changed = true;
        current[bookingKey] = booking;
        timestamps[bookingKey] = nowMs;
      }
    }
    if (!changed) return;
    if (current.isEmpty) {
      await prefs.remove('${_customOffersKey}_$restaurantId');
      await prefs.remove('${_customOffersTsKey}_$restaurantId');
    } else {
      await prefs.setString('${_customOffersKey}_$restaurantId', jsonEncode(current));
      await prefs.setString('${_customOffersTsKey}_$restaurantId', jsonEncode(timestamps));
    }
    await _touchCacheIndex(prefs, restaurantId);
  }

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
    final encoded = jsonEncode(links.map((l) => l.toJson()).toList());
    final key = '${_linksKey}_$restaurantId';
    if (prefs.getString(key) == encoded) return;
    await prefs.setString(key, encoded);
    await _touchCacheIndex(prefs, restaurantId);
  }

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

  Future<DiscoveredOfferInfo?> autoDiscoverDistrict(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) =>
      PlatformDiscoveryService.autoDiscoverDistrict(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );

  Future<PlatformLink?> verifySwiggyLink(PlatformLink link) =>
      PlatformDiscoveryService.verifySwiggyLink(link);

  Future<DiscoveredOfferInfo?> autoDiscoverSwiggy(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) =>
      PlatformDiscoveryService.autoDiscoverSwiggy(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );

  Future<PlatformLink?> autoDiscoverSwiggyLink(
    String restaurantName, {
    double? lat,
    double? lng,
  }) async {
    final info = await autoDiscoverSwiggy(restaurantName, lat: lat, lng: lng);
    return info?.link;
  }

  Future<DiscoveredOfferInfo?> autoDiscoverEazyDiner(
    String restaurantName, {
    String? location,
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) =>
      PlatformDiscoveryService.autoDiscoverEazyDiner(
        restaurantName,
        location: location,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );

  Future<PlatformLink?> autoDiscoverEazyDinerLink(
    String restaurantName, {
    String? location,
    double? lat,
    double? lng,
  }) async {
    final info = await autoDiscoverEazyDiner(
      restaurantName,
      location: location,
      lat: lat,
      lng: lng,
    );
    return info?.link;
  }

  Future<DiscoveredOfferInfo?> autoDiscoverMagicpin(
    String restaurantName, {
    double? lat,
    double? lng,
    String? locationHint,
    double? maxDistKm,
  }) =>
      PlatformDiscoveryService.autoDiscoverMagicpin(
        restaurantName,
        lat: lat,
        lng: lng,
        locationHint: locationHint,
        maxDistKm: maxDistKm,
      );

  Future<Map<Site, ({PageOffers? page, String? error, DateTime? fetchedAt, bool fromCache})>>
      fetchOffersWithMeta(
    String restaurantId, {
    bool forceRefresh = false,
    DateTime? targetDate,
  }) async {
    final links = await loadLinks(restaurantId);
    final results =
        <Site, ({PageOffers? page, String? error, DateTime? fetchedAt, bool fromCache})>{};

    await Future.wait(links.map((link) async {
      try {
        final meta = await _repo.loadWithMeta(link, force: forceRefresh, now: targetDate);
        results[link.site] = (
          page: meta.page,
          error: null,
          fetchedAt: meta.fetchedAt,
          fromCache: meta.fromCache,
        );
      } on FetchError catch (e) {
        results[link.site] = (page: null, error: e.msg, fetchedAt: null, fromCache: false);
      } catch (e) {
        results[link.site] = (page: null, error: e.toString(), fetchedAt: null, fromCache: false);
      }
    }));

    return results;
  }

  Future<Map<Site, ({PageOffers? page, String? error})>> fetchOffers(
    String restaurantId, {
    bool forceRefresh = false,
    DateTime? targetDate,
  }) async {
    final meta = await fetchOffersWithMeta(
      restaurantId,
      forceRefresh: forceRefresh,
      targetDate: targetDate,
    );
    return meta.map((site, entry) => MapEntry(site, (page: entry.page, error: entry.error)));
  }

  static PageOffers standardOffersForSite(
    Site site, {
    String name = 'Restaurant',
    double? customPercent,
    double? customWalkinPercent,
    double? customBookingPercent,
    String? customOfferTitle,
  }) =>
      buildFallbackOffersForSite(
        site,
        name: name,
        customPercent: customPercent,
        customWalkinPercent: customWalkinPercent,
        customBookingPercent: customBookingPercent,
        customOfferTitle: customOfferTitle,
      );

  /// Returns ranked quotes together with the already-loaded settings, wallet, links,
  /// custom discounts, and cache freshness metadata so callers avoid redundant reads.
  Future<({
    List<QuoteResult> quotes,
    Settings settings,
    Wallet wallet,
    List<PlatformLink> links,
    Map<String, double> customDiscounts,
    Set<Site> cachedSites,
    Map<Site, DateTime> fetchedAtBySite,
  })> getRankedQuotesBundle({
    required String restaurantId,
    required double bill,
    double notEligible = 0.0,
    int splitCount = 1,
    int guests = 1,
    required Mode mode,
    bool forceRefresh = false,
    String? restaurantName,
    double? lat,
    double? lng,
    String? locationHint,
    bool hasExactBranchCoords = false,
    List<String>? overrideCards,
    PaymentMethodMode? paymentMode,
    BookingSlot bookingSlot = BookingSlot.all,
    DateTime? targetDate,
  }) async {
    final effectiveDate = targetDate ?? DateTime.now();
    final baseSettings = await loadSettings();
    final resolvedMode = paymentMode ?? baseSettings.paymentMode;
    final settings = (overrideCards != null || paymentMode != null)
        ? Settings(
            hasSwiggyOne: baseSettings.hasSwiggyOne,
            hasEazyDinerPrime: baseSettings.hasEazyDinerPrime,
            hasMagicPro: baseSettings.hasMagicPro,
            cards: overrideCards ?? baseSettings.cards,
            wallets: baseSettings.wallets,
            paymentMode: resolvedMode,
            redeemPct: baseSettings.redeemPct,
            customFees: baseSettings.customFees,
          )
        : baseSettings;
    final accounts = await AccountStorageService.loadAccounts();
    final isMagicpinConnected = accounts['magicpin']?.isLoggedIn ?? false;
    final wallet = await loadWallet();
    var links = await loadLinks(restaurantId);

    final target = restaurantName != null
        ? await PlatformDiscoveryService.resolveDiscoveryTarget(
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
        final pos = await PlatformDiscoveryService.resolveDiscoveryTarget(
          restaurantName ?? 'dining',
          lat: lat,
          lng: lng,
        );
        discoveryLat ??= pos?.lat;
        discoveryLng ??= pos?.lng;
      } catch (_) {}
    }

    DiscoveredOfferInfo? districtDiscovered;
    DiscoveredOfferInfo? swiggyDiscovered;
    DiscoveredOfferInfo? eazyDiscovered;
    DiscoveredOfferInfo? magicpinDiscovered;

    if (restaurantName != null && discoveryLat != null && discoveryLng != null) {
      final discoveryName = target?.nameQuery ?? restaurantName;
      final discoveryHint = target?.hint ?? locationHint;
      final maxKm = target?.maxDistKm ?? (hasExactBranchCoords ? 3.5 : 15.0);
      final discoveryTasks = <Future<void>>[];
      final discoveredLinks = <Site, PlatformLink>{};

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
            await saveCustomPlatformOffers(
              restaurantId,
              Site.district,
              walkin: res.walkinPercent,
              booking: res.bookingPercent,
            );
          }
        }());
      }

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
            await saveCustomPlatformOffers(
              restaurantId,
              Site.swiggy,
              walkin: res.walkinPercent,
              booking: res.bookingPercent,
            );
          }
        }());
      }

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
            await saveCustomPlatformOffers(
              restaurantId,
              Site.eazydiner,
              walkin: res.walkinPercent,
              booking: res.bookingPercent,
            );
          }
        }());
      }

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
            await saveCustomPlatformOffers(
              restaurantId,
              Site.magicpin,
              walkin: res.walkinPercent,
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

    final offerMap = links.isNotEmpty
        ? await fetchOffersWithMeta(
            restaurantId,
            forceRefresh: forceRefresh,
            targetDate: effectiveDate,
          )
        : <Site, ({PageOffers? page, String? error, DateTime? fetchedAt, bool fromCache})>{};

    final cachedSites = <Site>{};
    final fetchedAtBySite = <Site, DateTime>{};
    bool linksPurged = false;

    for (final site in Site.values) {
      final fetched = offerMap[site];
      if (fetched != null && fetched.page != null) {
        if (fetched.fromCache) cachedSites.add(site);
        if (fetched.fetchedAt != null) fetchedAtBySite[site] = fetched.fetchedAt!;
        final qr = quoteFor(
          page: fetched.page!,
          mode: mode,
          bill: bill,
          notEligible: notEligible,
          splitCount: splitCount,
          guests: guests,
          settings: settings,
          wallet: wallet,
          now: effectiveDate,
          bookingSlot: bookingSlot,
          isEstimated: false,
          capMagicPayByBalance: isMagicpinConnected,
        );
        if (qr.quote == null && !qr.why.toLowerCase().contains(site.label.toLowerCase())) {
          results.add(QuoteResult(null, '${site.label}: ${qr.why}'));
        } else {
          results.add(qr);
        }
      } else {
        final err = (fetched?.error ?? '').toLowerCase();
        final isDeadLink = err.contains('404') ||
            err.contains('cards missing') ||
            err.contains('detail data missing') ||
            err.contains('unsupported non-http');

        if (isDeadLink && links.any((l) => l.site == site)) {
          links = links.where((l) => l.site != site).toList();
          linksPurged = true;
          results.add(QuoteResult(null, 'Not listed on ${site.label}'));
          continue;
        }

        final link = links.cast<PlatformLink?>().firstWhere((l) => l?.site == site, orElse: () => null);
        double? discoveredWalkin;
        double? discoveredBooking;
        String? discoveredTitle;
        if (site == Site.district && districtDiscovered != null) {
          discoveredWalkin = districtDiscovered!.walkinPercent;
          discoveredBooking = districtDiscovered!.bookingPercent;
          discoveredTitle ??= districtDiscovered!.offerText;
        } else if (site == Site.swiggy && swiggyDiscovered != null) {
          discoveredWalkin = swiggyDiscovered!.walkinPercent;
          discoveredBooking = swiggyDiscovered!.bookingPercent;
          discoveredTitle ??= swiggyDiscovered!.offerText;
        } else if (site == Site.eazydiner && eazyDiscovered != null) {
          discoveredWalkin = eazyDiscovered!.walkinPercent;
          discoveredBooking = eazyDiscovered!.bookingPercent;
          discoveredTitle ??= eazyDiscovered!.offerText;
        } else if (site == Site.magicpin && magicpinDiscovered != null) {
          discoveredWalkin = magicpinDiscovered!.walkinPercent;
          discoveredBooking = magicpinDiscovered!.bookingPercent;
          discoveredTitle ??= magicpinDiscovered!.offerText;
        }

        final hasExplicitWalkin = customDiscounts.containsKey('${site.name}_walkin');
        final hasExplicitBooking = customDiscounts.containsKey('${site.name}_booking');
        final customWalkin = hasExplicitWalkin
            ? customDiscounts['${site.name}_walkin']
            : (discoveredWalkin ?? customDiscounts[site.name]);
        final customBooking = hasExplicitBooking
            ? customDiscounts['${site.name}_booking']
            : discoveredBooking;

        if (link != null ||
            hasExplicitWalkin ||
            hasExplicitBooking ||
            customDiscounts.containsKey(site.name)) {
          final stdPage = standardOffersForSite(
            site,
            name: restaurantName ?? 'Restaurant',
            customPercent: null,
            customWalkinPercent: customWalkin,
            customBookingPercent: customBooking,
            customOfferTitle: discoveredTitle,
          );
          results.add(quoteFor(
            page: stdPage,
            mode: mode,
            bill: bill,
            notEligible: notEligible,
            splitCount: splitCount,
            guests: guests,
            settings: settings,
            wallet: wallet,
            now: effectiveDate,
            bookingSlot: bookingSlot,
            // Fallback templates (static rules only; never fake bank/cashback) are marked Estimated
            isEstimated: true,
            capMagicPayByBalance: isMagicpinConnected,
          ));
        } else {
          results.add(QuoteResult(null, 'Not listed on ${site.label}'));
        }
      }
    }

    if (linksPurged) {
      await saveLinks(restaurantId, links);
    }

    results.sort((a, b) {
      if (a.quote != null && b.quote != null) {
        return a.quote!.payNow.compareTo(b.quote!.payNow);
      }
      if (a.quote != null) return -1;
      if (b.quote != null) return 1;
      return 0;
    });

    return (
      quotes: results,
      settings: settings,
      wallet: wallet,
      links: links,
      customDiscounts: customDiscounts,
      cachedSites: cachedSites,
      fetchedAtBySite: fetchedAtBySite,
    );
  }

  /// Get ranked quotes for a restaurant given a bill amount, optional excluded amount,
  /// split count, and optional session-only card override (without mutating persisted settings).
  Future<List<QuoteResult>> getRankedQuotes({
    required String restaurantId,
    required double bill,
    double notEligible = 0.0,
    int splitCount = 1,
    int guests = 1,
    required Mode mode,
    bool forceRefresh = false,
    String? restaurantName,
    double? lat,
    double? lng,
    String? locationHint,
    bool hasExactBranchCoords = false,
    List<String>? overrideCards,
    PaymentMethodMode? paymentMode,
    BookingSlot bookingSlot = BookingSlot.all,
    DateTime? targetDate,
  }) async {
    final bundle = await getRankedQuotesBundle(
      restaurantId: restaurantId,
      bill: bill,
      notEligible: notEligible,
      splitCount: splitCount,
      guests: guests,
      mode: mode,
      forceRefresh: forceRefresh,
      restaurantName: restaurantName,
      lat: lat,
      lng: lng,
      locationHint: locationHint,
      hasExactBranchCoords: hasExactBranchCoords,
      overrideCards: overrideCards,
      paymentMode: paymentMode,
      bookingSlot: bookingSlot,
      targetDate: targetDate,
    );
    return bundle.quotes;
  }
}
