import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../core/pricing.dart';
import '../core/state.dart';
import '../models/dine_out_quote.dart';
import '../models/restaurant_deal.dart' show Restaurant;
import '../models/saved_dine_out_comparison.dart';
import '../services/account_storage_service.dart';
import '../services/app_launcher_service.dart';
import '../services/google_maps_service.dart';
import '../services/history_storage_service.dart';
import '../services/nearby_service.dart';
import '../services/offer_service.dart';
import '../services/platform_session_service.dart';
import '../services/restaurant_media_service.dart';
import '../services/saved_restaurants_service.dart';
import '../services/share_receiver_service.dart';
import '../widgets/compare_bill_controls.dart';
import '../widgets/photo_gallery_viewer.dart';
import '../widgets/restaurant_thumbnail.dart';

class LiveCompareScreen extends StatefulWidget {
  final String restaurantId;
  final String restaurantName;
  final String restaurantEmoji;
  final String? restaurantArea;
  final String? restaurantCity;
  final double? userLat;
  final double? userLng;
  final double? restaurantLat;
  final double? restaurantLng;
  final Restaurant? restaurant;
  final double? initialBill;
  final double? initialNotEligible;
  final int? initialSplitCount;

  const LiveCompareScreen({
    super.key,
    required this.restaurantId,
    required this.restaurantName,
    this.restaurantEmoji = '🍽️',
    this.restaurantArea,
    this.restaurantCity,
    this.userLat,
    this.userLng,
    this.restaurantLat,
    this.restaurantLng,
    this.restaurant,
    this.initialBill,
    this.initialNotEligible,
    this.initialSplitCount,
  });

  @override
  State<LiveCompareScreen> createState() => _LiveCompareScreenState();
}

class _LiveCompareScreenState extends State<LiveCompareScreen> {
  final OfferService _offerService = OfferService();
  final HistoryStorageService _historyService = const HistoryStorageService();
  late final TextEditingController _billController;
  late final TextEditingController _nonEligibleController;

  Mode _mode = Mode.walkin;
  List<QuoteResult> _quotes = [];
  bool _isLoading = false;
  bool _hasFetched = false;
  String? _fetchError;
  final Set<String> _recordedDeals = {};
  String _selectedCard = 'mine';
  int _splitCount = 1;
  bool _showSplitAndExcluded = false;
  bool _hasEazyDinerPrime = false;
  bool _isSaved = false;
  RestaurantMediaBundle _media = const RestaurantMediaBundle();
  GoogleVenueDetails? _venueDetails;
  String? _venuePhone;
  bool _showMenuPhotosTab = false;
  double? _resolvedLat;
  double? _resolvedLng;
  String _eazyCitySlug = '';
  String _swiggyCity = '';
  String? _parsedRestaurantQuery;
  String? _locationHint;

  bool get _hasExactBranchCoords =>
      widget.restaurantLat != null && widget.restaurantLng != null;

  static const Map<Site, _SiteStyle> _styles = {
    Site.swiggy: _SiteStyle(
      name: 'Swiggy Dineout',
      color: Color(0xFFFC8019),
      icon: Icons.delivery_dining,
      schemeKey: 'swiggy',
    ),
    Site.district: _SiteStyle(
      name: 'District',
      color: Color(0xFFE23744),
      icon: Icons.local_activity,
      schemeKey: 'district',
    ),
    Site.eazydiner: _SiteStyle(
      name: 'EazyDiner',
      color: Color(0xFFE94B3C),
      icon: Icons.table_restaurant,
      schemeKey: 'eazydiner',
    ),
    Site.magicpin: _SiteStyle(
      name: 'Magicpin',
      color: Color(0xFF8A2BE2),
      icon: Icons.auto_awesome,
      schemeKey: 'magicpin',
    ),
  };

  @override
  void initState() {
    super.initState();
    _billController = TextEditingController(
      text: widget.initialBill != null && widget.initialBill! > 0
          ? widget.initialBill!.toStringAsFixed(0)
          : '1500',
    );
    _nonEligibleController = TextEditingController(
      text: widget.initialNotEligible != null && widget.initialNotEligible! > 0
          ? widget.initialNotEligible!.toStringAsFixed(0)
          : '',
    );
    _splitCount = widget.initialSplitCount != null && widget.initialSplitCount! > 1
        ? widget.initialSplitCount!
        : 1;
    if ((double.tryParse(_nonEligibleController.text) ?? 0.0) > 0 || _splitCount > 1) {
      _showSplitAndExcluded = true;
    }

    final rest = widget.restaurant;
    if (rest != null) {
      final seedGallery = <String>[
        if (rest.imageUrl != null && rest.imageUrl!.isNotEmpty) rest.imageUrl!,
        ...rest.galleryImages,
      ];
      _venuePhone = rest.phone;
      _media = RestaurantMediaBundle(
        venuePhotos: seedGallery.toSet().toList(),
        menuPhotos: rest.menuImages,
        phoneNumber: rest.phone,
      );
    }
    _loadSavedState();
    _checkLinks();
  }

  @override
  void dispose() {
    _billController.dispose();
    _nonEligibleController.dispose();
    super.dispose();
  }

  String? get _effectivePhone {
    for (final candidate in [
      _venuePhone,
      _media.phoneNumber,
      _venueDetails?.phoneNumber,
      widget.restaurant?.phone,
    ]) {
      final first = (candidate ?? '').split(RegExp(r'[,;/|]')).first.trim();
      if (first.isNotEmpty) return first;
    }
    return null;
  }

  Future<GoogleVenueDetails?> _loadVenueDetails() async {
    if (_venueDetails != null) return _venueDetails;
    try {
      final details = await GoogleMapsService.findVenueDetails(
        restaurantName: _parsedRestaurantQuery ?? widget.restaurantName,
        area: widget.restaurantArea,
        city: widget.restaurantCity,
        biasLat: widget.restaurantLat ?? _resolvedLat ?? widget.userLat,
        biasLng: widget.restaurantLng ?? _resolvedLng ?? widget.userLng,
      ).timeout(const Duration(seconds: 4), onTimeout: () => null);
      if (details != null && mounted) {
        setState(() {
          _venueDetails = details;
          if ((_venuePhone ?? '').isEmpty && (details.phoneNumber ?? '').isNotEmpty) {
            _venuePhone = details.phoneNumber;
          }
        });
      }
      return details;
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadVenueMedia(List<PlatformLink> links, {bool forceRefresh = false}) async {
    final rest = widget.restaurant;
    final seedGallery = <String>[
      if (rest?.imageUrl != null && rest!.imageUrl!.isNotEmpty) rest.imageUrl!,
      ...?rest?.galleryImages,
    ];
    final bundle = await RestaurantMediaService.fetchForRestaurant(
      restaurantId: widget.restaurantId,
      links: links,
      seedGallery: seedGallery,
      seedMenu: rest?.menuImages ?? const [],
      forceRefresh: forceRefresh,
    );
    if (!mounted) return;
    setState(() {
      _media = bundle;
      if ((_venuePhone ?? '').isEmpty && (bundle.phoneNumber ?? '').isNotEmpty) {
        _venuePhone = bundle.phoneNumber;
      }
      if (_showMenuPhotosTab && _media.menuPhotos.isEmpty && _media.venuePhotos.isNotEmpty) {
        _showMenuPhotosTab = false;
      }
    });
  }

  Restaurant get _asRestaurant =>
      widget.restaurant ??
      Restaurant(
        id: widget.restaurantId,
        name: widget.restaurantName,
        cuisine: 'Dining',
        area: widget.restaurantArea ?? '',
        city: widget.restaurantCity ?? '',
        distanceKm: 0.0,
        lat: _resolvedLat ?? widget.restaurantLat,
        lng: _resolvedLng ?? widget.restaurantLng,
        rating: 0.0,
        priceForTwo: 0.0,
        iconEmoji: widget.restaurantEmoji,
        platformOffers: const {},
      );

  Future<void> _loadSavedState() async {
    final ids = await SavedRestaurantsService.loadSavedIds();
    if (mounted) {
      setState(() => _isSaved = ids.contains(widget.restaurantId));
    }
  }

  Future<void> _toggleSaved() async {
    HapticFeedback.lightImpact();
    final nowSaved = await SavedRestaurantsService.toggleSaved(_asRestaurant);
    if (!mounted) return;
    setState(() => _isSaved = nowSaved);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            nowSaved
                ? 'Saved ${widget.restaurantName} to bookmarks'
                : 'Removed ${widget.restaurantName} from bookmarks',
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _openVenueDirections() async {
    HapticFeedback.lightImpact();
    final details = _venueDetails ?? await _loadVenueDetails();
    final placeId = details?.placeId?.trim();
    final destLat = details?.lat ?? widget.restaurantLat;
    final destLng = details?.lng ?? widget.restaurantLng;
    final destText = (details?.formattedAddress?.trim().isNotEmpty == true)
        ? details!.formattedAddress!.trim()
        : [
            details?.name ?? widget.restaurantName,
            widget.restaurantArea,
            widget.restaurantCity,
          ]
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && s != 'Nearby')
            .join(', ');

    final Uri uri;
    if (placeId != null && placeId.isNotEmpty) {
      uri = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': destText.isNotEmpty
            ? destText
            : ((destLat != null && destLng != null) ? '$destLat,$destLng' : widget.restaurantName),
        'destination_place_id': placeId,
        'travelmode': 'driving',
      });
    } else if (destLat != null && destLng != null) {
      uri = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': '$destLat,$destLng',
        'travelmode': 'driving',
      });
    } else {
      uri = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': destText.isNotEmpty ? destText : widget.restaurantName,
        'travelmode': 'driving',
      });
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _callRestaurant() async {
    HapticFeedback.lightImpact();
    var phone = _effectivePhone;
    if (phone == null) {
      await _loadVenueDetails();
      phone = _effectivePhone;
    }
    if (phone == null || phone.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Phone number not listed for ${widget.restaurantName}'),
              duration: const Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return;
    }
    final dialNumber = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (dialNumber.length < 6) return;
    await launchUrl(
      Uri(scheme: 'tel', path: dialNumber),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _openVenueMaps({String suffix = ''}) async {
    HapticFeedback.lightImpact();
    final details = _venueDetails;
    if (suffix.isEmpty && (details?.googleMapsUri ?? '').isNotEmpty) {
      await launchUrl(
        Uri.parse(details!.googleMapsUri!),
        mode: LaunchMode.externalApplication,
      );
      return;
    }
    final query = [
      details?.name ?? widget.restaurantName,
      if (details?.formattedAddress != null && details!.formattedAddress!.isNotEmpty)
        details.formattedAddress!
      else ...[
        widget.restaurantArea,
        widget.restaurantCity,
      ],
      if (suffix.isNotEmpty) suffix,
    ].whereType<String>().where((s) => s.trim().isNotEmpty && s != 'Nearby').join(' ');
    final params = <String, String>{
      'api': '1',
      'query': query,
      if (suffix.isEmpty && (details?.placeId ?? '').isNotEmpty)
        'query_place_id': details!.placeId!,
    };
    final uri = Uri.https('www.google.com', '/maps/search/', params);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _shareBestDeal() async {
    HapticFeedback.lightImpact();
    final validQuotes = _quotes.where((r) => r.quote != null).toList();
    final location = [
      widget.restaurantArea,
      widget.restaurantCity,
    ].whereType<String>().where((s) => s.trim().isNotEmpty && s != 'Nearby').join(', ');
    final title = location.isNotEmpty ? '${widget.restaurantName} ($location)' : widget.restaurantName;

    final shareUrl = ShareReceiverService.buildRestaurantShareUrl(
      restaurantId: widget.restaurantId,
      restaurantName: widget.restaurantName,
      restaurantEmoji: widget.restaurantEmoji,
      area: widget.restaurantArea,
      city: widget.restaurantCity,
      lat: _venueDetails?.lat ?? widget.restaurantLat,
      lng: _venueDetails?.lng ?? widget.restaurantLng,
    );

    final String message;
    if (validQuotes.isNotEmpty) {
      final best = validQuotes.first.quote!;
      final styleName = _styles[best.site]?.name ?? best.site.label;
      final savedAmt = (best.bill - best.payNow).round();
      message = '${widget.restaurantEmoji} $title\n'
          'Best dining deal on PriceBite: Save ₹$savedAmt via $styleName (${best.offer.title})\n\n'
          'Open ${widget.restaurantName} in PriceBite:\n$shareUrl';
    } else {
      message = '${widget.restaurantEmoji} Check out dining deals for $title on PriceBite!\n\n'
          'Open ${widget.restaurantName} in PriceBite:\n$shareUrl';
    }

    final openedNativeChooser = await ShareReceiverService.shareText(
      message,
      subject: '$title on PriceBite',
    );
    if (!openedNativeChooser && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Restaurant link & deal copied to clipboard'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }
  }

  Future<({double lat, double lng})?> _ensureLocation() async {
    if (_resolvedLat != null && _resolvedLng != null) {
      if (_eazyCitySlug.isEmpty || _swiggyCity.isEmpty) {
        final loc = await NearbyService.resolveCityLocations(_resolvedLat!, _resolvedLng!);
        _eazyCitySlug = loc.eazyCitySlug;
        _swiggyCity = loc.swiggyCity;
      }
      return (lat: _resolvedLat!, lng: _resolvedLng!);
    }

    // Prioritize exact restaurant branch coords first so linking never locks onto a wrong city
    double? lat = widget.restaurantLat;
    double? lng = widget.restaurantLng;

    final explicitHint = [
      widget.restaurantArea,
      widget.restaurantCity,
    ].whereType<String>().where((s) => s.trim().isNotEmpty && s.trim() != 'Nearby').join(' ');

    if (!_hasExactBranchCoords) {
      final parsed = await NearbyService.parseQueryWithLocation(
        widget.restaurantName,
        biasLat: widget.userLat,
        biasLng: widget.userLng,
      );
      if (parsed.restaurantQuery.isNotEmpty) {
        _parsedRestaurantQuery = parsed.restaurantQuery;
      }
      if (parsed.locationHint != null && parsed.locationHint!.isNotEmpty) {
        _locationHint = parsed.locationHint;
      }
      if (parsed.targetLat != null && parsed.targetLng != null) {
        lat = parsed.targetLat;
        lng = parsed.targetLng;
      }
    }

    if (_locationHint == null && explicitHint.isNotEmpty) {
      _locationHint = explicitHint.toLowerCase();
    }

    lat ??= widget.userLat;
    lng ??= widget.userLng;
    if (lat == null || lng == null) {
      final pos = await NearbyService.getCurrentPosition();
      if (pos != null) {
        lat = pos.latitude;
        lng = pos.longitude;
      }
    }
    if (lat != null && lng != null) {
      _resolvedLat = lat;
      _resolvedLng = lng;
      final loc = await NearbyService.resolveCityLocations(lat, lng);
      _eazyCitySlug = loc.eazyCitySlug;
      _swiggyCity = loc.swiggyCity;
      return (lat: lat, lng: lng);
    }
    return null;
  }

  Future<void> _checkLinks() async {
    final settings = await _offerService.loadSettings();
    _hasEazyDinerPrime = settings.hasEazyDinerPrime;
    await _ensureLocation();
    final links = await _offerService.loadLinks(widget.restaurantId);
    unawaited(_loadVenueDetails());
    unawaited(_loadVenueMedia(links));
    unawaited(_fetchQuotes());
  }

  List<String>? _overrideCardsForSelection() {
    return switch (_selectedCard) {
      'mine' => null,
      'all' => const ['all'],
      'none' => const <String>[],
      _ => [_selectedCard],
    };
  }

  Future<void> _toggleEazyDinerPrime() async {
    HapticFeedback.mediumImpact();
    final settings = await _offerService.loadSettings();
    final newVal = !settings.hasEazyDinerPrime;
    settings.hasEazyDinerPrime = newVal;
    await _offerService.saveSettings(settings);
    if (mounted) {
      setState(() {
        _hasEazyDinerPrime = newVal;
      });
      _fetchQuotes();
    }
  }

  void _onCardSelected(String cardKey) {
    HapticFeedback.selectionClick();
    // Session-only preview selection — never mutates persisted user card settings
    setState(() {
      _selectedCard = cardKey;
    });
    _fetchQuotes();
  }

  Future<void> _fetchQuotes() async {
    final bill = double.tryParse(_billController.text) ?? 0.0;
    if (bill <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a bill amount first')),
      );
      return;
    }
    final notEligible = double.tryParse(_nonEligibleController.text) ?? 0.0;
    setState(() {
      _isLoading = true;
      _fetchError = null;
    });
    try {
      final coords = await _ensureLocation();
      final results = await _offerService.getRankedQuotes(
        restaurantId: widget.restaurantId,
        bill: bill,
        notEligible: notEligible,
        splitCount: _splitCount,
        mode: _mode,
        restaurantName: widget.restaurantName,
        lat: coords?.lat ?? _resolvedLat,
        lng: coords?.lng ?? _resolvedLng,
        locationHint: _locationHint,
        hasExactBranchCoords: _hasExactBranchCoords,
        overrideCards: _overrideCardsForSelection(),
      );
      final updatedLinks = await _offerService.loadLinks(widget.restaurantId);
      if (mounted) {
        setState(() {
          _quotes = results;
          _isLoading = false;
          _hasFetched = true;
        });
        if (!_media.hasAnyMedia) {
          _loadVenueMedia(updatedLinks, forceRefresh: false);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _fetchError = e.toString();
        });
      }
    }
  }

  Future<void> _launchPlatformFlow(Site site, {required bool isBookSeat}) async {
    HapticFeedback.lightImpact();
    final style = _styles[site]!;
    final coords = await _ensureLocation();
    final userLat = coords?.lat ?? _resolvedLat;
    final userLng = coords?.lng ?? _resolvedLng;
    final discoveryName = _parsedRestaurantQuery ?? widget.restaurantName;
    final maxKm = _hasExactBranchCoords
        ? 3.5
        : (_locationHint != null && _locationHint!.isNotEmpty ? 35.0 : 15.0);

    var links = await _offerService.loadLinks(widget.restaurantId);
    PlatformLink? targetLink;
    try {
      targetLink = links.firstWhere((l) => l.site == site);
    } catch (_) {}

    // Validate existing cached links so dead/broken/Food-Delivery links are never launched
    if (targetLink != null) {
      if (site == Site.swiggy) {
        final verified = await _offerService.verifySwiggyLink(targetLink);
        if (verified == null) {
          links = links.where((l) => l.site != Site.swiggy).toList();
          await _offerService.saveLinks(widget.restaurantId, links);
          targetLink = null;
        } else if (verified.url != targetLink.url) {
          targetLink = verified;
          links = [...links.where((l) => l.site != Site.swiggy), verified];
          await _offerService.saveLinks(widget.restaurantId, links);
        }
      } else if (site == Site.district) {
        final hasValidDistrictTarget = targetLink.url.isNotEmpty &&
            ((targetLink.fetchUrl.contains('/dining/') &&
                    !targetLink.fetchUrl.endsWith('-restaurants')) ||
                (targetLink.id != null && targetLink.id!.isNotEmpty));
        if (!hasValidDistrictTarget) {
          targetLink = null;
        }
      } else if (site == Site.eazydiner) {
        final lastSeg = targetLink.fetchUrl.split('/').last;
        if (!targetLink.fetchUrl.contains('eazydiner.com/') || !lastSeg.contains('-')) {
          targetLink = null;
        }
      } else if (site == Site.magicpin) {
        final hasValidMagicpinTarget = (targetLink.id != null && targetLink.id!.isNotEmpty) ||
            targetLink.fetchUrl.contains('/store/') ||
            targetLink.fetchUrl.contains('userId=');
        if (!hasValidMagicpinTarget) {
          targetLink = null;
        }
      }
    }

    if (targetLink == null ||
        (site == Site.magicpin && targetLink.id == null && !targetLink.fetchUrl.contains('/store/')) ||
        (site == Site.eazydiner && targetLink.url.isEmpty) ||
        (site == Site.swiggy && targetLink.id == null) ||
        (site == Site.district && targetLink.url.isEmpty)) {
      if (site == Site.magicpin) {
        final discovered = await _offerService.autoDiscoverMagicpin(
          discoveryName,
          lat: userLat,
          lng: userLng,
          locationHint: _locationHint,
          maxDistKm: maxKm,
        );
        if (discovered != null) {
          targetLink = discovered.link;
          final currentLinks = await _offerService.loadLinks(widget.restaurantId);
          await _offerService.saveLinks(widget.restaurantId, [
            ...currentLinks.where((l) => l.site != Site.magicpin),
            discovered.link,
          ]);
          final walkinPct = discovered.walkinPercent ??
              (discovered.parsedPercent != null && discovered.parsedPercent! > 0
                  ? discovered.parsedPercent
                  : null);
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.magicpin,
            walkin: walkinPct,
            booking: discovered.bookingPercent,
          );
        }
      } else if (site == Site.eazydiner) {
        final discovered = await _offerService.autoDiscoverEazyDiner(
          discoveryName,
          location: _eazyCitySlug.isNotEmpty ? _eazyCitySlug : null,
          lat: userLat,
          lng: userLng,
          locationHint: _locationHint,
          maxDistKm: maxKm,
        );
        if (discovered != null) {
          targetLink = discovered.link;
          final currentLinks = await _offerService.loadLinks(widget.restaurantId);
          await _offerService.saveLinks(widget.restaurantId, [
            ...currentLinks.where((l) => l.site != Site.eazydiner),
            discovered.link,
          ]);
          final walkinPct = discovered.walkinPercent ??
              (discovered.parsedPercent != null && discovered.parsedPercent! > 0
                  ? discovered.parsedPercent
                  : null);
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.eazydiner,
            walkin: walkinPct,
            booking: discovered.bookingPercent,
          );
        }
      } else if (site == Site.swiggy) {
        final discovered = await _offerService.autoDiscoverSwiggy(
          discoveryName,
          lat: userLat,
          lng: userLng,
          locationHint: _locationHint,
          maxDistKm: maxKm,
        );
        if (discovered != null) {
          targetLink = discovered.link;
          final currentLinks = await _offerService.loadLinks(widget.restaurantId);
          await _offerService.saveLinks(widget.restaurantId, [
            ...currentLinks.where((l) => l.site != Site.swiggy),
            discovered.link,
          ]);
          final walkinPct = discovered.walkinPercent ??
              (discovered.parsedPercent != null && discovered.parsedPercent! > 0
                  ? discovered.parsedPercent
                  : null);
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.swiggy,
            walkin: walkinPct,
            booking: discovered.bookingPercent,
          );
        }
      } else if (site == Site.district) {
        final discovered = await _offerService.autoDiscoverDistrict(
          discoveryName,
          lat: userLat,
          lng: userLng,
          locationHint: _locationHint,
          maxDistKm: maxKm,
        );
        if (discovered != null) {
          targetLink = discovered.link;
          final currentLinks = await _offerService.loadLinks(widget.restaurantId);
          await _offerService.saveLinks(widget.restaurantId, [
            ...currentLinks.where((l) => l.site != Site.district),
            discovered.link,
          ]);
          final walkinPct = discovered.walkinPercent ??
              (discovered.parsedPercent != null && discovered.parsedPercent! > 0
                  ? discovered.parsedPercent
                  : null);
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.district,
            walkin: walkinPct,
            booking: discovered.bookingPercent,
          );
        }
      }
    }

    if (targetLink == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Opening "${widget.restaurantName}" on ${style.name}...'),
            backgroundColor: style.color,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      final cleanQuery = (_parsedRestaurantQuery != null && _parsedRestaurantQuery!.isNotEmpty)
          ? _parsedRestaurantQuery!
          : widget.restaurantName;
      final q = Uri.encodeComponent(cleanQuery);
      final fallbackWebUrl = switch (site) {
        Site.swiggy => _swiggyCity.isNotEmpty
            ? 'https://www.swiggy.com/dineout/$_swiggyCity'
            : 'https://www.swiggy.com/dineout',
        Site.district => 'https://www.district.in/search?tab=dining&q=$q',
        Site.eazydiner => _eazyCitySlug.isNotEmpty
            ? 'https://www.eazydiner.com/$_eazyCitySlug/restaurants?q=$q'
            : 'https://www.eazydiner.com/search?q=$q',
        Site.magicpin => 'https://magicpin.in/search?query=$q',
      };
      if (!mounted) return;
      if (isBookSeat) {
        await AppLauncherService.openPlatformBookSeat(
          context: context,
          platformKey: style.schemeKey,
          platformName: style.name,
          webUrl: fallbackWebUrl,
          restaurantName: widget.restaurantName,
        );
      } else {
        await AppLauncherService.openPlatformPayBill(
          context: context,
          platformName: style.name,
          platformKey: style.schemeKey,
          restaurantName: widget.restaurantName,
          deepLinkUrl: site == Site.magicpin ? 'magicpin://search?query=$q' : '',
          webFallbackUrl: fallbackWebUrl,
        );
      }
      return;
    }

    String deepLink = '';
    String webFallback = '';
    final encodedQuery = Uri.encodeComponent(widget.restaurantName);
    switch (site) {
      case Site.swiggy:
        deepLink = targetLink.id != null
            ? 'swiggydiners://details/${targetLink.id}?source=sharing'
            : targetLink.fetchUrl;
        webFallback = targetLink.fetchUrl.startsWith('http')
            ? targetLink.fetchUrl
            : (targetLink.id != null
                ? 'https://www.swiggy.com/restaurants/${targetLink.id}/dineout'
                : 'https://www.swiggy.com/dineout/${_swiggyCity.isNotEmpty ? _swiggyCity : ''}');
        break;
      case Site.district:
        deepLink = (targetLink.id != null && targetLink.id!.isNotEmpty)
            ? 'edition://r/${targetLink.id}'
            : targetLink.fetchUrl;
        webFallback = (targetLink.fetchUrl.startsWith('http') &&
                targetLink.fetchUrl.contains('/dining/'))
            ? targetLink.fetchUrl
            : 'https://www.district.in/search?tab=dining&q=$encodedQuery';
        break;
      case Site.eazydiner:
        deepLink = targetLink.fetchUrl;
        webFallback = targetLink.fetchUrl;
        break;
      case Site.magicpin:
        final isNumericId =
            targetLink.id != null && RegExp(r'^\d+$').hasMatch(targetLink.id!);
        if (isBookSeat && isNumericId) {
          deepLink = 'magicpin://booking?merchantUserId=${targetLink.id}';
        } else if (targetLink.fetchUrl.startsWith('magicpin://')) {
          deepLink = targetLink.fetchUrl;
        } else if (isNumericId) {
          deepLink = 'magicpin://profilemerchant?userId=${targetLink.id}';
        } else if (targetLink.fetchUrl.startsWith('http')) {
          deepLink = targetLink.fetchUrl;
        } else {
          deepLink = 'magicpin://search?query=$encodedQuery';
        }
        webFallback = targetLink.fetchUrl.startsWith('http')
            ? targetLink.fetchUrl
            : (isNumericId
                ? 'https://magicpin.in/profilemerchant?userId=${targetLink.id}'
                : 'https://magicpin.in/search?query=$encodedQuery');
        break;
    }

    if (!mounted) return;
    if (isBookSeat) {
      await AppLauncherService.openPlatformBookSeat(
        context: context,
        platformKey: style.schemeKey,
        platformName: style.name,
        webUrl: webFallback,
        restaurantName: widget.restaurantName,
      );
    } else {
      await AppLauncherService.openPlatformPayBill(
        context: context,
        platformName: style.name,
        platformKey: style.schemeKey,
        restaurantName: widget.restaurantName,
        deepLinkUrl: deepLink,
        webFallbackUrl: webFallback,
      );
    }
  }

  Future<void> _recordDealUsed(Quote q) async {
    final style = _styles[q.site]!;
    final dealKey = '${q.site.name}_${q.mode.name}_${q.bill.round()}';
    if (_recordedDeals.contains(dealKey)) return;

    final savings = q.bill - q.payNow;
    final earnTotal = q.earnLater + q.cashbackLater;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(style.icon, color: style.color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Used ${style.name} Deal?',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Final Bill Paid: ₹${q.payNow.round()}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text('• Savings: ₹${savings.round()} vs regular bill'),
            if (q.credit > 0)
              Text('• Credits Spent: ₹${q.credit.round()} deducted from wallet'),
            if (earnTotal > 0)
              Text('• Rewards: ₹${earnTotal.round()} new credits added to wallet'),
            const SizedBox(height: 12),
            const Text(
              'Recording this will update your local wallet and save this comparison in History.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              HapticFeedback.heavyImpact();
              Navigator.pop(ctx, true);
            },
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D8F4F)),
            child: const Text('Record Deal'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    // 1. Deduct credits & add earned cashback to wallet
    final wallet = await _offerService.loadWallet();
    if (q.credit > 0) {
      wallet.spend(q.site, q.credit, DateTime.now());
    }
    if (earnTotal > 0) {
      wallet.lots.add(CreditLot(
        id: 'earn_${DateTime.now().millisecondsSinceEpoch}',
        site: q.site,
        amount: earnTotal,
        expiry: DateTime.now().add(const Duration(days: 60)),
        note: 'Earned at ${widget.restaurantName}',
      ));
    }
    await _offerService.saveWallet(wallet);

    // Sync with AccountStorageService for UI consistency
    final newBalance = wallet.available(q.site, DateTime.now());
    await AccountStorageService.updateAccountCredits(q.site.name, newBalance);

    // 2. Save comparison to History
    final dineOutQuotes = _quotes
        .where((r) => r.quote != null)
        .map((r) {
          final item = r.quote!;
          return DineOutQuote(
            id: item.site.name,
            platformName: _styles[item.site]!.name,
            offerType: _mode == Mode.booking ? OfferType.preBook : OfferType.walkIn,
            platformOfferPercent: item.offer.percent,
            platformOfferCap: item.offer.cap,
            bankName: item.bank?.title,
            bankOfferPercent: item.bank?.percent ?? 0.0,
            bankOfferCap: item.bank?.cap,
            convenienceFee: item.fee,
            cashbackValue: item.earnLater + item.cashbackLater,
          );
        })
        .toList();

    final savedComp = SavedDineOutComparison(
      id: 'deal_${DateTime.now().millisecondsSinceEpoch}',
      restaurantId: widget.restaurantId,
      restaurantJson: widget.restaurant?.toJson(),
      restaurantName: widget.restaurantName,
      totalBill: q.bill,
      notEligibleAmount: q.notEligible,
      splitCount: _splitCount,
      createdAt: DateTime.now(),
      quotes: dineOutQuotes,
    );
    await _historyService.saveDineOutComparison(savedComp);

    final lifetime = await _historyService.getLifetimeSavings();
    if (mounted) {
      setState(() => _recordedDeals.add(dealKey));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('🎉 Deal recorded! ₹${savings.round()} saved today! (Lifetime: ₹${lifetime.totalSaved.round()})'),
          backgroundColor: const Color(0xFF0D8F4F),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _openVenuePhotosOrMenu({bool preferMenu = false}) async {
    HapticFeedback.lightImpact();
    final imgs = preferMenu
        ? (_media.menuPhotos.isNotEmpty ? _media.menuPhotos : _media.venuePhotos)
        : (_media.venuePhotos.isNotEmpty ? _media.venuePhotos : _media.menuPhotos);
    if (imgs.isNotEmpty) {
      final isMenuShowing = preferMenu && _media.menuPhotos.isNotEmpty;
      await PhotoGalleryViewer.open(
        context,
        imageUrls: imgs,
        title: widget.restaurantName,
        subtitle: isMenuShowing ? 'Menu Cards' : 'Restaurant Photos',
      );
      return;
    }
    await _openVenueMaps(suffix: preferMenu ? 'menu photos' : 'photos');
  }

  Widget _buildVenueOverviewStrip(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rest = widget.restaurant;
    final subtitleParts = [
      if (rest != null && rest.cuisine.isNotEmpty) rest.cuisine,
      if ((widget.restaurantArea ?? '').trim().isNotEmpty && widget.restaurantArea != 'Nearby')
        widget.restaurantArea!.trim(),
      if ((widget.restaurantCity ?? '').trim().isNotEmpty) widget.restaurantCity!.trim(),
    ];

    final hasPhotos = _media.venuePhotos.isNotEmpty;
    final hasMenus = _media.menuPhotos.isNotEmpty;
    final effectiveOpenNow = _venueDetails?.openNow ?? rest?.isOpenNow;
    final effectivePhone = _effectivePhone;
    final mergedHighlights = <String>{
      ..._media.highlights,
      ...?_venueDetails?.attributes,
    }.take(5).toList();
    final addressLine = (_venueDetails?.formattedAddress?.trim().isNotEmpty == true)
        ? _venueDetails!.formattedAddress!.trim()
        : (subtitleParts.isNotEmpty ? subtitleParts.join(' • ') : 'Dining & Reservations');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.06),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        addressLine,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white70 : Colors.black54,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (rest != null && rest.aliases.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Also listed as ${rest.aliases.join(', ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF0D8F4F),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (effectiveOpenNow != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: effectiveOpenNow
                          ? const Color(0xFF0D8F4F).withValues(alpha: 0.14)
                          : Colors.redAccent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      effectiveOpenNow ? '🟢 Open Now' : '🔴 Closed',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: effectiveOpenNow ? const Color(0xFF0D8F4F) : Colors.redAccent,
                      ),
                    ),
                  ),
                ],
                if (rest != null && rest.priceForTwo > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '₹${rest.priceForTwo.toInt()} for 2',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
                if (rest != null && rest.rating > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D8F4F),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          rest.rating.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 2),
                        const Icon(Icons.star_rounded, size: 11, color: Colors.white),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (mergedHighlights.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: mergedHighlights.map((hl) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : Colors.black.withValues(alpha: 0.045),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      hl,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildVenueActionPill(
                  icon: Icons.directions_rounded,
                  label: 'Directions',
                  color: const Color(0xFF0D8F4F),
                  onTap: _openVenueDirections,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _buildVenueActionPill(
                  icon: Icons.call_rounded,
                  label: effectivePhone != null ? 'Call • $effectivePhone' : 'Call',
                  color: const Color(0xFF0891B2),
                  onTap: _callRestaurant,
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _buildVenueActionPill(
                  icon: Icons.restaurant_menu_rounded,
                  label: hasMenus ? 'Menu (${_media.menuPhotos.length})' : 'Menu & Photos',
                  color: const Color(0xFFFC8019),
                  onTap: () => _openVenuePhotosOrMenu(preferMenu: true),
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _buildVenueActionPill(
                  icon: Icons.photo_library_outlined,
                  label: hasPhotos ? 'Gallery (${_media.venuePhotos.length})' : 'Photos',
                  color: const Color(0xFF8A2BE2),
                  onTap: () => _openVenuePhotosOrMenu(preferMenu: false),
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _buildVenueActionPill(
                  icon: Icons.reviews_outlined,
                  label: 'Reviews',
                  color: const Color(0xFFF59E0B),
                  onTap: () => _openVenueMaps(suffix: 'reviews'),
                  isDark: isDark,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVenueMediaGallery(BuildContext context) {
    final hasPhotos = _media.venuePhotos.isNotEmpty;
    final hasMenus = _media.menuPhotos.isNotEmpty;
    if (!hasPhotos && !hasMenus) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeGallery = (_showMenuPhotosTab && hasMenus)
        ? _media.menuPhotos
        : (hasPhotos ? _media.venuePhotos : _media.menuPhotos);
    final isShowingMenu = (_showMenuPhotosTab && hasMenus) || !hasPhotos;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A2229) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.collections_outlined, size: 16, color: Color(0xFF0D8F4F)),
              const SizedBox(width: 6),
              const Text(
                'Photos & Menu',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              if (hasPhotos && hasMenus) ...[
                ChoiceChip(
                  label: Text('Photos (${_media.venuePhotos.length})', style: const TextStyle(fontSize: 11)),
                  selected: !_showMenuPhotosTab,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                  onSelected: (_) => setState(() => _showMenuPhotosTab = false),
                ),
                const SizedBox(width: 6),
                ChoiceChip(
                  label: Text('Menu (${_media.menuPhotos.length})', style: const TextStyle(fontSize: 11)),
                  selected: _showMenuPhotosTab,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.18),
                  onSelected: (_) => setState(() => _showMenuPhotosTab = true),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 114,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: activeGallery.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                return GestureDetector(
                  onTap: () => PhotoGalleryViewer.open(
                    context,
                    imageUrls: activeGallery,
                    initialIndex: i,
                    title: widget.restaurantName,
                    subtitle: isShowingMenu ? 'Menu Cards' : 'Photos',
                  ),
                  child: Stack(
                    children: [
                      RestaurantImageBox(
                        imageUrl: activeGallery[i],
                        emoji: widget.restaurantEmoji,
                        accentColor: const Color(0xFF0D8F4F),
                        width: isShowingMenu ? 92 : 154,
                        height: 114,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.zoom_out_map_rounded, size: 12, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVenueActionPill({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.16 : 0.09),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Text(widget.restaurantEmoji, style: const TextStyle(fontSize: 22)),
            const SizedBox(width: 8),
            Expanded(child: Text(widget.restaurantName, overflow: TextOverflow.ellipsis)),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              _isSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: _isSaved ? const Color(0xFFE23744) : null,
            ),
            tooltip: _isSaved ? 'Saved Restaurant' : 'Save Restaurant',
            onPressed: _toggleSaved,
          ),
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Share Restaurant',
            onPressed: _shareBestDeal,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildVenueOverviewStrip(context),
          CompareBillControls(
            mode: _mode,
            onModeChanged: (newMode) {
              setState(() {
                _mode = newMode;
                _hasFetched = false;
              });
              _fetchQuotes();
            },
            billController: _billController,
            nonEligibleController: _nonEligibleController,
            splitCount: _splitCount,
            onSplitChanged: (count) {
              setState(() => _splitCount = count);
              _fetchQuotes();
            },
            showSplitAndExcluded: _showSplitAndExcluded,
            onToggleSplitAndExcluded: () {
              setState(() => _showSplitAndExcluded = !_showSplitAndExcluded);
            },
            isLoading: _isLoading,
            onCompare: _fetchQuotes,
            onInputsChanged: () => setState(() => _hasFetched = false),
            selectedCard: _selectedCard,
            onCardSelected: _onCardSelected,
          ),
          const Divider(height: 1),

          // Main Comparison List
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: Color(0xFF0D8F4F)),
            const SizedBox(height: 16),
            Text(
              'Finding live offers for "${widget.restaurantName}"...',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 6),
            const Text(
              'Checking District, Swiggy Dineout, EazyDiner & Magicpin...',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      );
    }

    if (_fetchError != null) {
      final isHttp404 = _fetchError!.contains('404') || _fetchError!.contains('HTTP');
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(isHttp404 ? Icons.link_off : Icons.error_outline, size: 48, color: Colors.orange),
              const SizedBox(height: 12),
              Text(
                isHttp404 ? 'Restaurant page not found' : 'Something went wrong',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              const SizedBox(height: 8),
              Text(
                isHttp404
                    ? 'Could not load live restaurant page automatically. Tap Retry below.'
                    : _fetchError!,
                style: const TextStyle(color: Colors.grey, fontSize: 13),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _fetchQuotes,
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D8F4F)),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (!_hasFetched) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.compare_arrows, size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            const Text('Enter your bill and tap Compare', style: TextStyle(color: Colors.grey)),
          ],
        ),
      );
    }

    final validQuotes = _quotes.where((q) => q.quote != null).toList();
    final failedQuotes = _quotes.where((q) => q.quote == null).toList();
    final hasAnyEstimated = validQuotes.any((q) => q.quote!.isEstimated);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildVenueMediaGallery(context),
        if (validQuotes.isNotEmpty) ...[
          _buildWinnerBanner(validQuotes.first),
          if (hasAnyEstimated) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0D8F4F).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF0D8F4F).withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.verified_outlined, size: 16, color: Color(0xFF0D8F4F)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Comparing standard rates & fees (District ₹29, Swiggy ₹25, EazyDiner ₹15, Magicpin ₹5).',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Text(
            'Ranked Comparisons (Cheapest First)',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          ...validQuotes.asMap().entries.map((e) => _buildQuoteCard(e.value.quote!, e.key == 0)),
        ],
        if (failedQuotes.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Unavailable / No Offer',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 4),
          ...failedQuotes.map(
            (q) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.block, color: Colors.grey, size: 18),
                title: Text(q.why, style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildWinnerBanner(QuoteResult winner) {
    final q = winner.quote!;
    final style = _styles[q.site]!;
    final savings = q.bill - q.payNow;
    final dealKey = '${q.site.name}_${q.mode.name}_${q.bill.round()}';
    final isUsed = _recordedDeals.contains(dealKey);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF0D8F4F),
            const Color(0xFF0D8F4F).withValues(alpha: 0.8),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0D8F4F).withValues(alpha: 0.3),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(style.icon, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${style.name} Wins!',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '🏆 CHEAPEST',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '₹${q.payNow.round()}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  q.fee > 0 ? 'you pay (incl. ₹${q.fee.round()} fee)' : 'you pay',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 13,
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Save ₹${savings.round()}',
                  style: const TextStyle(
                    color: Color(0xFF0D8F4F),
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          if (q.notEligible > 0) ...[
            const SizedBox(height: 4),
            Text(
              'Eligible base ₹${q.eligibleBill.round()} (excl. ₹${q.notEligible.round()} non-eligible)',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 11.5),
            ),
          ],
          if (q.splitCount > 1) ...[
            const SizedBox(height: 4),
            Text(
              '₹${q.perPersonPay.round()} per person (split ÷${q.splitCount})',
              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ],
          if (q.earnLater > 0 || q.cashbackLater > 0) ...[
            const SizedBox(height: 8),
            Text(
              _earnLabel(q),
              style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          const Divider(color: Colors.white24, height: 1),
          const SizedBox(height: 12),

          // Actions: Separate Book Seat (In-App WebView) and Pay Bill (WebView / Native App)
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => _launchPlatformFlow(q.site, isBookSeat: true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF0D8F4F),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.event_seat_rounded, size: 15),
                  label: const Text('Book Seat', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => _launchPlatformFlow(q.site, isBookSeat: false),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.18),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    side: const BorderSide(color: Colors.white70),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: Icon(
                    PlatformSessionService.configFor(q.site.name)?.supportsWebPayBill == true
                        ? Icons.payments_outlined
                        : Icons.open_in_new,
                    size: 15,
                  ),
                  label: const Text('Pay Bill', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                onPressed: isUsed
                    ? null
                    : () {
                        HapticFeedback.mediumImpact();
                        _recordDealUsed(q);
                      },
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white70),
                ),
                icon: Icon(isUsed ? Icons.check_circle : Icons.bookmark_add_outlined, size: 18),
                tooltip: isUsed ? 'Recorded' : 'Record Used Deal',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuoteCard(Quote q, bool isWinner) {
    final style = _styles[q.site]!;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final savings = q.bill - q.payNow;
    final dealKey = '${q.site.name}_${q.mode.name}_${q.bill.round()}';
    final isUsed = _recordedDeals.contains(dealKey);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isWinner ? const Color(0xFF0D8F4F).withValues(alpha: 0.5) : style.color.withValues(alpha: 0.2),
          width: isWinner ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Card Header
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: style.color.withValues(alpha: 0.15),
                  radius: 16,
                  child: Icon(style.icon, color: style.color, size: 16),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          style.name,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: q.isEstimated
                              ? Colors.amber.withValues(alpha: 0.16)
                              : const Color(0xFF0D8F4F).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          q.isEstimated ? 'ESTIMATED' : 'LIVE',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: q.isEstimated ? Colors.orange.shade700 : const Color(0xFF0D8F4F),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (isWinner)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D8F4F).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'BEST',
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFF0D8F4F)),
                    ),
                  ),
                Text(
                  '₹${q.payNow.round()}',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: isWinner ? const Color(0xFF0D8F4F) : (isDark ? Colors.white : Colors.black87),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 10),

            // Breakdown
            _row('Original Bill', '₹${q.bill.round()}'),
            if (q.notEligible > 0) ...[
              _row('Alcohol / Excluded', '₹${q.notEligible.round()}', color: Colors.grey),
              _row('Eligible Base', '₹${q.eligibleBill.round()}'),
            ],
            _row(q.offer.title, '−₹${q.flatDisc.round()}', color: const Color(0xFF0D8F4F)),
            if (q.bankDisc > 0 && q.bank != null)
              _row(q.bank!.title, '−₹${q.bankDisc.round()}', color: Colors.blue),
            if (q.credit > 0)
              _row('Credits Applied', '−₹${q.credit.round()}', color: Colors.purple),
            if (q.fee > 0)
              _row(
                q.mode == Mode.booking
                    ? 'Booking / Cover Fee'
                    : (q.site == Site.swiggy
                        ? 'Platform Fee (₹21.18 + ₹3.82 GST)'
                        : 'Platform Convenience Fee'),
                '+₹${q.fee.toStringAsFixed(q.fee.truncateToDouble() == q.fee ? 0 : 2)}',
                color: Colors.orange,
              ),

            const Divider(height: 14),

            // Footer Pay Now
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('You Pay Now', style: TextStyle(fontWeight: FontWeight.bold)),
                    if (q.splitCount > 1)
                      Text(
                        '₹${q.perPersonPay.round()} / person (÷${q.splitCount})',
                        style: const TextStyle(fontSize: 11, color: Color(0xFF0D8F4F), fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
                Text(
                  '₹${q.payNow.round()}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            if (savings > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'You save ₹${savings.round()} vs regular bill',
                  style: const TextStyle(fontSize: 11, color: Color(0xFF0D8F4F)),
                ),
              ),
            if (q.earnLater > 0 || q.cashbackLater > 0)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  _earnLabel(q),
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),

            const SizedBox(height: 10),

            // Live Offer Status Card
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: q.offer.percent > 0
                    ? const Color(0xFF0D8F4F).withValues(alpha: 0.08)
                    : (isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.04)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: q.offer.percent > 0
                      ? const Color(0xFF0D8F4F).withValues(alpha: 0.3)
                      : (isDark ? Colors.white12 : Colors.black12),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    q.offer.percent > 0 ? Icons.verified_rounded : Icons.info_outline_rounded,
                    size: 18,
                    color: q.offer.percent > 0 ? const Color(0xFF0D8F4F) : Colors.grey,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          q.offer.percent > 0
                              ? (q.isEstimated ? '${q.offer.percent.round()}% OFF Discovered' : 'Live Platform Deal')
                              : 'No Active Platform Discount',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: q.offer.percent > 0
                                ? const Color(0xFF0D8F4F)
                                : (isDark ? Colors.white70 : Colors.black87),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          q.offer.note.isNotEmpty
                              ? q.offer.note
                              : (q.offer.percent > 0
                                  ? '${q.offer.percent.round()}% discount applied directly'
                                  : 'Regular bill payment via ${style.name} (convenience fee applies)'),
                          style: const TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                  if (q.offer.percent > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0D8F4F),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${q.offer.percent.round()}% OFF',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            if (q.site == Site.eazydiner) ...[
              const SizedBox(height: 10),
              InkWell(
                onTap: _toggleEazyDinerPrime,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: _hasEazyDinerPrime
                        ? const Color(0xFFE94B3C).withValues(alpha: 0.12)
                        : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04)),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _hasEazyDinerPrime
                          ? const Color(0xFFE94B3C).withValues(alpha: 0.6)
                          : (isDark ? Colors.white24 : Colors.grey.withValues(alpha: 0.3)),
                      width: _hasEazyDinerPrime ? 1.2 : 0.8,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: _hasEazyDinerPrime
                              ? const Color(0xFFE94B3C)
                              : Colors.grey.withValues(alpha: 0.2),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _hasEazyDinerPrime ? Icons.workspace_premium : Icons.workspace_premium_outlined,
                          color: _hasEazyDinerPrime ? Colors.white : Colors.grey,
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text(
                                  'EazyDiner Prime',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: _hasEazyDinerPrime ? const Color(0xFFE94B3C) : Colors.grey,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    _hasEazyDinerPrime ? 'ACTIVE' : 'OFF',
                                    style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _hasEazyDinerPrime
                                  ? 'Guaranteed Min 25% OFF + 2X EazyPoints applied'
                                  : 'Tap to apply Prime benefits (Min 25% OFF up to 50% + 2X points)',
                              style: TextStyle(
                                fontSize: 10,
                                color: _hasEazyDinerPrime ? const Color(0xFFE94B3C) : Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: _hasEazyDinerPrime,
                        activeTrackColor: const Color(0xFFE94B3C),
                        onChanged: (_) => _toggleEazyDinerPrime(),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: 10),

            // Card Action Buttons: Book Seat (WebView) + Pay Bill (WebView / Native App)
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: () => _launchPlatformFlow(q.site, isBookSeat: true),
                    style: FilledButton.styleFrom(
                      backgroundColor: style.color.withValues(alpha: 0.12),
                      foregroundColor: style.color,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: const Icon(Icons.event_seat_rounded, size: 14),
                    label: const Text('Book Seat', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _launchPlatformFlow(q.site, isBookSeat: false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: style.color,
                      side: BorderSide(color: style.color.withValues(alpha: 0.5)),
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: Icon(
                      PlatformSessionService.configFor(q.site.name)?.supportsWebPayBill == true
                          ? Icons.payments_outlined
                          : Icons.open_in_new,
                      size: 14,
                    ),
                    label: const Text('Pay Bill', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.outlined(
                  onPressed: isUsed ? null : () {
                    HapticFeedback.mediumImpact();
                    _recordDealUsed(q);
                  },
                  icon: Icon(isUsed ? Icons.check : Icons.bookmark_add_outlined, size: 18),
                  tooltip: isUsed ? 'Deal already recorded' : 'Record this deal in History & Wallet',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _earnLabel(Quote q) {
    final amt = (q.earnLater + q.cashbackLater).round();
    String source;
    switch (q.site) {
      case Site.swiggy:
        source = 'DineCash';
        break;
      case Site.district:
        source = 'District Credits';
        break;
      case Site.eazydiner:
        source = 'EazyPoints';
        break;
      case Site.magicpin:
        source = 'Magic Points';
        break;
    }
    if (q.cashbackLater > 0 && q.earnLater > 0) {
      return '+ ₹$amt back later ($source + Bank Cashback)';
    } else if (q.cashbackLater > 0) {
      return '+ ₹$amt back later (Bank Cashback)';
    }
    return '+ ₹$amt back later ($source)';
  }

  Widget _row(String label, String value, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(
              value,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
            ),
          ],
        ),
      );
}

class _SiteStyle {
  final String name;
  final Color color;
  final IconData icon;
  final String schemeKey;
  const _SiteStyle({
    required this.name,
    required this.color,
    required this.icon,
    required this.schemeKey,
  });
}
