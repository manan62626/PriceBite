import 'package:geolocator/geolocator.dart';
import '../../core/linking.dart';
import '../../core/models.dart';
import '../../models/restaurant_deal.dart';
import '../google_maps_service.dart';
import '../offer_service.dart';
import '../restaurant_media_service.dart';

/// Deduplicates and merges duplicate restaurant listings across platforms and
/// map targets (same Google Maps place/CID, matching phone, tight GPS coordinates,
/// or punctuation/pluralization name variants like Burger Buzz vs Burger Point).
class RestaurantMerger {
  static const Map<String, int> _authorityRank = {
    'district': 4,
    'eazydiner': 3,
    'swiggy': 2,
    'magicpin': 1,
  };

  static const Set<String> _genericTypeWords = {
    'the', 'a', 'an', 'and', 'restaurant', 'restro', 'cafe', 'kitchen',
    'dining', 'dine', 'hotel', 'hotels', 'lounge', 'bar', 'bistro',
  };

  /// Normalizes display text for punctuation-insensitive search matching.
  static String normalizeSearchText(String raw) {
    return raw
        .toLowerCase()
        .replaceAll('&', ' and ')
        .replaceAll(RegExp(r"\bbbq\b"), 'barbeque')
        .replaceAll(RegExp(r"['’`´]"), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Extracts clean stemmed brand/name tokens for comparison & fuzzy matching.
  static List<String> canonicalTokens(String raw) {
    final norm = normalizeSearchText(raw);
    if (norm.isEmpty) return const [];
    final tokens = <String>[];
    for (var tok in norm.split(' ')) {
      if (tok.isEmpty || _genericTypeWords.contains(tok)) continue;
      if (tok == 'chillies') {
        tok = 'chilli';
      } else if (tok.length > 4 && tok.endsWith('ies')) {
        tok = '${tok.substring(0, tok.length - 3)}y';
      } else if (tok.length > 4 && tok.endsWith('s') && !tok.endsWith('ss')) {
        tok = tok.substring(0, tok.length - 1);
      }
      tokens.add(tok);
    }
    return tokens;
  }

  /// Compact key ignoring punctuation, spacing, generic venue suffixes, and plural `'s'`.
  static String canonicalBaseKey(String name) {
    final toks = canonicalTokens(name);
    if (toks.isNotEmpty) return toks.join('');
    return normalizeSearchText(name).replaceAll(' ', '');
  }

  /// Extracts trailing 10-digit Indian phone identifiers for matching across listings.
  static Set<String> normalizedPhoneDigits(String? phone) {
    if (phone == null || phone.trim().isEmpty) return const {};
    final out = <String>{};
    for (final part in phone.split(RegExp(r'[,;/|]'))) {
      final digits = part.replaceAll(RegExp(r'\D'), '');
      if (digits.length >= 10) {
        out.add(digits.substring(digits.length - 10));
      }
    }
    return out;
  }

  /// Extracts canonical Google Maps destination identity (`cid`, `place_id`, or coords).
  static String? canonicalMapKey(String? url) {
    if (url == null || url.trim().isEmpty) return null;
    final clean = url.trim();
    final cidMatch = RegExp(r'[?&]cid=(\d+)').firstMatch(clean);
    if (cidMatch != null) return 'cid:${cidMatch.group(1)}';
    final pidMatch = RegExp(r'(?:destination_place_id|place_id:|query_place_id=)([A-Za-z0-9_\-]+)')
        .firstMatch(clean);
    if (pidMatch != null) return 'pid:${pidMatch.group(1)}';
    final coordMatch = RegExp(r'@(-?\d+\.\d{3,}),(-?\d+\.\d{3,})').firstMatch(clean);
    if (coordMatch != null) {
      final lat = double.tryParse(coordMatch.group(1)!);
      final lng = double.tryParse(coordMatch.group(2)!);
      if (lat != null && lng != null) {
        return 'geo:${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}';
      }
    }
    return null;
  }

  static bool _isSameSectorIfNoCoords(Restaurant a, Restaurant b) {
    final secA = RegExp(r'sector[\s-]*(\d+[a-z]?)', caseSensitive: false)
        .firstMatch(a.area)
        ?.group(1)
        ?.toLowerCase();
    final secB = RegExp(r'sector[\s-]*(\d+[a-z]?)', caseSensitive: false)
        .firstMatch(b.area)
        ?.group(1)
        ?.toLowerCase();
    if (secA != null && secB != null && secA != secB) return false;
    return true;
  }

  static double? distanceMetersBetween(Restaurant a, Restaurant b) {
    if (a.lat != null && a.lng != null && b.lat != null && b.lng != null) {
      return Geolocator.distanceBetween(a.lat!, a.lng!, b.lat!, b.lng!);
    }
    return null;
  }

  /// Determines whether two restaurant entries refer to the same physical outlet.
  static bool areSamePhysicalVenue(Restaurant a, Restaurant b) {
    final distM = distanceMetersBetween(a, b);
    if (distM != null && distM > 1200.0) {
      return false;
    }

    // 1. Exact Google Maps Place ID or Google Maps link CID/destination match
    final pidA = a.googlePlaceId?.trim();
    final pidB = b.googlePlaceId?.trim();
    if (pidA != null && pidA.isNotEmpty && pidB != null && pidB.isNotEmpty) {
      if (pidA == pidB) return true;
      // Distinct verified Google Place IDs farther than 25m are separate venues
      if (distM == null || distM > 25.0) return false;
    }

    final mapKeyA = canonicalMapKey(a.googleMapsUri);
    final mapKeyB = canonicalMapKey(b.googleMapsUri);
    if (mapKeyA != null && mapKeyB != null && mapKeyA == mapKeyB) {
      return true;
    }

    // 2. Shared phone number (within 500m or missing coords)
    final phonesA = normalizedPhoneDigits(a.phone);
    final phonesB = normalizedPhoneDigits(b.phone);
    if (phonesA.isNotEmpty && phonesA.intersection(phonesB).isNotEmpty) {
      if (distM == null || distM <= 500.0) return true;
    }

    // 3. Exact or near-exact canonical name match (punctuation/plural/suffix agnostic)
    final keyA = canonicalBaseKey(a.name);
    final keyB = canonicalBaseKey(b.name);
    if (keyA.isNotEmpty && keyA == keyB) {
      if (distM != null) return distM <= 1200.0;
      return _isSameSectorIfNoCoords(a, b);
    }

    // 4. Tight GPS coordinate match (e.g. same storefront pin under an alias name)
    if (distM != null && distM <= 35.0) {
      // Exact overlapping GPS coordinates (<15m) with shared food/area token,
      // or <=35m with at least one shared significant token
      final toksA = canonicalTokens(a.name).toSet();
      final toksB = canonicalTokens(b.name).toSet();
      final sharedBrandTok = toksA.intersection(toksB).isNotEmpty;
      if (sharedBrandTok) return true;
      if (distM <= 15.0 && _compatibleCategory(a.cuisine, b.cuisine)) {
        return true;
      }
    }

    // 5. Alias cross-check
    final allNamesA = {canonicalBaseKey(a.name), ...a.aliases.map(canonicalBaseKey)}
      ..removeWhere((e) => e.isEmpty);
    final allNamesB = {canonicalBaseKey(b.name), ...b.aliases.map(canonicalBaseKey)}
      ..removeWhere((e) => e.isEmpty);
    if (allNamesA.intersection(allNamesB).isNotEmpty) {
      if (distM != null) return distM <= 1200.0;
      return _isSameSectorIfNoCoords(a, b);
    }

    return false;
  }

  static bool _compatibleCategory(String c1, String c2) {
    final l1 = c1.toLowerCase();
    final l2 = c2.toLowerCase();
    if (l1.contains('multi-cuisine') || l2.contains('multi-cuisine')) return true;
    final words1 = l1.split(RegExp(r'[^a-z]+')).where((w) => w.length > 3).toSet();
    final words2 = l2.split(RegExp(r'[^a-z]+')).where((w) => w.length > 3).toSet();
    return words1.intersection(words2).isNotEmpty;
  }

  static double _maxOfferPct(PlatformDiningOffer offer) {
    final w = offer.walkIn.percentage;
    final b = offer.preBook.percentage;
    return w > b ? w : b;
  }

  /// Selects the winning display name for a merged cluster:
  /// 1. Cheapest platform (highest live discount percentage) when one platform leads.
  /// 2. When tied, verified Google Maps storefront name (if present), else
  ///    most authoritative dining platform (`District` > `EazyDiner` > `Swiggy` > `Magicpin`).
  static String pickCanonicalName({
    required List<({String name, String platformKey, double discountPct})> candidates,
    String? googleMapsName,
  }) {
    if (candidates.isEmpty) return googleMapsName ?? 'Restaurant';

    candidates.sort((a, b) {
      final discCmp = b.discountPct.compareTo(a.discountPct);
      if (discCmp != 0) return discCmp;
      final authA = _authorityRank[a.platformKey] ?? 0;
      final authB = _authorityRank[b.platformKey] ?? 0;
      return authB.compareTo(authA);
    });

    final topDiscount = candidates.first.discountPct;
    final tiedAtTop = candidates.where((c) => c.discountPct == topDiscount).toList();
    if (tiedAtTop.length == 1 && topDiscount > 0) {
      return tiedAtTop.first.name;
    }

    if (googleMapsName != null && googleMapsName.trim().isNotEmpty) {
      return _formatDisplayName(googleMapsName.trim());
    }
    return candidates.first.name;
  }

  static String _formatDisplayName(String raw) {
    if (raw == raw.toLowerCase()) {
      return raw
          .split(RegExp(r'\s+'))
          .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
          .join(' ');
    }
    return raw;
  }

  /// Combines two matching [Restaurant] records cleanly, keeping the canonical
  /// name (cheapest platform -> Maps -> District), merged offers, gallery, tags, & aliases.
  static Restaurant combineRecords(
    Restaurant existing,
    Restaurant incoming, {
    String? existingPlatformHint,
    String? incomingPlatformHint,
    String? googleMapsName,
  }) {
    final mergedOffers = Map<String, PlatformDiningOffer>.from(existing.platformOffers);
    for (final e in incoming.platformOffers.entries) {
      final cur = mergedOffers[e.key];
      if (cur == null || _maxOfferPct(e.value) >= _maxOfferPct(cur)) {
        mergedOffers[e.key] = e.value;
      }
    }

    double bestDiscountFor(Restaurant r, String? hint) {
      if (hint != null && r.platformOffers[hint] != null) {
        return _maxOfferPct(r.platformOffers[hint]!);
      }
      return r.maxDiscountPercentage;
    }

    String platformFor(Restaurant r, String? hint) {
      if (hint != null && hint.isNotEmpty) return hint;
      if (r.id.contains('_')) return r.id.split('_').first;
      return r.platformOffers.keys.isNotEmpty ? r.platformOffers.keys.first : 'district';
    }

    final resolvedName = pickCanonicalName(
      candidates: [
        (
          name: existing.name,
          platformKey: platformFor(existing, existingPlatformHint),
          discountPct: bestDiscountFor(existing, existingPlatformHint),
        ),
        (
          name: incoming.name,
          platformKey: platformFor(incoming, incomingPlatformHint),
          discountPct: bestDiscountFor(incoming, incomingPlatformHint),
        ),
      ],
      googleMapsName: googleMapsName,
    );

    final aliasSet = <String>{
      ...existing.aliases,
      ...incoming.aliases,
      if (canonicalBaseKey(existing.name) != canonicalBaseKey(resolvedName)) existing.name,
      if (canonicalBaseKey(incoming.name) != canonicalBaseKey(resolvedName)) incoming.name,
    }..removeWhere((a) => a.trim().isEmpty || canonicalBaseKey(a) == canonicalBaseKey(resolvedName));

    double resolvedDist = existing.distanceKm;
    double? resolvedLat = existing.lat;
    double? resolvedLng = existing.lng;
    bool resolvedVerified = existing.hasVerifiedCoords;

    if (!existing.hasVerifiedCoords && incoming.hasVerifiedCoords) {
      resolvedDist = incoming.distanceKm;
      resolvedLat = incoming.lat;
      resolvedLng = incoming.lng;
      resolvedVerified = true;
    } else if (existing.hasVerifiedCoords && incoming.hasVerifiedCoords) {
      if (incoming.distanceKm > 0 && (resolvedDist <= 0 || incoming.distanceKm < resolvedDist)) {
        resolvedDist = incoming.distanceKm;
      }
    } else if (!existing.hasVerifiedCoords && !incoming.hasVerifiedCoords) {
      if (resolvedDist <= 0 && incoming.distanceKm > 0) {
        resolvedDist = incoming.distanceKm;
      }
    }

    final resolvedArea = (existing.area == 'Nearby' || existing.area.isEmpty) && incoming.area.isNotEmpty
        ? incoming.area
        : existing.area;
    final resolvedCity = existing.city.isEmpty && incoming.city.isNotEmpty ? incoming.city : existing.city;

    final mergedTags = <String>{
      ...existing.tags,
      ...incoming.tags,
    }.toList();

    final mergedGallery = RestaurantMediaService.prioritizePhotos([
      if (existing.imageUrl != null && existing.imageUrl!.isNotEmpty) existing.imageUrl!,
      ...existing.galleryImages,
      if (incoming.imageUrl != null && incoming.imageUrl!.isNotEmpty) incoming.imageUrl!,
      ...incoming.galleryImages,
    ], limit: 20);
    final mergedMenus = {...existing.menuImages, ...incoming.menuImages}.toList();

    return Restaurant(
      id: existing.id,
      name: resolvedName,
      cuisine: existing.cuisine.isNotEmpty && existing.cuisine != 'Dining'
          ? existing.cuisine
          : incoming.cuisine,
      area: resolvedArea,
      city: resolvedCity,
      distanceKm: resolvedDist,
      lat: resolvedLat,
      lng: resolvedLng,
      hasVerifiedCoords: resolvedVerified,
      rating: existing.rating >= incoming.rating ? existing.rating : incoming.rating,
      reviewsCount: existing.reviewsCount + incoming.reviewsCount,
      priceForTwo: existing.priceForTwo > 0 ? existing.priceForTwo : incoming.priceForTwo,
      iconEmoji: existing.iconEmoji,
      isTrending: existing.isTrending || incoming.isTrending,
      imageUrl: mergedGallery.isNotEmpty ? mergedGallery.first : null,
      galleryImages: mergedGallery,
      menuImages: mergedMenus,
      phone: existing.phone ?? incoming.phone,
      isOpenNow: existing.isOpenNow ?? incoming.isOpenNow,
      tags: mergedTags,
      aliases: aliasSet.toList(),
      googlePlaceId: existing.googlePlaceId ?? incoming.googlePlaceId,
      googleMapsUri: existing.googleMapsUri ?? incoming.googleMapsUri,
      platformOffers: mergedOffers,
    );
  }

  /// Synchronously merges a primary list with a secondary list (used when combining
  /// cached nearby cards with live search hits on Home screen).
  static List<Restaurant> mergeLists(
    List<Restaurant> primary,
    List<Restaurant> secondary,
  ) {
    final merged = List<Restaurant>.from(primary);
    for (final item in secondary) {
      final idx = merged.indexWhere((m) => areSamePhysicalVenue(m, item));
      if (idx == -1) {
        merged.add(item);
      } else {
        merged[idx] = combineRecords(merged[idx], item);
      }
    }
    return merged;
  }

  /// Persists combined links and per-platform discount summaries under the merged card id.
  static Future<void> persistMergedLinks(
    List<Restaurant> merged,
    OfferService offerService,
  ) async {
    for (final r in merged) {
      if (r.platformOffers.length <= 1) continue;
      final existingLinks = await offerService.loadLinks(r.id);
      final updatedLinks = <PlatformLink>[...existingLinks];
      for (final entry in r.platformOffers.entries) {
        final site = _siteForKey(entry.key);
        if (site == null) continue;
        final offer = entry.value;
        final idMatch = RegExp(r'(\d+)$').firstMatch(offer.payBillDeepLink) ??
            RegExp(r'(\d+)').firstMatch(offer.payBillWebUrl);
        final platId = r.id.startsWith('${entry.key}_')
            ? r.id.replaceFirst('${entry.key}_', '')
            : idMatch?.group(1);

        updatedLinks.removeWhere((l) => l.site == site);
        updatedLinks.add(PlatformLink(site, offer.payBillWebUrl, platId));

        final w = offer.walkIn.percentage;
        final b = offer.preBook.percentage;
        if (w > 0 || b > 0) {
          await offerService.saveCustomPlatformOffers(
            r.id,
            site,
            walkin: w > 0 ? w : null,
            booking: b > 0 ? b : null,
          );
        }
      }
      await offerService.saveLinks(r.id, updatedLinks);
    }
  }

  /// Resolves tight nearby candidate pairs against Google Places (directions target)
  /// when an API key is available. If two differently-named nearby listings resolve to the
  /// same Google Maps place ID, map link, or storefront pin (<=25m), they are merged.
  static Future<List<Restaurant>> mergeWithGoogleVenueCheck(
    List<Restaurant> restaurants, {
    int maxLookups = 8,
    Future<GoogleVenueDetails?> Function(Restaurant r)? lookupOverride,
  }) async {
    if (restaurants.length < 2) return restaurants;
    final apiKey = lookupOverride == null ? await GoogleMapsService.getApiKey() : 'override';
    if (apiKey == null) return restaurants;

    final lookupFn = lookupOverride ??
        (Restaurant r) => GoogleMapsService.findVenueDetails(
              restaurantName: r.name,
              area: r.area,
              city: r.city,
              biasLat: r.lat,
              biasLng: r.lng,
            );

    final suspiciousIndices = <int>{};
    for (var i = 0; i < restaurants.length; i++) {
      for (var j = i + 1; j < restaurants.length; j++) {
        final a = restaurants[i];
        final b = restaurants[j];
        final dMeters = distanceMetersBetween(a, b);
        if (dMeters == null || dMeters > 250.0) continue;

        final toksA = canonicalTokens(a.name).toSet();
        final toksB = canonicalTokens(b.name).toSet();
        final sharesToken = toksA.intersection(toksB).isNotEmpty;
        final veryClose = dMeters <= 120.0;
        if (sharesToken || veryClose) {
          suspiciousIndices.add(i);
          suspiciousIndices.add(j);
        }
      }
    }

    if (suspiciousIndices.isEmpty) return restaurants;

    final sortedIndices = suspiciousIndices.toList()
      ..sort();
    final toCheck = sortedIndices.take(maxLookups).toList();
    final updated = List<Restaurant>.from(restaurants);

    await Future.wait(toCheck.map((idx) async {
      final r = updated[idx];
      if (r.googlePlaceId != null && r.googlePlaceId!.isNotEmpty) return;
      try {
        final details = await lookupFn(r).timeout(const Duration(seconds: 4), onTimeout: () => null);
        if (details != null) {
          // Guard against distant false Google Places match (> 800m away from restaurant's own pin)
          if (r.lat != null && r.lng != null && details.lat != null && details.lng != null) {
            final mismatchMeters = Geolocator.distanceBetween(r.lat!, r.lng!, details.lat!, details.lng!);
            if (mismatchMeters > 800.0) return;
          }
          updated[idx] = r.copyWith(
            googlePlaceId: details.placeId ?? r.googlePlaceId,
            googleMapsUri: details.googleMapsUri ?? r.googleMapsUri,
            phone: r.phone ?? details.phoneNumber,
            aliases: [
              ...r.aliases,
              if (details.name != null &&
                  details.name!.trim().isNotEmpty &&
                  canonicalBaseKey(details.name!) != canonicalBaseKey(r.name))
                details.name!.trim(),
            ],
          );
        }
      } catch (_) {}
    }));

    // Re-cluster using newly attached googlePlaceId / googleMapsUri / phones
    final List<Restaurant> clustered = [];
    for (final r in updated) {
      final idx = clustered.indexWhere((c) {
        if (areSamePhysicalVenue(c, r)) return true;
        // Also catch case where resolved Google Maps Place coordinates coincide (<= 25m)
        if (c.googlePlaceId != null && r.googlePlaceId != null && c.googlePlaceId == r.googlePlaceId) {
          return true;
        }
        return false;
      });
      if (idx == -1) {
        clustered.add(r);
      } else {
        final mapsName = (r.googlePlaceId == clustered[idx].googlePlaceId &&
                clustered[idx].aliases.isNotEmpty)
            ? null
            : null;
        clustered[idx] = combineRecords(
          clustered[idx],
          r,
          googleMapsName: mapsName,
        );
      }
    }
    return clustered;
  }

  static Site? _siteForKey(String key) => switch (key) {
        'district' => Site.district,
        'swiggy' => Site.swiggy,
        'eazydiner' => Site.eazydiner,
        'magicpin' => Site.magicpin,
        _ => null,
      };
}
