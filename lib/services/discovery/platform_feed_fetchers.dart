import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import '../../core/extractors.dart';
import '../../core/http_client.dart';
import '../../core/linking.dart';
import '../../core/models.dart';
import '../../models/restaurant_deal.dart';
import '../google_maps_service.dart';
import '../offer_service.dart';
import '../restaurant_media_service.dart';
import 'location_resolver.dart';
import 'platform_discovery_service.dart';
import 'restaurant_merger.dart';

/// Platform-specific dining feed fetchers and multi-platform search runner.
class PlatformFeedFetchers {
  static List<String> extractImageUrls(dynamic raw) {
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

  static String emojiForNameAndCuisine(String name, String cuisines) {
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

  static String _extractMagicpinWebUrl(Map<String, dynamic> raw, String muid) {
    final direct = (raw['store_url'] ?? raw['web_url'] ?? raw['url'] ?? '').toString().trim();
    if (direct.startsWith('http') && direct.contains('/store/')) {
      return direct;
    }
    return 'https://magicpin.in/profilemerchant?userId=$muid';
  }

  static Future<List<Restaurant>> fetchMagicpinDiningRestaurants({
    required double lat,
    required double lng,
  }) async {
    final results = <Restaurant>[];
    final seenIds = <String>{};
    final toPersist = <({String id, List<PlatformLink> links, double? walkin, double? booking})>[];
    final offerService = OfferService();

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

    try {
      final groups = await Future.wait(categoryConfigs.map((cfg) async {
        try {
          final res = await AppHttpClient.instance.get(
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

          var pos = start + 1;
          while (pos < html.length) {
            if (html.codeUnitAt(pos) == 96 && html.codeUnitAt(pos - 1) != 92) break;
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

          final list = <Restaurant>[];
          for (final w in widgets) {
            if (w is! Map<String, dynamic>) continue;
            final items = w['voucher_items'] as List? ?? [];
            for (final item in items) {
              if (item is! Map<String, dynamic>) continue;
              final name = (item['merchant_name'] ?? item['title'] ?? '').toString().trim();
              final muid = (item['merchant_user_id'] ?? item['muid'] ?? item['merchant_id'])?.toString();
              if (name.isEmpty || muid == null || seenIds.contains(muid)) continue;

              final subcats = (item['primary_subcategory'] as List?)
                      ?.map((e) => e.toString().toLowerCase())
                      .toList() ??
                  [];
              if (subcats.contains('delivery only')) continue;

              final rLat = double.tryParse('${item['lat'] ?? item['latitude'] ?? ''}');
              final rLng = double.tryParse('${item['lon'] ?? item['longitude'] ?? ''}');
              final hasCoords = LocationResolver.isValidCoord(rLat, rLng);

              final dist = hasCoords
                  ? LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!)
                  : double.parse(((item['merchant_distance'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(1));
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

              final walkinDiscount = (item['magicpay_percent'] is num)
                  ? (item['magicpay_percent'] as num).toDouble()
                  : 0.0;
              final itemType = (item['type'] ?? '').toString().toLowerCase();
              final itemUrl = (item['url'] ?? '').toString().toLowerCase();
              final voucherMsg = (item['voucher_savings'] ?? '').toString().trim();
              final isVoucherDeal = itemType == 'voucher' ||
                  itemUrl.contains('/vouchers/') ||
                  voucherMsg.isNotEmpty;
              var prebookDiscount = 0.0;
              final bwWidget = item['booking_widget'] ?? item['bookingWidget'];
              if (bwWidget is Map) {
                final val = '${bwWidget['title']?['value'] ?? bwWidget['value'] ?? ''}';
                final m = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(val);
                if (m != null) prebookDiscount = double.tryParse(m.group(1)!) ?? 0.0;
              }
              final hasTableBooking = prebookDiscount > 0;

              var finalEmoji = cfg.emoji;
              if (isPubOrBar) {
                finalEmoji = '🍻';
              } else if (isCafe) {
                finalEmoji = '☕';
              }

              final canonicalProfileUrl = _extractMagicpinWebUrl(item, muid);
              final deeplink = 'magicpin://profilemerchant?userId=$muid';
              final mpPhotos = extractImageUrls([
                item['covers'],
                item['cover_image_url'],
                item['merchant_logo'],
              ]);
              final mpPhone = (item['merchant_mobile_number'] ?? '').toString().trim();
              final mpCampaignTags = ((item['merchant']?['campaign_tag'] ?? item['campaign_tag']) as List?)
                      ?.map((e) => e.toString().toLowerCase())
                      .toList() ??
                  const [];
              final mpDescLower = (item['description'] ?? '').toString().toLowerCase();
              final isPureVeg = item['is_veg'] == true ||
                  item['is_veg'] == 1 ||
                  item['pure_veg'] == true ||
                  subcats.any((s) => s.contains('pure veg')) ||
                  mpCampaignTags.any((t) => t == 'pure_veg' || t == 'pure veg') ||
                  mpDescLower.contains('pure veg');
              final hasJain = mpCampaignTags.any((t) => t.contains('jain')) ||
                  subcats.any((s) => s.contains('jain')) ||
                  mpDescLower.contains('jain');
              final isNonVegOnly = mpCampaignTags.any((t) => t == 'non_veg' || t == 'non-veg');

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
                  if (isPureVeg) 'Pure Veg',
                  if (hasJain) 'Jain Options Available',
                  if (!isPureVeg && (isNonVegOnly || nameLower.contains('chicken') || nameLower.contains('biryani') || nameLower.contains('kebab')))
                    'Non-Veg',
                  if (isPubOrBar) ...['Pub & Drinks', 'Nightlife'],
                  if (isCafe) 'Cafe',
                  if (!isVoucherDeal && walkinDiscount > 0) ...['Walk-in', '${walkinDiscount.toInt()}% OFF Walk-in'],
                  if (isVoucherDeal && walkinDiscount > 0) ...['Voucher Deals', 'Up to ${walkinDiscount.toInt()}% Vouchers'],
                  if (hasTableBooking && prebookDiscount > 0) ...['Pre-book', '${prebookDiscount.toInt()}% OFF Pre-book'],
                  if ((!isVoucherDeal && walkinDiscount >= 25) || (hasTableBooking && prebookDiscount >= 25)) 'Best Offer',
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
                      isVoucher: isVoucherDeal,
                      description: isVoucherDeal
                          ? (walkinDiscount > 0
                              ? 'Up to ${walkinDiscount.toInt()}% on Prepaid Vouchers'
                              : 'Prepaid Vouchers on Magicpin')
                          : (walkinDiscount > 0
                              ? 'Save ${walkinDiscount.toInt()}% via Magicpay'
                              : 'Pay bill via Magicpay'),
                    ),
                    payBillDeepLink: deeplink,
                    payBillWebUrl: canonicalProfileUrl,
                  ),
                },
              );

              toPersist.add((
                id: restId,
                links: [PlatformLink(Site.magicpin, canonicalProfileUrl, muid)],
                walkin: (!isVoucherDeal && walkinDiscount > 0) ? walkinDiscount : null,
                booking: hasTableBooking && prebookDiscount > 0 ? prebookDiscount : null,
              ));
              list.add(rest);
            }
          }
          return list;
        } catch (_) {
          return <Restaurant>[];
        }
      }));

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
    } catch (_) {}
    return results;
  }

  static Future<List<Restaurant>> fetchEazyDinerRestaurants({
    required double lat,
    required double lng,
  }) async {
    final results = <Restaurant>[];
    final seenIds = <String>{};
    final toPersist = <({String id, List<PlatformLink> links, double? walkin, double? booking})>[];
    final loc = await LocationResolver.resolveCityLocations(lat, lng);
    final offerService = OfferService();

    try {
      final groups = await Future.wait([1, 2, 3].map((page) async {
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

          final res = await AppHttpClient.instance.get(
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

          final list = <Restaurant>[];
          for (final item in items) {
            if (item is! Map<String, dynamic>) continue;
            final resId = (item['res_id'] ?? item['id'])?.toString();
            final name = (item['name'] ?? '').toString().trim();
            final code = (item['code'] ?? item['res_code'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '').trim();
            if (name.isEmpty || resId == null || code.isEmpty || seenIds.contains(resId)) continue;

            final rLat = double.tryParse('${item['lat'] ?? ''}');
            final rLng = double.tryParse('${item['lng'] ?? item['long'] ?? ''}');
            if (!LocationResolver.isValidCoord(rLat, rLng)) continue;

            final dist = LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!);
            if (dist > 15.0) continue;

            seenIds.add(resId);
            final location = (item['location'] ?? item['streetAddress'] ?? '').toString().trim();
            final city = LocationResolver.inferVenueCity(
              explicitCity: (item['addressLocality'] ?? item['restaurant_region'])?.toString(),
              area: location,
              urlSlug: code,
              fallbackCity: loc.cityName,
            );
            final rating = (item['user_reviews']?['avg_rating'] as num?)?.toDouble() ?? 4.2;
            final cuisines = (item['cuisines'] ?? '').toString().trim();

            var costForTwo = 1200.0;
            final costMatch = RegExp(r'(\d+)').firstMatch((item['cost_for_two'] ?? '').toString());
            if (costMatch != null) costForTwo = double.tryParse(costMatch.group(1)!) ?? 1200.0;

            final acceptsEazypay = item['accepts_eazypay'] == true;
            final bookable = item['bookable'] == true;
            final dealObj = item['deal'] as Map<String, dynamic>?;
            final dealTitle = dealObj?['title']?.toString() ?? '';
            final bucketCode = dealObj?['bucket_code']?.toString().toLowerCase() ?? '';
            final isPayEazyDeal = bucketCode == 'payeazy' || dealTitle.toLowerCase().contains('payeazy');
            var discountPct = 0.0;
            if (dealTitle.isNotEmpty) {
              final dm = RegExp(r'(?:Flat\s*)?(\d+)%\s*(?:Off|\+|:)').firstMatch(dealTitle) ??
                  RegExp(r'(\d+)%').firstMatch(dealTitle);
              if (dm != null) discountPct = double.tryParse(dm.group(1)!) ?? 0.0;
            }
            final walkinPct = (acceptsEazypay && isPayEazyDeal) ? discountPct : 0.0;
            final prebookPct = (bookable && !isPayEazyDeal) ? discountPct : 0.0;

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

            var finalEmoji = '🍽️';
            if (isPubOrBar) {
              finalEmoji = '🍻';
            } else if (isCafe) {
              finalEmoji = '☕';
            } else if (discountPct >= 20 || (item['is_prime'] == true)) {
              finalEmoji = '🍷';
            }

            final restUrl = code.startsWith('http') ? code : 'https://www.eazydiner.com/$code';
            final restId = 'eazydiner_$resId';
            final ezPhotos = extractImageUrls(item['image']);
            final ezHlRaw = ((item['highlight_text'] ?? item['highlights'] ?? '')).toString().toLowerCase();
            final isPureVeg = item['is_veg'] == true ||
                item['is_veg'] == 1 ||
                item['pure_veg'] == true ||
                cuisinesLower.contains('pure veg') ||
                ezHlRaw.contains('pure veg');
            final hasJain = cuisinesLower.contains('jain') || ezHlRaw.contains('jain');

            list.add(Restaurant(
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
              reviewsCount: (item['user_reviews']?['count'] as num?)?.toInt() ?? (100 + (name.hashCode.abs() % 300)),
              priceForTwo: costForTwo,
              iconEmoji: finalEmoji,
              isTrending: dist <= 3.0 || discountPct >= 20.0,
              imageUrl: ezPhotos.isNotEmpty ? ezPhotos.first : null,
              galleryImages: ezPhotos,
              tags: [
                'Going Out',
                if (item['is_prime'] == true) 'Prime',
                if (isPureVeg) 'Pure Veg',
                if (hasJain) 'Jain Options Available',
                if (isPubOrBar) ...['Pub & Drinks', 'Nightlife'],
                if (isCafe) 'Cafe',
                if (acceptsEazypay && walkinPct > 0) ...['Walk-in', '${walkinPct.toInt()}% OFF Walk-in'],
                if (bookable && prebookPct > 0) ...['Pre-book', '${prebookPct.toInt()}% OFF Pre-book'],
                if (discountPct >= 20) 'Best Offer',
              ],
              platformOffers: {
                'eazydiner': PlatformDiningOffer(
                  platformKey: 'eazydiner',
                  platformName: 'EazyDiner',
                  preBook: bookable && prebookPct > 0
                      ? OfferDetail(
                          percentage: prebookPct,
                          convenienceFee: 0.0,
                          description: 'Flat ${prebookPct.toInt()}% OFF Table Reservation',
                        )
                      : (bookable
                          ? const OfferDetail(description: 'Book table via EazyDiner')
                          : const OfferDetail()),
                  walkIn: OfferDetail(
                    percentage: walkinPct,
                    convenienceFee: 15.0,
                    description: acceptsEazypay && walkinPct > 0
                        ? 'Save ${walkinPct.toInt()}% via PayEazy'
                        : (acceptsEazypay ? 'Pay bill via PayEazy' : 'Walk-in offers only'),
                  ),
                  payBillDeepLink: restUrl,
                  payBillWebUrl: restUrl,
                ),
              },
            ));

            toPersist.add((
              id: restId,
              links: [PlatformLink(Site.eazydiner, restUrl, resId)],
              walkin: walkinPct > 0 ? walkinPct : null,
              booking: prebookPct > 0 ? prebookPct : null,
            ));
          }
          return list;
        } catch (_) {
          return <Restaurant>[];
        }
      }));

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
    } catch (_) {}
    return results;
  }

  static Future<List<Restaurant>> fetchSwiggyDineoutRestaurants({
    required double lat,
    required double lng,
  }) async {
    final results = <Restaurant>[];
    final seenIds = <String>{};
    final offerService = OfferService();
    final toPersist = <({String id, List<PlatformLink> links, double? walkin, double? booking})>[];

    try {
      final loc = await LocationResolver.resolveCityLocations(lat, lng);
      final uri = Uri.parse('https://www.swiggy.com/dineout/${loc.swiggyCity}');
      final res = await AppHttpClient.instance.get(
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

      final nd = jsonDecode(html.substring(s, e)) as Map<String, dynamic>;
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
        final rests = c['card']?['card']?['gridElements']?['infoWithStyle']?['restaurants'] as List? ?? [];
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
          final cuisines = ((info['cuisines'] as List?)?.map((x) => x.toString()).toList() ?? []).join(', ');
          final mediaPhotos = extractImageUrls(info['mediaFiles']);
          final hlList = (info['highlights'] as List?)
                  ?.map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList() ??
              <String>[];
          final vc = (info['vegClassifier'] ?? '').toString().toUpperCase();
          final isSwiggyVeg = info['veg'] == true ||
              vc == 'VEG' ||
              vc == 'VEG_CLASSIFIER_VEG' ||
              hlList.any((h) => h.toLowerCase().contains('pure veg'));
          if (isSwiggyVeg && !hlList.any((h) => h.toLowerCase().contains('pure veg'))) {
            hlList.add('Pure Veg');
          } else if ((vc == 'NON_VEG' || vc == 'VEG_CLASSIFIER_NON_VEG') &&
              !hlList.any((h) => h.toLowerCase().contains('non-veg'))) {
            hlList.add('Serves Non-Veg');
          }

          var costForTwo = 1000.0;
          final costMatch = RegExp(r'(\d+)').firstMatch((info['costForTwo'] ?? '').toString());
          if (costMatch != null) costForTwo = double.tryParse(costMatch.group(1)!) ?? 1000.0;

          final vendorDisc = info['vendorOffer']?['info']?['discountInfo']?['discountValue'];
          final walkinPct = vendorDisc is num ? vendorDisc.toDouble() : 0.0;

          var prebookPct = 0.0;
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

      for (var offset = 0; offset < candidates.length && offset < 12; offset += 6) {
        final batchResults = await Future.wait(candidates.skip(offset).take(6).map((cand) async {
          double dist = 0.0;
          double? rLat;
          double? rLng;
          bool hasCoords = false;
          String resolvedUrl = cand.ctaLink;
          double walkinPct = cand.walkinPct;
          double prebookPct = cand.prebookPct;
          final detailPhotos = <String>[...cand.photos];

          try {
            final detailRes = await AppHttpClient.instance.get(
              Uri.parse('https://www.swiggy.com/restaurants/${cand.rid}/dineout'),
              headers: {
                'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              },
            ).timeout(const Duration(seconds: 5));

            if (detailRes.statusCode == 200) {
              final dHtml = utf8.decode(detailRes.bodyBytes, allowMalformed: true);
              if (dHtml.contains('"errorCode":404') || dHtml.length < 60000) return null;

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
              resolvedUrl = PlatformDiscoveryService.sanitizeSwiggyUrl(canonical, cand.rid) ?? resolvedUrl;

              try {
                final parsed = parseOffers(Site.swiggy, dHtml);
                if (LocationResolver.isValidCoord(parsed.lat, parsed.lng)) {
                  rLat = parsed.lat;
                  rLng = parsed.lng;
                  dist = LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!);
                  hasCoords = true;
                  if (dist > 15.0) return null;
                }
                for (final o in parsed.offers) {
                  if (o.mode == Mode.walkin && o.percent > walkinPct) walkinPct = o.percent;
                  if (o.mode == Mode.booking && !o.needsOne && o.percent > prebookPct) prebookPct = o.percent;
                }
              } catch (_) {}
            }
          } catch (_) {}

          final isPubOrBar = cand.cuisines.toLowerCase().contains('bar') ||
              cand.cuisines.toLowerCase().contains('pub') ||
              cand.name.toLowerCase().contains('bar') ||
              cand.name.toLowerCase().contains('pub') ||
              cand.name.toLowerCase().contains('brew');
          final isCafe = cand.cuisines.toLowerCase().contains('cafe') ||
              cand.cuisines.toLowerCase().contains('bakery') ||
              cand.name.toLowerCase().contains('cafe');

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
            iconEmoji: isPubOrBar ? '🍻' : (isCafe ? '☕' : (walkinPct >= 20 || prebookPct >= 20 ? '🍷' : '🍽️')),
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
                  description: walkinPct > 0 ? 'Save ${walkinPct.toInt()}% via SwiggyPay' : 'Pay bill via SwiggyPay',
                ),
                payBillDeepLink: 'swiggydiners://details/${cand.rid}?source=sharing',
                payBillWebUrl: resolvedUrl,
              ),
            },
          );
        }));

        for (final r in batchResults) {
          if (r != null) results.add(r);
        }
      }

      for (final item in toPersist) {
        await offerService.saveLinks(item.id, item.links);
        await offerService.saveCustomPlatformOffers(
          item.id,
          Site.swiggy,
          walkin: item.walkin,
          booking: item.booking,
        );
      }
    } catch (_) {}
    return results;
  }

  static ({bool? isOpenNow, String? statusTag}) _parseDistrictOpenStatus(Map<String, dynamic> md) {
    final rawStatus = (md['open_status'] ?? '').toString().trim().toUpperCase();
    final rawText = (md['open_status_text'] ?? '').toString().trim();
    bool? isOpen;
    if (rawStatus.startsWith('OPEN')) {
      isOpen = true;
    } else if (rawStatus.startsWith('CLOSE')) {
      isOpen = false;
    } else if (rawText.isNotEmpty) {
      final low = rawText.toLowerCase();
      if (low.startsWith('open now') || low.startsWith('open till') || low.startsWith('open until')) {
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

  static Future<List<Restaurant>> fetchDistrictDiningRestaurants({
    required double lat,
    required double lng,
  }) async {
    final results = <Restaurant>[];
    final seenIds = <String>{};
    final offerService = OfferService();
    final toPersist = <({String id, List<PlatformLink> links, double? walkin, double? booking})>[];
    final loc = await LocationResolver.resolveCityLocations(lat, lng);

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
          if (!LocationResolver.isValidCoord(rLat, rLng)) continue;

          final dist = LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!);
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
          final discountPct = (payOffer != null && payOffer > 0) ? payOffer : 0.0;
          final prebookPct = (benefitOffer != null && benefitOffer > 0) ? benefitOffer : (offerPct ?? 0.0);

          final fullUrl = seoUrl.startsWith('http')
              ? seoUrl
              : 'https://www.district.in/dining${seoUrl.startsWith('/') ? seoUrl : '/$seoUrl'}';
          final deepLink = 'edition://r/$rid';

          final openInfo = _parseDistrictOpenStatus(md);
          final distPhotos = extractImageUrls([
            md['image_url'],
            md['image'],
            md['images'],
            it['image_url'],
            it['image'],
          ]);

          final restId = 'district_$rid';
          results.add(Restaurant(
            id: restId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Multi-Cuisine',
            area: locality.isNotEmpty ? locality : 'Nearby',
            city: LocationResolver.inferVenueCity(
              explicitCity: md['city']?.toString(),
              area: locality,
              urlSlug: seoUrl,
              fallbackCity: loc.cityName,
            ),
            distanceKm: dist,
            lat: rLat,
            lng: rLng,
            hasVerifiedCoords: true,
            rating: rating,
            reviewsCount: 180 + (name.hashCode.abs() % 500),
            priceForTwo: costForTwo,
            iconEmoji: emojiForNameAndCuisine(name, cuisines),
            isTrending: dist <= 3.0 || discountPct >= 20 || prebookPct >= 20,
            imageUrl: distPhotos.isNotEmpty ? distPhotos.first : null,
            galleryImages: distPhotos,
            isOpenNow: openInfo.isOpenNow,
            tags: [
              'Going Out',
              if (openInfo.isOpenNow == true) openInfo.statusTag ?? 'Open Now',
              if (openInfo.isOpenNow == false && openInfo.statusTag != null) openInfo.statusTag!,
              if (cuisines.toLowerCase().contains('bar')) 'Pub & Drinks',
              if (cuisines.toLowerCase().contains('cafe')) 'Cafe',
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

    // Secondary: District City Grid (only coordinate-verified entries within 15km)
    try {
      final uri = Uri.parse('https://www.district.in/dining/${loc.districtPath}');
      final res = await AppHttpClient.instance.get(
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
        final geoByUrl = <String, ({double lat, double lng})>{};
        for (final ld in RegExp(r'<script type="application/ld\+json"[^>]*>(.*?)</script>', dotAll: true).allMatches(html)) {
          try {
            final obj = jsonDecode(ld.group(1)!);
            if (obj is Map<String, dynamic> && obj['itemListElement'] is List) {
              for (final el in obj['itemListElement'] as List) {
                final it = el['item'] as Map<String, dynamic>?;
                final u = it?['url']?.toString();
                final geo = it?['geo'] as Map<String, dynamic>?;
                final glat = double.tryParse('${geo?['latitude'] ?? ''}');
                final glng = double.tryParse('${geo?['longitude'] ?? ''}');
                if (u != null && LocationResolver.isValidCoord(glat, glng)) {
                  geoByUrl[u.trim().replaceAll(RegExp(r'/+$'), '')] = (lat: glat!, lng: glng!);
                }
              }
            }
          } catch (_) {}
        }

        final s = StringBuffer();
        for (final m in RegExp(r'self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)').allMatches(html)) {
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
            var depth = 0;
            var end = arrStart;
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
                          : (url.startsWith('/') ? 'https://www.district.in$url' : 'https://www.district.in/$url'))
                      .trim()
                      .replaceAll(RegExp(r'/+$'), '');
                  final coords = geoByUrl[fullUrl];
                  if (coords == null) continue;

                  final dist = LocationResolver.calcDistanceKm(lat, lng, coords.lat, coords.lng);
                  if (dist > 15.0) continue;

                  seenIds.add(rid);
                  final rating = double.tryParse((item['rating']?['value'] ?? '').toString()) ?? 4.3;
                  String locality = '';
                  String cuisines = 'Multi-Cuisine';
                  double costForTwo = 1200.0;

                  for (final sub in item['subtitles'] as List? ?? []) {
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

                  var discountPct = 0.0;
                  var prebookPct = 0.0;
                  final hasSlot = item['slotBooking'] != null;
                  for (final tag in item['tags'] as List? ?? []) {
                    final lbl = (tag['label'] ?? '').toString();
                    final lowLbl = lbl.toLowerCase();
                    if (lowLbl.contains('cashback') || lowLbl.contains('bank') || lowLbl.contains('card')) continue;
                    final om = RegExp(r'(\d+)%').firstMatch(lbl);
                    if (om != null) {
                      final val = double.tryParse(om.group(1)!) ?? 0.0;
                      if (lowLbl.contains('walk-in') || lowLbl.contains('walkin') || lowLbl.contains('no booking') || lowLbl.contains('pay bill')) {
                        if (val > discountPct) discountPct = val;
                      } else if (lowLbl.contains('pre-book') || lowLbl.contains('prebook') || lowLbl.contains('book') || lowLbl.contains('slot') || hasSlot) {
                        if (val > prebookPct) prebookPct = val;
                      } else {
                        if (val > discountPct) discountPct = val;
                      }
                    }
                  }
                  if (!hasSlot) prebookPct = 0.0;

                  final restId = 'district_$rid';
                  final gridPhotos = extractImageUrls([item['media'], item['image'], item['thumbnail']]);
                  results.add(Restaurant(
                    id: restId,
                    name: name,
                    cuisine: cuisines,
                    area: locality.isNotEmpty ? locality : 'Nearby',
                    city: LocationResolver.inferVenueCity(
                      area: locality,
                      urlSlug: fullUrl,
                      fallbackCity: loc.cityName,
                    ),
                    distanceKm: dist,
                    lat: coords.lat,
                    lng: coords.lng,
                    hasVerifiedCoords: true,
                    rating: rating,
                    reviewsCount: 180 + (name.hashCode.abs() % 500),
                    priceForTwo: costForTwo,
                    iconEmoji: emojiForNameAndCuisine(name, cuisines),
                    isTrending: dist <= 3.0 || discountPct >= 20,
                    imageUrl: gridPhotos.isNotEmpty ? gridPhotos.first : null,
                    galleryImages: gridPhotos,
                    tags: [
                      'Going Out',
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
                        payBillDeepLink: 'edition://r/$rid',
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
    } catch (_) {}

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

  /// Merges all 4 platform feeds using [RestaurantMerger], optionally verifies tight
  /// duplicate pairs via Google Places Directions target, persists links, & sorts by distance.
  static Future<List<Restaurant>> mergeAndPersist({
    required List<Restaurant> magicpinRestaurants,
    required List<Restaurant> eazyRestaurants,
    required List<Restaurant> swiggyRestaurants,
    required List<Restaurant> districtRestaurants,
    required double distanceRefLat,
    required double distanceRefLng,
  }) async {
    var merged = RestaurantMerger.mergeLists(magicpinRestaurants, eazyRestaurants);
    merged = RestaurantMerger.mergeLists(merged, swiggyRestaurants);
    merged = RestaurantMerger.mergeLists(merged, districtRestaurants);
    merged = await RestaurantMerger.mergeWithGoogleVenueCheck(merged);

    await RestaurantMerger.persistMergedLinks(merged, OfferService());

    merged.sort((a, b) {
      final da = a.distanceKm > 0 ? a.distanceKm : 999.0;
      final db = b.distanceKm > 0 ? b.distanceKm : 999.0;
      return da.compareTo(db);
    });

    return await GoogleMapsService.enrichRoadDistances(merged, distanceRefLat, distanceRefLng);
  }

  static Future<List<Restaurant>> searchRestaurants(
    String rawQuery, {
    required double userLat,
    required double userLng,
  }) async {
    final cleanRaw = rawQuery.trim();
    if (cleanRaw.length < 2) return const [];

    final parsed = await LocationResolver.parseQueryWithLocation(
      cleanRaw,
      biasLat: userLat,
      biasLng: userLng,
    );
    final nameQuery = parsed.restaurantQuery.isNotEmpty ? parsed.restaurantQuery : cleanRaw;
    final hint = parsed.locationHint;
    final searchLat = parsed.targetLat ?? userLat;
    final searchLng = parsed.targetLng ?? userLng;
    final loc = await LocationResolver.resolveCityLocations(searchLat, searchLng);

    final offerService = OfferService();
    final normNameQ = RestaurantMerger.normalizeSearchText(nameQuery);
    bool nameMatches(String candidate) {
      final normCand = RestaurantMerger.normalizeSearchText(candidate);
      return OfferService.isStrongMatch(nameQuery, candidate) ||
          OfferService.isStrongMatch(cleanRaw, candidate) ||
          (normNameQ.isNotEmpty && normCand.contains(normNameQ));
    }

    Future<List<Restaurant>> searchDistrict() async {
      final out = <Restaurant>[];
      final seen = <String>{};
      final queries = <String>{nameQuery, if (hint != null) cleanRaw};
      final responses = await Future.wait(
        queries.map((kw) => OfferService.searchDistrictDining(keyword: kw, lat: searchLat, lng: searchLng)),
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
          if (name.isEmpty) continue;
          final matchedByName = nameMatches(name) || (chainName.isNotEmpty && nameMatches(chainName));
          // Keep District dish/menu search results even when restaurant name doesn't contain query
          final isDiningTab = (md['tab_id'] ?? 'dining').toString() == 'dining';
          if (!matchedByName && !isDiningTab) continue;

          final rLat = double.tryParse('${md['lat']}');
          final rLng = double.tryParse('${md['lon']}');
          final hasCoords = LocationResolver.isValidCoord(rLat, rLng);
          if (hasCoords && LocationResolver.calcDistanceKm(searchLat, searchLng, rLat!, rLng!) > 35.0) continue;

          final venueCity = LocationResolver.inferVenueCity(
            explicitCity: md['city']?.toString(),
            area: areaText,
            urlSlug: seoUrl,
            fallbackCity: loc.cityName,
          );
          if (!LocationResolver.matchesLocationHint(
            locationHint: hint,
            area: areaText,
            city: venueCity,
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
          final wPct = (payOffer != null && payOffer > 0) ? payOffer : 0.0;
          final bPct = (benefitOffer != null && benefitOffer > 0) ? benefitOffer : (regPct ?? 0.0);
          final distKm = hasCoords ? LocationResolver.calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;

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
          final distPhotos = extractImageUrls([md['image_url'], md['image'], md['images'], it['image_url'], it['image']]);

          out.add(Restaurant(
            id: cardId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Dining & Cafe',
            area: areaText.isNotEmpty ? areaText : venueCity,
            city: venueCity,
            distanceKm: distKm,
            lat: hasCoords ? rLat : null,
            lng: hasCoords ? rLng : null,
            hasVerifiedCoords: hasCoords,
            rating: rating,
            reviewsCount: 150,
            priceForTwo: cost,
            iconEmoji: emojiForNameAndCuisine(name, cuisines),
            isTrending: wPct >= 15 || bPct >= 15,
            imageUrl: distPhotos.isNotEmpty ? distPhotos.first : null,
            galleryImages: distPhotos,
            isOpenNow: openInfo.isOpenNow,
            tags: [
              if (wPct > 0) 'Walk-in',
              if (bPct > 0) 'Pre-book',
              'District',
              if (cuisines.toLowerCase().contains('pure veg')) 'Pure Veg',
              if (cuisines.toLowerCase().contains('jain')) 'Jain Options Available',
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

    Future<List<Restaurant>> searchEazyDiner() async {
      final out = <Restaurant>[];
      final seen = <String>{};
      try {
        final uri = Uri.parse(
          'https://force.eazydiner.com/web/autocomplete'
          '?keyword=${Uri.encodeComponent(nameQuery)}'
          '&location=${loc.eazyCitySlug}'
          '&accepts_eazypay_wallet=0',
        );
        final res = await AppHttpClient.instance.get(uri, headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'medium': 'web',
          'domain': 'https://www.eazydiner.com',
        }).timeout(const Duration(seconds: 6));

        if (res.statusCode != 200) return out;
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final items = (decoded['data'] as List?) ?? const [];

        final rawItems = <Map<String, dynamic>>[];
        String? matchingChainCode;
        String? matchingCuisineCode;

        for (final it in items) {
          if (it is! Map<String, dynamic>) continue;
          final type = (it['type'] ?? '').toString();
          final itemName = (it['name'] ?? '').toString().trim();
          final code = (it['code'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '').trim();
          if (type == 'restaurant' && code.isNotEmpty) {
            rawItems.add(it);
          } else if (type == 'chain' && code.isNotEmpty && nameMatches(itemName)) {
            matchingChainCode ??= code;
          } else if (type == 'cuisine' && code.isNotEmpty && nameMatches(itemName)) {
            matchingCuisineCode ??= code;
          }
        }

        final targetListingCode = matchingChainCode ?? matchingCuisineCode;
        if (targetListingCode != null) {
          try {
            final chainUri = Uri.parse('https://www.eazydiner.com/${loc.eazyCitySlug}/restaurants/$targetListingCode');
            final chainRes = await AppHttpClient.instance.get(chainUri, headers: {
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
          final resId = (it['res_id'] ?? it['id'])?.toString() ?? RegExp(r'-(\d+)$').firstMatch(code)?.group(1) ?? '';
          if (name.isEmpty || code.isEmpty || resId.isEmpty || seen.contains(resId)) continue;

          final rLat = double.tryParse('${it['lat'] ?? ''}');
          final rLng = double.tryParse('${it['lng'] ?? it['long'] ?? ''}');
          final hasCoords = LocationResolver.isValidCoord(rLat, rLng);
          if (hasCoords && LocationResolver.calcDistanceKm(searchLat, searchLng, rLat!, rLng!) > 35.0) continue;

          final areaStr = (it['location'] ?? it['restaurant_area'] ?? '').toString().trim();
          final cityStr = LocationResolver.inferVenueCity(
            explicitCity: (it['restaurant_city'] ?? it['restaurant_region'])?.toString(),
            area: areaStr,
            urlSlug: code,
            fallbackCity: loc.cityName,
          );
          if (!LocationResolver.matchesLocationHint(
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
          final isPayEazy = dealStr.toLowerCase().contains('payeazy') ||
              (it['deal']?['bucket_code']?.toString().toLowerCase() == 'payeazy');
          final dealPct = double.tryParse(RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(dealStr)?.group(1) ?? '') ?? 0.0;
          final ezWalkinPct = isPayEazy ? dealPct : 0.0;
          final ezBookingPct = !isPayEazy ? dealPct : 0.0;
          final distKm = hasCoords ? LocationResolver.calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;

          final cardId = 'eazydiner_$resId';
          await offerService.saveLinks(cardId, [PlatformLink(Site.eazydiner, fullUrl, resId)]);
          if (ezWalkinPct > 0 || ezBookingPct > 0) {
            await offerService.saveCustomPlatformOffers(
              cardId,
              Site.eazydiner,
              walkin: ezWalkinPct > 0 ? ezWalkinPct : null,
              booking: ezBookingPct > 0 ? ezBookingPct : null,
            );
          }

          var cost = 1500.0;
          final costM = RegExp(r'(\d+)').firstMatch((it['cost_for_two'] ?? '').toString());
          if (costM != null) cost = double.tryParse(costM.group(1)!) ?? 1500.0;
          final cuisines = (it['cuisines'] ?? 'Multi-Cuisine').toString().trim();
          final rating = (it['user_reviews']?['avg_rating'] as num?)?.toDouble() ?? (it['rating'] as num?)?.toDouble() ?? 4.3;
          final ezPhotos = extractImageUrls(it['image']);

          out.add(Restaurant(
            id: cardId,
            name: name,
            cuisine: cuisines.isNotEmpty ? cuisines : 'Multi-Cuisine',
            area: areaStr.isNotEmpty ? areaStr : cityStr,
            city: cityStr,
            distanceKm: distKm,
            lat: hasCoords ? rLat : null,
            lng: hasCoords ? rLng : null,
            hasVerifiedCoords: hasCoords,
            rating: rating,
            reviewsCount: 180,
            priceForTwo: cost,
            iconEmoji: emojiForNameAndCuisine(name, cuisines),
            isTrending: dealPct >= 15 || it['is_prime'] == true,
            imageUrl: ezPhotos.isNotEmpty ? ezPhotos.first : null,
            galleryImages: ezPhotos,
            tags: [
              if (ezWalkinPct > 0) 'Walk-in',
              if (ezBookingPct > 0) 'Pre-book',
              'EazyDiner',
              if (it['is_prime'] == true) 'Prime',
              if (it['is_veg'] == true || cuisines.toLowerCase().contains('pure veg')) 'Pure Veg',
              if (cuisines.toLowerCase().contains('jain')) 'Jain Options Available',
            ],
            platformOffers: {
              'eazydiner': PlatformDiningOffer(
                platformKey: 'eazydiner',
                platformName: 'EazyDiner',
                payBillDeepLink: fullUrl,
                payBillWebUrl: fullUrl,
                walkIn: OfferDetail(
                  description: ezWalkinPct > 0 ? 'Save ${ezWalkinPct.round()}% via PayEazy' : 'Pay Bill on PayEazy',
                  percentage: ezWalkinPct,
                ),
                preBook: OfferDetail(
                  description: ezBookingPct > 0 ? 'Pre-book ${ezBookingPct.round()}% Off' : 'EazyDiner Table Deal',
                  percentage: ezBookingPct,
                ),
              ),
            },
          ));
        }
      } catch (_) {}
      return out;
    }

    Future<List<Restaurant>> searchMagicpin() async {
      final out = <Restaurant>[];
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
        final res = await AppHttpClient.instance.get(uri, headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
          'Cookie': 'lat=$searchLat; lon=$searchLng;',
        }).timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) return out;

        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        for (final b in decoded['results'] as List? ?? const []) {
          if (b is! Map<String, dynamic> || b['type'] != 'STORES') continue;
          for (final s in b['data'] as List? ?? const []) {
            if (s is! Map<String, dynamic>) continue;
            final name = (s['merchant_name'] ?? s['name'] ?? '').toString().trim();
            if (name.isEmpty) continue;

            final subcats = (s['primary_subcategory'] as List?)?.map((e) => e.toString().toLowerCase()).toList() ?? const [];
            if (subcats.any((sc) =>
                sc == 'delivery only' ||
                sc.contains('jewellery') ||
                sc.contains('footwear') ||
                sc.contains('apparel') ||
                sc.contains('salon') ||
                sc.contains('electronics') ||
                sc.contains('pharmacy') ||
                sc.contains('grocery'))) {
              continue;
            }
            final matchedByName = nameMatches(name);
            final isFoodVenue = subcats.any((sc) =>
                sc.contains('dining') ||
                sc.contains('restaurant') ||
                sc.contains('cafe') ||
                sc.contains('qsr') ||
                sc.contains('fast food') ||
                sc.contains('bakery') ||
                sc.contains('sweet') ||
                sc.contains('nightlife') ||
                sc.contains('bar') ||
                sc.contains('dessert'));
            if (!matchedByName && !isFoodVenue) continue;

            final deep = (s['deeplink'] ?? '').toString();
            var mId = (RegExp(r'merchantId=(\d+)').firstMatch(deep) ?? RegExp(r'userId=(\d+)').firstMatch(deep))?.group(1);
            mId ??= (s['merchant']?['user_id'] ?? s['merchant_id'] ?? s['id'])?.toString();
            if (mId == null || mId.isEmpty || seen.contains(mId)) continue;

            final mObj = s['merchant'] as Map<String, dynamic>?;
            final rLat = double.tryParse('${mObj?['lat'] ?? mObj?['latitude'] ?? s['lat'] ?? ''}');
            final rLng = double.tryParse('${mObj?['lon'] ?? mObj?['longitude'] ?? s['lon'] ?? ''}');
            final hasCoords = LocationResolver.isValidCoord(rLat, rLng);
            if (hasCoords && LocationResolver.calcDistanceKm(searchLat, searchLng, rLat!, rLng!) > 35.0) continue;

            final rawLocVal = (s['locality_info']?['value'] ?? '').toString().trim();
            final areaClean = rawLocVal.replaceFirst(RegExp(r'^[\d.]+\s*(?:km|m),?\s*', caseSensitive: false), '').trim();
            final cityStr = LocationResolver.inferVenueCity(
              explicitCity: mObj?['city']?.toString(),
              area: areaClean,
              urlSlug: (s['url'] ?? '').toString(),
              fallbackCity: loc.cityName,
            );

            if (!LocationResolver.matchesLocationHint(
              locationHint: hint,
              area: areaClean,
              city: cityStr,
              lat: rLat,
              lng: rLng,
            )) {
              continue;
            }

            seen.add(mId);
            final distKm = hasCoords ? LocationResolver.calcDistanceKm(userLat, userLng, rLat!, rLng!) : 0.0;
            final mpPct = (s['magicpay_percent'] as num?)?.toDouble() ?? 0.0;
            final sType = (s['type'] ?? '').toString().toLowerCase();
            final sUrl = (s['url'] ?? '').toString().toLowerCase();
            final isVoucherSearch = sType == 'voucher' ||
                sUrl.contains('/vouchers/') ||
                (s['voucher_savings']?.toString().trim().isNotEmpty ?? false);
            final profileUrl = _extractMagicpinWebUrl(s, mId);
            final cardId = 'magicpin_$mId';

            await offerService.saveLinks(cardId, [PlatformLink(Site.magicpin, profileUrl, mId)]);
            if (!isVoucherSearch && mpPct > 0) {
              await offerService.saveCustomPlatformOffers(cardId, Site.magicpin, walkin: mpPct);
            }

            final mpPhotos = extractImageUrls([
              s['covers'],
              s['cover_image_url'],
              mObj?['cover_image_url'],
              s['merchant_logo'],
              mObj?['logo'],
            ]);
            final mpPhone = (s['merchant_mobile_number'] ?? mObj?['mobile_number'] ?? '').toString().trim();
            final mpCampaignTags = (mObj?['campaign_tag'] as List?)
                    ?.map((e) => e.toString().toLowerCase())
                    .toList() ??
                const [];
            final isPureVeg = s['is_veg'] == true ||
                mpCampaignTags.any((t) => t == 'pure_veg' || t == 'pure veg') ||
                subcats.any((sc) => sc.contains('pure veg'));
            final hasJain = mpCampaignTags.any((t) => t.contains('jain'));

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
              iconEmoji: emojiForNameAndCuisine(name, subcats.join(', ')),
              isTrending: mpPct >= 15,
              imageUrl: mpPhotos.isNotEmpty ? mpPhotos.first : null,
              galleryImages: mpPhotos,
              phone: mpPhone.isNotEmpty ? mpPhone : null,
              tags: [
                if (!isVoucherSearch && mpPct > 0) 'Walk-in',
                if (isVoucherSearch && mpPct > 0) 'Voucher Deals',
                'Magicpin',
                if (isPureVeg) 'Pure Veg',
                if (hasJain) 'Jain Options Available',
              ],
              platformOffers: {
                'magicpin': PlatformDiningOffer(
                  platformKey: 'magicpin',
                  platformName: 'Magicpin',
                  payBillDeepLink: 'magicpin://profilemerchant?userId=$mId',
                  payBillWebUrl: profileUrl,
                  walkIn: OfferDetail(
                    isVoucher: isVoucherSearch,
                    description: isVoucherSearch
                        ? (mpPct > 0 ? 'Up to ${mpPct.round()}% on Prepaid Vouchers' : 'Prepaid Vouchers on Magicpin')
                        : (mpPct > 0 ? 'Save ${mpPct.round()}% via Magicpay' : 'Pay Bill on Magicpin'),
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

    Future<List<Restaurant>> searchSwiggyAtAnchors(List<({double lat, double lng})> anchors) async {
      final out = <Restaurant>[];
      final seenIds = <String>{};
      final candList = <({
        String id,
        String name,
        String area,
        String city,
        String cuisines,
        double cost,
        double rating,
        bool matchedByName,
        List<String> extraTags,
      })>[];

      try {
        await Future.wait(anchors.map((anc) async {
          try {
            final uri = Uri.parse(
              'https://www.swiggy.com/dapi/restaurants/search/v3'
              '?lat=${anc.lat}&lng=${anc.lng}'
              '&str=${Uri.encodeComponent(nameQuery)}'
              '&trackingId=undefined&submitAction=ENTER&selectedPLTab=DINEOUT',
            );
            final res = await AppHttpClient.instance.get(uri, headers: {
              'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/124 Mobile Safari/537.36',
              'Accept': 'application/json',
            }).timeout(const Duration(seconds: 6));
            if (res.statusCode != 200) return;

            final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
            for (final c in (decoded['data']?['cards'] as List?) ?? const []) {
              final cgm = c?['groupedCard']?['cardGroupMap'] as Map<String, dynamic>?;
              if (cgm == null) continue;
              for (final tab in ['DINEOUT', 'RESTAURANT']) {
                for (final rc in (cgm[tab]?['cards'] as List?) ?? const []) {
                  final info = rc?['card']?['card']?['info'] as Map<String, dynamic>?;
                  if (info == null || info['id'] == null) continue;
                  final rid = info['id'].toString();
                  final rname = (info['name'] ?? '').toString().trim();
                  if (rname.isEmpty || seenIds.contains(rid)) continue;
                  final matchedByName = nameMatches(rname);

                  final areaName = (info['areaName'] ?? info['locality'] ?? '').toString().trim();
                  final citySlug = (info['slugs']?['city'] ?? loc.cityName).toString();
                  if (!LocationResolver.matchesLocationHint(
                    locationHint: hint,
                    area: areaName,
                    city: citySlug,
                    urlSlug: '${info['slugs']?['city'] ?? ''} ${info['slugs']?['restaurant'] ?? ''}',
                  )) {
                    continue;
                  }
                  seenIds.add(rid);
                  var cost = 1200.0;
                  final cm = RegExp(r'(\d+)').firstMatch((info['costForTwoMessage'] ?? '').toString());
                  if (cm != null) cost = double.tryParse(cm.group(1)!) ?? 1200.0;

                  final vc = (info['vegClassifier'] ?? '').toString().toUpperCase();
                  final isPureVeg = info['veg'] == true || vc == 'VEG' || vc == 'VEG_CLASSIFIER_VEG';
                  final isNonVeg = vc == 'NON_VEG' || vc == 'VEG_CLASSIFIER_NON_VEG';
                  final hl = (info['highlights'] as List?)?.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList() ?? const <String>[];

                  candList.add((
                    id: rid,
                    name: rname,
                    area: areaName,
                    city: citySlug,
                    cuisines: ((info['cuisines'] as List?) ?? const []).join(', '),
                    cost: cost,
                    rating: (info['avgRating'] as num?)?.toDouble() ?? 4.3,
                    matchedByName: matchedByName,
                    extraTags: [
                      if (isPureVeg) 'Pure Veg',
                      if (isNonVeg) 'Serves Non-Veg',
                      ...hl,
                    ],
                  ));
                }
              }
            }
          } catch (_) {}
        }));

        await Future.wait(candList.take(8).map((cand) async {
          try {
            final pageUrl = 'https://www.swiggy.com/restaurants/${cand.id}/dineout';
            final pRes = await AppHttpClient.instance.get(Uri.parse(pageUrl), headers: {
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
            final finalUrl = PlatformDiscoveryService.sanitizeSwiggyUrl(canonical, cand.id) ?? pageUrl;

            final hasCoords = LocationResolver.isValidCoord(parsedOffers.lat, parsedOffers.lng);
            if (hasCoords && LocationResolver.calcDistanceKm(searchLat, searchLng, parsedOffers.lat!, parsedOffers.lng!) > 35.0) {
              return;
            }
            if (!LocationResolver.matchesLocationHint(
              locationHint: hint,
              area: cand.area,
              city: cand.city,
              urlSlug: finalUrl,
              lat: parsedOffers.lat,
              lng: parsedOffers.lng,
            )) {
              return;
            }

            var walkinPct = 0.0;
            var bookingPct = 0.0;
            for (final o in parsedOffers.offers) {
              if (o.mode == Mode.walkin && o.percent > walkinPct) walkinPct = o.percent;
              if (o.mode == Mode.booking && !o.needsOne && o.percent > bookingPct) bookingPct = o.percent;
            }

            final distKm = hasCoords
                ? LocationResolver.calcDistanceKm(userLat, userLng, parsedOffers.lat!, parsedOffers.lng!)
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
              city: LocationResolver.inferVenueCity(
                area: cand.area,
                urlSlug: '$finalUrl ${cand.city}',
                fallbackCity: loc.cityName,
              ),
              distanceKm: distKm,
              lat: parsedOffers.lat,
              lng: parsedOffers.lng,
              hasVerifiedCoords: hasCoords,
              rating: cand.rating,
              reviewsCount: 150,
              priceForTwo: cand.cost,
              iconEmoji: emojiForNameAndCuisine(cand.name, cand.cuisines),
              isTrending: walkinPct >= 15 || bookingPct >= 15,
              imageUrl: swPhotos.isNotEmpty ? swPhotos.first : null,
              galleryImages: swPhotos,
              tags: [
                if (walkinPct > 0) 'Walk-in',
                if (bookingPct > 0) 'Pre-book',
                'Swiggy Dineout',
                ...cand.extraTags,
              ],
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
      } catch (_) {}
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

      final anchors = <({double lat, double lng})>[(lat: searchLat, lng: searchLng)];
      for (final r in [...districtList, ...eazyList]) {
        if (r.lat != null && r.lng != null) {
          final farFromAll = anchors.every(
            (a) => Geolocator.distanceBetween(a.lat, a.lng, r.lat!, r.lng!) > 5500,
          );
          if (farFromAll && anchors.length < 4) anchors.add((lat: r.lat!, lng: r.lng!));
        }
      }

      final swiggyList = await searchSwiggyAtAnchors(anchors);

      return await mergeAndPersist(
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

  /// Fetches explicitly Pure-Veg restaurants across platforms around `(lat, lng)`
  /// when the user activates "Veg Mode -> Pure Veg restaurants only".
  static Future<List<Restaurant>> searchPureVegNearby({
    required double lat,
    required double lng,
  }) async {
    final offerService = OfferService();
    final loc = await LocationResolver.resolveCityLocations(lat, lng);

    Future<List<Restaurant>> districtVeg() async {
      final out = <Restaurant>[];
      final items = await OfferService.searchDistrictDining(
        keyword: 'pure veg',
        lat: lat,
        lng: lng,
      );
      for (final it in items) {
        final md = it['metadata'] as Map<String, dynamic>?;
        if (md == null || md['status']?.toString() != 'ACTIVE') continue;
        final seoUrl = (md['seo_url'] ?? '').toString().trim();
        final rid = it['id']?.toString() ?? '';
        if (seoUrl.isEmpty || rid.isEmpty) continue;
        final displayTitle = (it['display_title'] ?? '').toString().trim();
        final parts = displayTitle.split('|');
        final name = parts.first.trim();
        if (name.isEmpty) continue;
        final rLat = double.tryParse('${md['lat']}');
        final rLng = double.tryParse('${md['lon']}');
        final hasCoords = LocationResolver.isValidCoord(rLat, rLng);
        final distKm = hasCoords ? LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!) : 0.0;
        if (hasCoords && distKm > 20.0) continue;

        final areaText = parts.length > 1 ? parts.sublist(1).join(', ').trim() : loc.cityName;
        final fullUrl = seoUrl.startsWith('http')
            ? seoUrl
            : 'https://www.district.in/dining${seoUrl.startsWith('/') ? seoUrl : '/$seoUrl'}';
        final payOffer = double.tryParse('${md['pay_offer']}') ?? 0.0;
        final benefitOffer = double.tryParse('${md['benefit_offer']}') ?? payOffer;
        final cuisines = (md['chain_subtitle'] ?? 'Pure Veg').toString().trim();
        final distPhotos = extractImageUrls([md['image_url'], md['image'], it['image_url']]);
        final cardId = 'district_$rid';
        await offerService.saveLinks(cardId, [PlatformLink(Site.district, fullUrl, rid)]);
        out.add(Restaurant(
          id: cardId,
          name: name,
          cuisine: cuisines.isNotEmpty ? cuisines : 'Pure Veg',
          area: areaText,
          city: LocationResolver.inferVenueCity(
            explicitCity: md['city']?.toString(),
            area: areaText,
            urlSlug: seoUrl,
            fallbackCity: loc.cityName,
          ),
          distanceKm: distKm,
          lat: hasCoords ? rLat : null,
          lng: hasCoords ? rLng : null,
          hasVerifiedCoords: hasCoords,
          rating: double.tryParse('${md['rating']}') ?? 4.2,
          reviewsCount: 150,
          priceForTwo: double.tryParse('${md['cft']}') ?? 600.0,
          iconEmoji: '🥗',
          imageUrl: distPhotos.isNotEmpty ? distPhotos.first : null,
          galleryImages: distPhotos,
          tags: ['Going Out', 'Pure Veg', 'District'],
          platformOffers: {
            'district': PlatformDiningOffer(
              platformKey: 'district',
              platformName: 'District',
              payBillDeepLink: 'edition://r/$rid',
              payBillWebUrl: fullUrl,
              walkIn: OfferDetail(percentage: payOffer, description: payOffer > 0 ? 'Save ${payOffer.round()}% via District Pay' : 'Pay Bill on District'),
              preBook: OfferDetail(percentage: benefitOffer, description: benefitOffer > 0 ? 'Pre-book ${benefitOffer.round()}% Off' : 'Book Table'),
            ),
          },
        ));
      }
      return out;
    }

    Future<List<Restaurant>> magicpinVeg() async {
      final out = <Restaurant>[];
      try {
        final uri = Uri.https('webapi.magicpin.in', '/search/app/universal/search/v6', {
          'search_tab': 'STORES',
          'latitude': lat.toString(),
          'longitude': lng.toString(),
          'query': 'pure veg',
          'country': 'in',
          'rows': '15',
          'collapse': 'false',
        });
        final res = await AppHttpClient.instance.get(uri, headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/124.0.0.0 Safari/537.36',
          'Accept': 'application/json',
        }).timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) return out;
        final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        for (final b in decoded['results'] as List? ?? const []) {
          if (b is! Map<String, dynamic> || b['type'] != 'STORES') continue;
          for (final s in b['data'] as List? ?? const []) {
            if (s is! Map<String, dynamic>) continue;
            final name = (s['merchant_name'] ?? '').toString().trim();
            final mObj = s['merchant'] as Map<String, dynamic>?;
            final cTags = (mObj?['campaign_tag'] as List?)?.map((e) => e.toString().toLowerCase()).toList() ?? const [];
            if (name.isEmpty) continue;
            final taggedVeg = s['is_veg'] == true ||
                cTags.any((t) => t == 'pure_veg' || t == 'pure veg') ||
                name.toLowerCase().contains('veg');
            if (!taggedVeg) continue;
            final deep = (s['deeplink'] ?? '').toString();
            final mId = (RegExp(r'merchantId=(\d+)').firstMatch(deep)?.group(1)) ?? mObj?['user_id']?.toString();
            if (mId == null || mId.isEmpty) continue;
            final rLat = double.tryParse('${mObj?['lat'] ?? ''}');
            final rLng = double.tryParse('${mObj?['lon'] ?? ''}');
            final hasCoords = LocationResolver.isValidCoord(rLat, rLng);
            final distKm = hasCoords ? LocationResolver.calcDistanceKm(lat, lng, rLat!, rLng!) : 0.0;
            if (hasCoords && distKm > 20.0) continue;
            final mpPct = (s['magicpay_percent'] as num?)?.toDouble() ?? 0.0;
            final sType = (s['type'] ?? '').toString().toLowerCase();
            final sUrl = (s['url'] ?? '').toString().toLowerCase();
            final isVoucherVeg = sType == 'voucher' ||
                sUrl.contains('/vouchers/') ||
                (s['voucher_savings']?.toString().trim().isNotEmpty ?? false);
            final profileUrl = _extractMagicpinWebUrl(s, mId);
            final photos = extractImageUrls([s['covers'], s['cover_image_url'], mObj?['cover_image_url']]);
            final cardId = 'magicpin_$mId';
            await offerService.saveLinks(cardId, [PlatformLink(Site.magicpin, profileUrl, mId)]);
            out.add(Restaurant(
              id: cardId,
              name: name,
              cuisine: 'Pure Veg Dining',
              area: (mObj?['address'] ?? loc.cityName).toString(),
              city: LocationResolver.inferVenueCity(
                explicitCity: mObj?['city']?.toString(),
                area: (mObj?['address'] ?? '').toString(),
                urlSlug: (s['url'] ?? '').toString(),
                fallbackCity: loc.cityName,
              ),
              distanceKm: distKm,
              lat: hasCoords ? rLat : null,
              lng: hasCoords ? rLng : null,
              hasVerifiedCoords: hasCoords,
              rating: (s['rating'] as num?)?.toDouble() ?? 4.2,
              reviewsCount: 120,
              priceForTwo: 600.0,
              iconEmoji: '🥗',
              imageUrl: photos.isNotEmpty ? photos.first : null,
              galleryImages: photos,
              tags: ['Going Out', 'Pure Veg', 'Magicpin'],
              platformOffers: {
                'magicpin': PlatformDiningOffer(
                  platformKey: 'magicpin',
                  platformName: 'Magicpin',
                  payBillDeepLink: 'magicpin://profilemerchant?userId=$mId',
                  payBillWebUrl: profileUrl,
                  walkIn: OfferDetail(
                    percentage: mpPct,
                    isVoucher: isVoucherVeg,
                    description: isVoucherVeg
                        ? (mpPct > 0 ? 'Up to ${mpPct.round()}% on Prepaid Vouchers' : 'Prepaid Vouchers on Magicpin')
                        : (mpPct > 0 ? 'Save ${mpPct.round()}% via Magicpay' : 'Pay Bill on Magicpin'),
                  ),
                  preBook: const OfferDetail(),
                ),
              },
            ));
          }
        }
      } catch (_) {}
      return out;
    }

    try {
      final both = await Future.wait([districtVeg(), magicpinVeg()]);
      return await mergeAndPersist(
        magicpinRestaurants: both[1],
        eazyRestaurants: const [],
        swiggyRestaurants: const [],
        districtRestaurants: both[0],
        distanceRefLat: lat,
        distanceRefLng: lng,
      );
    } catch (_) {
      return const [];
    }
  }
}
