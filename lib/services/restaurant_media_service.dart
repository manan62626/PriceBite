import 'dart:convert';
import '../core/http_client.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../models/restaurant_deal.dart';
import 'offer_service.dart';

/// Holds real restaurant photos, menu card images, highlights, and timings
/// fetched across linked dining platforms.
class RestaurantMediaBundle {
  final List<String> venuePhotos;
  final List<String> menuPhotos;
  final List<String> highlights;
  final String? timings;
  final String? phoneNumber;

  const RestaurantMediaBundle({
    this.venuePhotos = const [],
    this.menuPhotos = const [],
    this.highlights = const [],
    this.timings,
    this.phoneNumber,
  });

  bool get hasAnyMedia =>
      venuePhotos.isNotEmpty ||
      menuPhotos.isNotEmpty ||
      highlights.isNotEmpty ||
      (phoneNumber != null && phoneNumber!.isNotEmpty);
}

class RestaurantMediaService {
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
  static const String swiggyCdnPrefix =
      'https://dineout-media-assets.swiggy.com/swiggy/image/upload/fl_lossy,f_auto,q_auto,w_900/';

  static final LruMap<String, RestaurantMediaBundle> _memoryCache =
      LruMap<String, RestaurantMediaBundle>(maxEntries: 150);

  static RestaurantMediaBundle? getCached(String restaurantId) =>
      _memoryCache[restaurantId];

  static String? normalizeSwiggyMediaUrl(String? rawPath) {
    final clean = (rawPath ?? '').trim();
    if (clean.isEmpty) return null;
    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      return clean;
    }
    if (clean.contains('DINEOUT_ALL_RESTAURANTS') ||
        clean.contains('MERCHANDISING') ||
        clean.endsWith('.jpg') ||
        clean.endsWith('.jpeg') ||
        clean.endsWith('.png') ||
        clean.endsWith('.webp')) {
      return '$swiggyCdnPrefix${clean.replaceFirst(RegExp(r'^/+'), '')}';
    }
    return null;
  }

  static bool _isValidPhotoUrl(String url) {
    final lower = url.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) return false;
    if (lower.contains('default-image') ||
        lower.contains('default_image') ||
        lower.contains('circular_bank_logos') ||
        lower.contains('/features/') ||
        lower.contains('usefulbits') ||
        lower.contains('one_benefits') ||
        lower.contains('preoffer') ||
        lower.contains('offer_icon') ||
        lower.contains('blog_cm2')) {
      return false;
    }
    return true;
  }

  /// Scores image quality/source so rich gallery photos (EazyDiner/Swiggy/District)
  /// always appear before Magicpin thumbnails or small Google avatar logos.
  static int _photoPriorityScore(String url) {
    final l = url.toLowerCase();
    if (l.contains('b.zmtcdn.com/data/pictures')) return 100;
    if (l.contains('dineout-media-assets.swiggy.com')) return 95;
    if (l.contains('cloudfront.net/eazymedia/restaurant')) return 90;
    if (l.contains('googleusercontent.com') && l.contains('=s')) return 65;
    if (l.contains('img.magicpin.com')) return 55;
    if (l.contains('googleusercontent.com')) return 20; // Small profile logo fallback
    return 70;
  }

  static List<String> prioritizePhotos(Iterable<String> rawUrls, {int limit = 20}) {
    final cleaned = <String>{};
    for (final raw in rawUrls) {
      var u = raw.trim().replaceAll('&amp;', '&');
      if (u.contains('b.zmtcdn.com/data/')) {
        u = u.split('?').first;
      }
      if (_isValidPhotoUrl(u)) cleaned.add(u);
    }
    final list = cleaned.toList();
    // Skip low-res un-sized googleusercontent merchant logos when any better photo exists
    final highQuality = list.where((u) => _photoPriorityScore(u) > 30).toList();
    final source = highQuality.isNotEmpty ? highQuality : list;
    source.sort((a, b) => _photoPriorityScore(b).compareTo(_photoPriorityScore(a)));
    return source.take(limit).toList();
  }

  static Future<RestaurantMediaBundle> fetchForRestaurant({
    required String restaurantId,
    List<PlatformLink> links = const [],
    List<String> seedGallery = const [],
    List<String> seedMenu = const [],
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _memoryCache.containsKey(restaurantId)) {
      return _memoryCache[restaurantId]!;
    }

    final venueSet = <String>{
      for (final u in prioritizePhotos(seedGallery, limit: 20)) u,
    };
    final menuSet = <String>{
      for (final u in seedMenu)
        if (_isValidPhotoUrl(u)) u,
    };
    final highlightSet = <String>{};
    String? timings;
    String? phoneNumber;

    final client = AppHttpClient.instance;
    try {
      await Future.wait(links.map((link) async {
        try {
          if (link.site == Site.eazydiner && link.url.startsWith('http')) {
            final res = await client.get(
              Uri.parse(link.url),
              headers: const {'User-Agent': _ua, 'Accept': 'text/html'},
            ).timeout(const Duration(seconds: 7));
            if (res.statusCode == 200) {
              final html = utf8.decode(res.bodyBytes, allowMalformed: true);
              final m = RegExp(
                r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
                dotAll: true,
              ).firstMatch(html);
              if (m != null) {
                final nd = jsonDecode(m.group(1)!) as Map<String, dynamic>;
                final data = nd['props']?['pageProps']?['detailPageV2']?['data']
                    as Map<String, dynamic>?;
                if (data != null) {
                  for (final key in const [
                    'images',
                    'restaurant_posted_images',
                    'user_posted_images',
                  ]) {
                    final list = data[key] as List? ?? const [];
                    for (final item in list) {
                      final u = item is Map ? (item['image'] ?? item['url'] ?? '').toString() : item.toString();
                      if (_isValidPhotoUrl(u)) venueSet.add(u);
                    }
                  }
                  final menus = data['menus'] as List? ?? const [];
                  for (final section in menus) {
                    if (section is! Map) continue;
                    final content = section['content'] as List? ?? const [];
                    for (final entry in content) {
                      if (entry is! Map) continue;
                      final u = (entry['image'] ?? entry['thumbnail'] ?? '').toString();
                      if (_isValidPhotoUrl(u)) menuSet.add(u);
                    }
                  }
                  final features = data['features'] as List? ?? const [];
                  for (final f in features) {
                    final fname = f is Map ? (f['name'] ?? '').toString().trim() : f.toString().trim();
                    if (fname.isNotEmpty) highlightSet.add(fname);
                  }
                  if (data['has_dynamic_buffet'] == true) {
                    highlightSet.add('Buffet');
                  }
                  final rawTimings = data['timings'];
                  if (rawTimings is String && rawTimings.trim().isNotEmpty) {
                    timings ??= rawTimings.trim();
                  }
                  final rawPhone = data['phone']?.toString().trim();
                  if (rawPhone != null && rawPhone.isNotEmpty) {
                    phoneNumber ??= rawPhone;
                  }
                }
              }
            }
          } else if (link.site == Site.swiggy && link.url.startsWith('http')) {
            final cleanBase = link.url.split('?').first.replaceFirst(RegExp(r'/+$'), '');
            final menuUrl = cleanBase.endsWith('/menu') ? cleanBase : '$cleanBase/menu';

            final responses = await Future.wait([
              client.get(Uri.parse(cleanBase), headers: const {'User-Agent': _ua}).timeout(const Duration(seconds: 7)),
              client.get(Uri.parse(menuUrl), headers: const {'User-Agent': _ua}).timeout(const Duration(seconds: 7)),
            ]);

            if (responses[0].statusCode == 200) {
              final dHtml = utf8.decode(responses[0].bodyBytes, allowMalformed: true);
              for (final m in RegExp(r'DINEOUT_ALL_RESTAURANTS/IMAGES/[^"\s\\]+').allMatches(dHtml)) {
                final u = normalizeSwiggyMediaUrl(m.group(0));
                if (u != null && _isValidPhotoUrl(u)) {
                  venueSet.add(u);
                  if (venueSet.length >= 24) break;
                }
              }
              final hlMatch = RegExp(r'"highlights"\s*:\s*\[([^\]]+)\]').firstMatch(dHtml);
              if (hlMatch != null) {
                try {
                  final hlList = jsonDecode('[${hlMatch.group(1)}]') as List;
                  for (final h in hlList) {
                    final clean = h.toString().trim();
                    if (clean.isNotEmpty) highlightSet.add(clean);
                  }
                } catch (_) {}
              }
            }

            if (responses[1].statusCode == 200) {
              final mHtml = utf8.decode(responses[1].bodyBytes, allowMalformed: true);
              for (final m in RegExp(r'DINEOUT_ALL_RESTAURANTS/IMAGES/[^"\s\\]+').allMatches(mHtml)) {
                final u = normalizeSwiggyMediaUrl(m.group(0));
                if (u != null && _isValidPhotoUrl(u)) {
                  menuSet.add(u);
                  if (menuSet.length >= 24) break;
                }
              }
            }
          } else if (link.site == Site.district && link.url.startsWith('http')) {
            final res = await client
                .get(Uri.parse(link.url), headers: const {'User-Agent': _ua})
                .timeout(const Duration(seconds: 7));
            if (res.statusCode == 200) {
              final dHtml = utf8.decode(res.bodyBytes, allowMalformed: true);
              for (final m in RegExp(
                r'https?://b\.zmtcdn\.com/data/pictures/[^"\s\\<>]+\.(?:jpg|jpeg|png|webp)',
                caseSensitive: false,
              ).allMatches(dHtml)) {
                final cleanBase = m.group(0)!.split('?').first;
                if (_isValidPhotoUrl(cleanBase)) {
                  venueSet.add(cleanBase);
                  if (venueSet.length >= 24) break;
                }
              }
              for (final m in RegExp(
                r'https?://b\.zmtcdn\.com/data/menus/[^"\s\\<>]+\.(?:jpg|jpeg|png|webp)',
                caseSensitive: false,
              ).allMatches(dHtml)) {
                final cleanMenu = m.group(0)!.split('?').first;
                if (_isValidPhotoUrl(cleanMenu)) {
                  menuSet.add(cleanMenu);
                  if (menuSet.length >= 24) break;
                }
              }
            }
          } else if (link.site == Site.magicpin && link.url.startsWith('http')) {
            final res = await client
                .get(Uri.parse(link.url), headers: const {'User-Agent': _ua})
                .timeout(const Duration(seconds: 6));
            if (res.statusCode == 200) {
              final mHtml = utf8.decode(res.bodyBytes, allowMalformed: true);
              for (final m in RegExp(
                r'https?://img\.magicpin\.com/[^"\s\\]+',
                caseSensitive: false,
              ).allMatches(mHtml)) {
                final u = m.group(0)!;
                if (_isValidPhotoUrl(u)) {
                  venueSet.add(u);
                  if (venueSet.length >= 16) break;
                }
              }
            }
          }
        } catch (_) {}
      }));
    } catch (_) {}

    // Avoid duplicating menu card images inside venue gallery unless only in menu
    final finalMenus = menuSet.take(24).toList();
    final finalVenue = prioritizePhotos(
      venueSet.where((u) => !finalMenus.contains(u)),
      limit: 24,
    );
    if (finalVenue.isEmpty && seedGallery.isNotEmpty) {
      finalVenue.addAll(prioritizePhotos(seedGallery, limit: 12));
    }

    final bundle = RestaurantMediaBundle(
      venuePhotos: finalVenue,
      menuPhotos: finalMenus,
      highlights: highlightSet.toList(),
      timings: timings,
      phoneNumber: phoneNumber,
    );
    _memoryCache[restaurantId] = bundle;
    return bundle;
  }

  /// Extracts District venue photos (`b.zmtcdn.com/data/pictures/`), menu images
  /// (`b.zmtcdn.com/data/menus/`), and optional phone number from District HTML.
  static void extractDistrictHtmlMedia(
    String html, {
    required Set<String> venueSet,
    required Set<String> menuSet,
    void Function(String phone)? onPhoneFound,
  }) {
    for (final m in RegExp(
      r'https?://b\.zmtcdn\.com/data/pictures/[^"\s\\<>]+',
      caseSensitive: false,
    ).allMatches(html)) {
      final cleanUrl = m.group(0)!.split('?').first;
      if (_isValidPhotoUrl(cleanUrl)) {
        venueSet.add(cleanUrl);
        if (venueSet.length >= 20) break;
      }
    }
    for (final m in RegExp(
      r'https?://b\.zmtcdn\.com/data/menus/[^"\s\\<>]+',
      caseSensitive: false,
    ).allMatches(html)) {
      final cleanMenu = m.group(0)!.split('?').first;
      if (_isValidPhotoUrl(cleanMenu)) {
        menuSet.add(cleanMenu);
        if (menuSet.length >= 24) break;
      }
    }
    if (onPhoneFound != null) {
      final telMatch = RegExp(
        r'"telephone"\s*:\s*"([^"]{7,24})"',
        caseSensitive: false,
      ).firstMatch(html);
      final phone = telMatch?.group(1)?.trim() ?? '';
      if (phone.isNotEmpty) onPhoneFound(phone);
    }
  }

  /// Batch-enriches top District restaurants whose API card only included 0-1 cover
  /// photo with full Zomato/District venue galleries and menu images.
  static Future<List<Restaurant>> enrichDistrictRestaurants(
    List<Restaurant> restaurants, {
    int maxFetch = 8,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (restaurants.isEmpty || maxFetch <= 0) return restaurants;
    final targets = <int>[];
    for (var i = 0; i < restaurants.length; i++) {
      final r = restaurants[i];
      final url = r.platformOffers['district']?.payBillWebUrl ?? '';
      if (url.startsWith('http') &&
          r.galleryImages.length <= 1 &&
          r.menuImages.isEmpty) {
        targets.add(i);
        if (targets.length >= maxFetch) break;
      }
    }
    if (targets.isEmpty) return restaurants;

    final updated = List<Restaurant>.from(restaurants);
    final client = AppHttpClient.instance;
    try {
      await Future.wait(targets.map((idx) async {
        final r = updated[idx];
        final url = r.platformOffers['district']!.payBillWebUrl;
        try {
          final res = await client
              .get(Uri.parse(url), headers: const {'User-Agent': _ua})
              .timeout(timeout);
          if (res.statusCode != 200) return;
          final html = utf8.decode(res.bodyBytes, allowMalformed: true);
          final venueSet = <String>{
            if (r.imageUrl != null && r.imageUrl!.startsWith('http')) r.imageUrl!,
            ...r.galleryImages,
          };
          final menuSet = <String>{...r.menuImages};
          String? foundPhone = r.phone;
          extractDistrictHtmlMedia(
            html,
            venueSet: venueSet,
            menuSet: menuSet,
            onPhoneFound: (p) => foundPhone ??= p,
          );
          final menus = menuSet.take(24).toList();
          final photos = prioritizePhotos(
            venueSet.where((u) => !menus.contains(u)),
            limit: 20,
          );
          if (photos.isEmpty && r.imageUrl != null) {
            photos.add(r.imageUrl!);
          }
          if (photos.isNotEmpty || menus.isNotEmpty || foundPhone != r.phone) {
            _memoryCache[r.id] = RestaurantMediaBundle(
              venuePhotos: photos,
              menuPhotos: menus,
              phoneNumber: foundPhone,
            );
            updated[idx] = r.copyWith(
              imageUrl: photos.isNotEmpty ? photos.first : r.imageUrl,
              galleryImages: photos,
              menuImages: menus,
              phone: foundPhone ?? r.phone,
            );
          }
        } catch (_) {}
      }));
    } catch (_) {}
    return updated;
  }

  /// Lazily enriches a Home card that currently has `< 2` photos or only a Magicpin
  /// logo/cover by fetching linked pages and cross-platform matches.
  static Future<Restaurant?> enrichHomeRestaurant(
    Restaurant rest, {
    OfferService? offerService,
  }) async {
    final existingCount = <String>{
      if (rest.imageUrl != null && rest.imageUrl!.startsWith('http')) rest.imageUrl!,
      ...rest.galleryImages.where((u) => u.startsWith('http')),
    }.length;
    final onlyMagicpinLead = (rest.imageUrl ?? '').contains('magicpin');
    if (existingCount >= 3 && !onlyMagicpinLead && rest.menuImages.isNotEmpty) {
      return null;
    }

    final offers = offerService ?? OfferService();
    var links = await offers.loadLinks(rest.id);
    final linkSites = links.map((l) => l.site).toSet();

    // Synthesize any missing platform links from platformOffers web URLs already on the card
    void addOfferUrlIfMissing(Site site, String key) {
      if (linkSites.contains(site)) return;
      final url = rest.platformOffers[key]?.payBillWebUrl ?? '';
      if (url.startsWith('http')) {
        links = [...links, PlatformLink(site, url, null)];
        linkSites.add(site);
      }
    }

    addOfferUrlIfMissing(Site.district, 'district');
    addOfferUrlIfMissing(Site.eazydiner, 'eazydiner');
    addOfferUrlIfMissing(Site.swiggy, 'swiggy');
    addOfferUrlIfMissing(Site.magicpin, 'magicpin');

    // Cross-discover rich-photo platforms when card only had Magicpin / 0-1 cover
    final hasRichPhotoSource = linkSites.contains(Site.district) ||
        linkSites.contains(Site.eazydiner) ||
        linkSites.contains(Site.swiggy);
    if (!hasRichPhotoSource || existingCount < 2) {
      final hint = (rest.area.isNotEmpty && rest.area != 'Nearby') ? rest.area : rest.city;
      final maxKm = rest.hasVerifiedCoords ? 3.5 : 8.0;
      final futures = <Future<DiscoveredOfferInfo?>>[
        if (!linkSites.contains(Site.eazydiner))
          offers.autoDiscoverEazyDiner(
            rest.name,
            lat: rest.lat,
            lng: rest.lng,
            locationHint: hint,
            maxDistKm: maxKm,
          ),
        if (!linkSites.contains(Site.district))
          offers.autoDiscoverDistrict(
            rest.name,
            lat: rest.lat,
            lng: rest.lng,
            locationHint: hint,
            maxDistKm: maxKm,
          ),
        if (!linkSites.contains(Site.swiggy))
          offers.autoDiscoverSwiggy(
            rest.name,
            lat: rest.lat,
            lng: rest.lng,
            locationHint: hint,
            maxDistKm: maxKm,
          ),
      ];
      if (futures.isNotEmpty) {
        try {
          final found = await Future.wait(futures).timeout(const Duration(seconds: 6));
          final bySite = {for (final l in links) l.site: l};
          var changed = false;
          for (final info in found) {
            if (info != null && info.link.url.startsWith('http')) {
              bySite[info.link.site] = info.link;
              changed = true;
            }
          }
          if (changed) {
            links = bySite.values.toList();
            await offers.saveLinks(rest.id, links);
          }
        } catch (_) {}
      }
    }

    if (links.isEmpty) return null;

    final seedGallery = <String>[
      if (rest.imageUrl != null && rest.imageUrl!.startsWith('http')) rest.imageUrl!,
      ...rest.galleryImages,
    ];
    final bundle = await fetchForRestaurant(
      restaurantId: rest.id,
      links: links,
      seedGallery: seedGallery,
      seedMenu: rest.menuImages,
    );

    final mergedPhotos = prioritizePhotos([
      ...bundle.venuePhotos,
      ...seedGallery,
    ], limit: 20);
    final mergedMenus = <String>{
      ...bundle.menuPhotos,
      ...rest.menuImages,
    }.take(24).toList();
    final mergedPhone = (rest.phone != null && rest.phone!.isNotEmpty)
        ? rest.phone
        : bundle.phoneNumber;

    final improvedLead = mergedPhotos.isNotEmpty && mergedPhotos.first != rest.imageUrl;
    final morePhotos = mergedPhotos.length > existingCount;
    final moreMenus = mergedMenus.length > rest.menuImages.length;
    final newPhone = mergedPhone != rest.phone;

    if (!improvedLead && !morePhotos && !moreMenus && !newPhone) {
      return null;
    }

    return rest.copyWith(
      imageUrl: mergedPhotos.isNotEmpty ? mergedPhotos.first : rest.imageUrl,
      galleryImages: mergedPhotos.isNotEmpty ? mergedPhotos : rest.galleryImages,
      menuImages: mergedMenus,
      phone: mergedPhone,
    );
  }
}
