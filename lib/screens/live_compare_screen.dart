import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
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
import '../services/discovery/platform_discovery_service.dart';
import '../services/google_maps_service.dart';
import '../services/history_storage_service.dart';
import '../services/nearby_service.dart';
import '../services/offer_service.dart';
import '../services/platform_session_service.dart';
import '../services/restaurant_media_service.dart';
import '../services/saved_restaurants_service.dart';
import '../services/share_receiver_service.dart';
import '../widgets/background_webview_runner.dart';
import '../widgets/compare_bill_controls.dart';
import '../widgets/compare_venue_header.dart';
import '../widgets/photo_gallery_viewer.dart';
import 'connected_accounts_screen.dart';

enum _QuoteSortMode { payNow, effective }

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
  final Mode? initialMode;
  final DateTime? initialBookingDate;
  final BookingSlot? initialBookingSlot;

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
    this.initialMode,
    this.initialBookingDate,
    this.initialBookingSlot,
  });

  static String? extractPromoCode(String text) {
    final m = RegExp(
      r'(?:use\s+)?(?:code|coupon|promo)\s*[:\-]?\s*\b([A-Z0-9]{4,16})\b',
    ).firstMatch(text);
    return m?.group(1);
  }

  @override
  State<LiveCompareScreen> createState() => _LiveCompareScreenState();
}

class _LiveCompareScreenState extends State<LiveCompareScreen> {
  final OfferService _offerService = OfferService();
  final HistoryStorageService _historyService = const HistoryStorageService();
  late final TextEditingController _billController;

  Mode _mode = Mode.walkin;
  _QuoteSortMode _sortMode = _QuoteSortMode.payNow;
  late DateTime _selectedDate;
  late BookingSlot _bookingSlot;
  List<QuoteResult> _baseQuotes = [];
  List<QuoteResult> _quotes = [];
  Settings? _cachedSettings;
  Wallet? _cachedWallet;
  Map<String, String> _verifierUrls = {};
  final Map<String, WebVenueLiveState> _webVenueStates = {};
  final Set<String> _timedOutVerifierKeys = {};
  final Map<String, int> _verifierRetryNonces = {};
  final Set<String> _savedSnapshotKeys = {};
  Set<Site> _cachedSites = {};
  Map<Site, DateTime> _siteFetchedAt = {};
  final Map<String, DateTime> _webVerifiedAt = {};
  DateTime? _lastCheckedAt;
  int _fetchSeq = 0;
  Mode? _lastVerifierMode;
  bool _isLoading = false;
  bool _hasFetched = false;
  String? _fetchError;
  final Set<String> _recordedDeals = {};
  PaymentMethodMode _paymentMethod = PaymentMethodMode.upi;
  bool _hasSavedCards = false;
  bool _hasSavedWallets = false;
  bool _isMagicpinConnected = false;
  int _guests = 2;
  bool _hasEazyDinerPrime = false;
  bool _hasSwiggyOne = false;
  bool _hasMagicPro = false;
  String? _crossModeHint;
  Mode? _crossModeTarget;
  Map<String, double> _cachedCustomDiscounts = {};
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
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final reqDate = widget.initialBookingDate;
    final normalizedReq = reqDate != null ? DateTime(reqDate.year, reqDate.month, reqDate.day) : null;
    _selectedDate = (normalizedReq != null && !normalizedReq.isBefore(today))
        ? normalizedReq
        : today;
    final reqSlot = widget.initialBookingSlot;
    _bookingSlot = (reqSlot != null && reqSlot.isEnabledOnDate(_selectedDate, now))
        ? reqSlot
        : BookingSlotInfo.defaultForTime(now);
    _mode = widget.initialMode ?? Mode.walkin;
    _billController = TextEditingController(
      text: widget.initialBill != null && widget.initialBill! > 0
          ? widget.initialBill!.toStringAsFixed(0)
          : '1500',
    );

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
    final savedCards = await AccountStorageService.loadUserBankCards();
    final savedWallets = await AccountStorageService.loadUserWallets();
    final accounts = await AccountStorageService.loadAccounts();
    _hasEazyDinerPrime = settings.hasEazyDinerPrime;
    _hasSwiggyOne = settings.hasSwiggyOne;
    _hasMagicPro = settings.hasMagicPro;
    _hasSavedCards = savedCards.isNotEmpty;
    _hasSavedWallets = savedWallets.isNotEmpty;
    _isMagicpinConnected = accounts['magicpin']?.isLoggedIn ?? false;
    _paymentMethod = (savedCards.isEmpty && settings.paymentMode == PaymentMethodMode.cards)
        ? PaymentMethodMode.upi
        : settings.paymentMode;
    await _ensureLocation();
    final links = await _offerService.loadLinks(widget.restaurantId);
    unawaited(_loadVenueDetails());
    unawaited(_loadVenueMedia(links));
    unawaited(_fetchQuotes());
  }

  Future<void> _openPaymentSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ConnectedAccountsScreen(
          onAccountsUpdated: () => unawaited(_refreshPaymentPreferences()),
        ),
      ),
    );
    await _refreshPaymentPreferences();
  }

  Future<void> _refreshPaymentPreferences() async {
    final savedCards = await AccountStorageService.loadUserBankCards();
    final savedWallets = await AccountStorageService.loadUserWallets();
    final accounts = await AccountStorageService.loadAccounts();
    if (!mounted) return;
    setState(() {
      _hasSavedCards = savedCards.isNotEmpty;
      _hasSavedWallets = savedWallets.isNotEmpty;
      _isMagicpinConnected = accounts['magicpin']?.isLoggedIn ?? false;
      if (!_hasSavedCards && _paymentMethod == PaymentMethodMode.cards) {
        _paymentMethod = PaymentMethodMode.upi;
      }
    });
    await _fetchQuotes();
  }

  Future<void> _toggleMembership(Site site) async {
    HapticFeedback.mediumImpact();
    final settings = await _offerService.loadSettings();
    if (site == Site.swiggy) {
      final newVal = !settings.hasSwiggyOne;
      settings.hasSwiggyOne = newVal;
      await _offerService.saveSettings(settings);
      if (mounted) {
        setState(() {
          _hasSwiggyOne = newVal;
          _webVenueStates.remove('swiggy');
        });
        _fetchQuotes();
      }
      return;
    }
    if (site == Site.magicpin) {
      final newVal = !settings.hasMagicPro;
      settings.hasMagicPro = newVal;
      await _offerService.saveSettings(settings);
      if (mounted) {
        setState(() {
          _hasMagicPro = newVal;
        });
        _fetchQuotes();
      }
      return;
    }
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

  Future<void> _persistPaymentMethod(PaymentMethodMode mode) async {
    try {
      final settings = await _offerService.loadSettings();
      settings.paymentMode = mode;
      await _offerService.saveSettings(settings);
    } catch (_) {}
  }

  void _onPaymentMethodChanged(PaymentMethodMode mode) {
    HapticFeedback.selectionClick();
    setState(() {
      _paymentMethod = mode;
    });
    unawaited(_persistPaymentMethod(mode));
    _fetchQuotes();
  }

  Settings _effectiveSettings(Settings base) {
    return Settings(
      hasSwiggyOne: base.hasSwiggyOne,
      hasEazyDinerPrime: base.hasEazyDinerPrime,
      hasMagicPro: base.hasMagicPro,
      cards: base.cards,
      wallets: base.wallets,
      paymentMode: _paymentMethod,
      redeemPct: base.redeemPct,
      customFees: base.customFees,
    );
  }

  String? _canonicalWebUrlForLink(PlatformLink link) {
    final raw = link.fetchUrl.trim();
    if (link.site == Site.swiggy) {
      return PlatformDiscoveryService.sanitizeSwiggyUrl(raw, link.id);
    }
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return raw;
    }
    if (link.site == Site.magicpin &&
        link.id != null &&
        RegExp(r'^\d+$').hasMatch(link.id!)) {
      return 'https://magicpin.in/profilemerchant?userId=${link.id}';
    }
    return null;
  }

  Site? _siteFromQuoteResult(QuoteResult res) {
    if (res.quote != null) return res.quote!.site;
    final lower = res.why.toLowerCase();
    for (final site in Site.values) {
      if (lower.contains(site.name) || lower.contains(site.label.toLowerCase())) {
        return site;
      }
    }
    return null;
  }


  static Set<BookingSlot> _slotsFromHint(String hint) {
    final l = hint.toLowerCase();
    final isBreakfast = RegExp(r'\b(breakfast|brunch|morning|[789]\s*am|10\s*am|11\s*am)\b').hasMatch(l);
    final isLunch = RegExp(r'\b(lunch|afternoon|12\s*pm|1\s*pm|2\s*pm|3\s*pm|4\s*pm)\b').hasMatch(l);
    final isDinner = RegExp(r'\b(dinner|evening|night|7\s*pm|8\s*pm|9\s*pm|10\s*pm|11\s*pm)\b').hasMatch(l);
    final out = <BookingSlot>{};
    if (isBreakfast) out.add(BookingSlot.breakfast);
    if (isLunch) out.add(BookingSlot.lunch);
    if (isDinner) out.add(BookingSlot.dinner);
    return out.isEmpty ? const {BookingSlot.all} : out;
  }

  List<BankOffer> _parseWebBankOffers(Site site, List<String> lines) {
    final out = <BankOffer>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final pctMatch = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(line);
      final flatMatch = RegExp(
        r'(?:flat|save|off)\s*₹\s*([\d,]+)',
        caseSensitive: false,
      ).firstMatch(line);
      final capMatch = RegExp(
        r'(?:up\s*to|max(?:imum)?)\s*₹\s*([\d,]+)',
        caseSensitive: false,
      ).firstMatch(line);
      final minMatch = RegExp(
            r'(?:min(?:imum)?(?:\s*bill|\s*order)?|above)\s*₹\s*([\d,]+)',
            caseSensitive: false,
          ).firstMatch(line) ??
          RegExp(r'₹\s*([\d,]+)\s*(?:\+|or more)', caseSensitive: false).firstMatch(line);
      final pct = pctMatch != null ? double.tryParse(pctMatch.group(1)!) ?? 0.0 : 0.0;
      final flat = pct == 0 && flatMatch != null
          ? double.tryParse(flatMatch.group(1)!.replaceAll(',', '')) ?? 0.0
          : 0.0;
      if (pct <= 0 && flat <= 0) continue;
      final cap = capMatch != null
          ? double.tryParse(capMatch.group(1)!.replaceAll(',', ''))
          : null;
      final minStr = minMatch?.group(1);
      final minBill = minStr != null ? double.tryParse(minStr.replaceAll(',', '')) ?? 0.0 : 0.0;
      out.add(BankOffer(
        site: site,
        title: line.length > 48 ? '${line.substring(0, 45)}...' : line,
        percent: pct,
        flat: flat,
        cap: cap,
        minBill: minBill,
        cashback: line.toLowerCase().contains('cashback'),
        matchText: line.toLowerCase(),
        couponCode: LiveCompareScreen.extractPromoCode(line),
        kind: BankOffer.inferPaymentKind(line),
      ));
    }
    return out;
  }

  List<BankOffer> _parseStructuredWebOffers(
    Site site,
    List<Map<String, dynamic>> rawList,
  ) {
    final out = <BankOffer>[];
    for (final m in rawList) {
      final title = (m['title'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      final pct = (m['percent'] as num?)?.toDouble() ?? 0.0;
      final flat = (m['flat'] as num?)?.toDouble() ?? 0.0;
      if (pct <= 0 && flat <= 0) continue;
      final cap = (m['cap'] as num?)?.toDouble();
      final minBill = (m['minBill'] as num?)?.toDouble() ?? 0.0;
      final cashback = m['cashback'] == true;
      final code = m['couponCode']?.toString().trim();
      final matchText = (m['matchText'] ?? title).toString().toLowerCase();
      final methods = (m['methods'] as List?)?.map((e) => '$e').toList();
      out.add(BankOffer(
        site: site,
        title: title.length > 56 ? '${title.substring(0, 53)}...' : title,
        percent: pct,
        flat: flat,
        cap: cap,
        minBill: minBill,
        cashback: cashback,
        matchText: matchText,
        couponCode: (code != null && code.isNotEmpty) ? code : LiveCompareScreen.extractPromoCode(title),
        kind: BankOffer.inferPaymentKind('$title $matchText', methods: methods),
      ));
    }
    return out;
  }

  Map<String, String> _resolveVerifierUrls(List<PlatformLink> links) {
    final urls = <String, String>{};
    final webMode = _mode == Mode.booking ? PlatformWebMode.bookSeat : PlatformWebMode.payBill;
    for (final link in links) {
      final baseUrl = _canonicalWebUrlForLink(link);
      if (baseUrl != null) {
        final key = _styles[link.site]!.schemeKey;
        urls[key] = PlatformSessionService.resolveWebUrl(
          platformKey: key,
          mode: webMode,
          restaurantWebUrl: baseUrl,
        );
      }
    }
    return urls;
  }

  QuoteResult _applyWebStateToResult(
    QuoteResult baseResult,
    Site? site,
    double bill,
    Settings settings,
    Wallet wallet,
  ) {
    if (site == null) return baseResult;
    final style = _styles[site]!;
    final web = _webVenueStates[style.schemeKey];
    final baseQuote = baseResult.quote;

    if (web == null || !web.loaded) {
      if (baseQuote == null) return baseResult;
      final awaitingWeb = _verifierUrls.containsKey(style.schemeKey);
      return QuoteResult(
        Quote(
          site: baseQuote.site,
          mode: baseQuote.mode,
          bill: baseQuote.bill,
          notEligible: baseQuote.notEligible,
          eligibleBill: baseQuote.eligibleBill,
          splitCount: 1,
          offer: baseQuote.offer,
          flatDisc: baseQuote.flatDisc,
          bank: baseQuote.bank,
          bankDisc: baseQuote.bankDisc,
          cashbackOffer: baseQuote.cashbackOffer,
          cashbackLater: baseQuote.cashbackLater,
          earnLater: baseQuote.earnLater,
          credit: 0.0,
          fee: baseQuote.fee,
          coverCharge: baseQuote.coverCharge,
          payNow: baseQuote.payNow + baseQuote.credit,
          isEstimated: awaitingWeb || baseQuote.isEstimated,
        ),
        '',
      );
    }

    final closedOrNotFound = (web.unavailableReason ?? '').contains('Not available') ||
        (web.unavailableReason ?? '').contains('Temporarily closed');
    if (closedOrNotFound) {
      return QuoteResult(null, '${style.name}: ${web.unavailableReason!}');
    }

    final noBaseDiscount = baseQuote == null || baseQuote.offer.percent <= 0 || baseQuote.isEstimated;
    if (web.isUnavailable && (site == Site.district || noBaseDiscount)) {
      return QuoteResult(
        null,
        '${style.name}: ${web.unavailableReason ?? 'Pay Bill & Table Booking inactive right now'}',
      );
    }

    if (_mode == Mode.walkin && !web.hasPayBill && (web.hasBookSeat || site == Site.district || noBaseDiscount)) {
      return QuoteResult(
        null,
        web.hasBookSeat
            ? '${style.name}: Pay Bill unavailable (switch to Pre-book)'
            : '${style.name}: Pay Bill unavailable right now',
      );
    }
    if (_mode == Mode.booking && !web.hasBookSeat && (web.hasPayBill || site == Site.district || noBaseDiscount)) {
      return QuoteResult(
        null,
        web.hasPayBill
            ? '${style.name}: Book Seats unavailable (switch to Walk-in)'
            : '${style.name}: Book Seats unavailable right now',
      );
    }

    if (_mode == Mode.booking &&
        web.availableSlots.isNotEmpty &&
        _bookingSlot != BookingSlot.all &&
        !web.availableSlots.contains(_bookingSlot.name)) {
      return QuoteResult(
        null,
        '${style.name}: No ${_bookingSlot.label} slots on ${DateFormat('d MMM').format(_selectedDate)}',
      );
    }

    // Strict mode separation: never leak Pre-book % into Walk-in Pay Bill,
    // and treat live WebView % (including 0%) as authoritative over SSR teasers.
    final livePct = _mode == Mode.booking ? web.bookingPercent : web.walkinPercent;
    final mismatchedModeOnly = (_mode == Mode.walkin && web.walkinPercent == null && web.bookingPercent != null) ||
        (_mode == Mode.booking && web.bookingPercent == null && web.walkinPercent != null);
    final structuredWeb = _parseStructuredWebOffers(site, web.structuredBankOffers);
    final webBank = structuredWeb.isNotEmpty
        ? structuredWeb
        : _parseWebBankOffers(site, web.bankOfferTexts);
    final basePctForMode = (baseQuote != null && baseQuote.mode == _mode && !mismatchedModeOnly)
        ? baseQuote.offer.percent
        : 0.0;
    final effectivePct = livePct ?? basePctForMode;
    final checkoutFee = (!(_mode == Mode.booking) && web.retrievedFromPaymentPage && web.exactFeeAmount != null)
        ? web.exactFeeAmount
        : web.convenienceFee;
    final baseFee = checkoutFee ?? baseQuote?.fee ?? settings.convenienceFee(site, _mode);

    final offerTitle = effectivePct > 0
        ? '${effectivePct.round()}% OFF (${_mode == Mode.booking ? 'Pre-book' : 'Pay Bill'} Live)'
        : (web.cashbackPercent != null && web.cashbackPercent! > 0
            ? '${web.cashbackPercent!.round()}% Cashback Later (${_mode == Mode.booking ? 'Pre-book' : 'Pay Bill'})'
            : ((baseQuote != null && baseQuote.offer.flat > 0 && baseQuote.offer.percent <= 0)
                ? baseQuote.offer.title
                : (_mode == Mode.booking
                    ? 'No instant discount (Pre-book Live)'
                    : 'No instant discount (Pay Bill Live)')));

    final adjustedSettings = checkoutFee != null
        ? Settings(
            hasSwiggyOne: settings.hasSwiggyOne,
            hasEazyDinerPrime: settings.hasEazyDinerPrime,
            hasMagicPro: settings.hasMagicPro,
            cards: settings.cards,
            wallets: settings.wallets,
            paymentMode: settings.paymentMode,
            redeemPct: settings.redeemPct,
            customFees: {
              ...?settings.customFees,
              site: checkoutFee,
            },
          )
        : settings;

    final resolvedPrimeEligible = web.primeEligible ?? (baseQuote?.offer.primeEligible ?? false);
    final resolvedFeeAdjusted = web.feeAdjustedAgainstBill ?? (baseQuote?.offer.feeAdjustedAgainstBill ?? false);
    final resolvedFeePerGuest = web.feePerGuest ?? (baseQuote?.offer.feePerGuest ?? false);
    final liveCap = _mode == Mode.booking ? web.bookingCap : web.walkinCap;
    final liveMinBill = _mode == Mode.booking ? web.bookingMinBill : web.walkinMinBill;
    final resolvedOfferFee = (_mode == Mode.booking && web.coverCharge != null && web.coverCharge! > 0)
        ? web.coverCharge!
        : baseFee;

    final mergedOffers = <Offer>[
      if (_mode == Mode.booking && web.bookingSlotHints.isNotEmpty)
        for (final hint in web.bookingSlotHints)
          () {
            final pm = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(hint);
            final hpct = pm != null ? (double.tryParse(pm.group(1)!) ?? effectivePct) : effectivePct;
            final slots = _slotsFromHint(hint);
            return Offer(
              site: site,
              mode: Mode.booking,
              title: '${hpct.round()}% OFF (${slots.first.shortLabel} Booking)',
              percent: hpct,
              cap: liveCap ?? (effectivePct == (baseQuote?.offer.percent ?? -1) ? baseQuote?.offer.cap : null),
              minBill: liveMinBill ?? (baseQuote?.offer.minBill ?? 0.0),
              fee: resolvedOfferFee,
              feeAdjustedAgainstBill: resolvedFeeAdjusted,
              feePerGuest: resolvedFeePerGuest,
              primeEligible: resolvedPrimeEligible,
              slots: slots,
              note: hint,
            );
          }(),
      Offer(
        site: site,
        mode: _mode,
        title: offerTitle,
        percent: effectivePct,
        flat: effectivePct == (baseQuote?.offer.percent ?? -1) ? (baseQuote?.offer.flat ?? 0.0) : 0.0,
        cap: liveCap ?? (effectivePct == (baseQuote?.offer.percent ?? -1) ? baseQuote?.offer.cap : null),
        minBill: liveMinBill ?? (baseQuote?.offer.minBill ?? 0.0),
        fee: resolvedOfferFee,
        feeAdjustedAgainstBill: resolvedFeeAdjusted,
        feePerGuest: resolvedFeePerGuest,
        primeEligible: resolvedPrimeEligible,
        note: 'Verified directly from ${style.name} WebView',
      ),
    ];

    final existingBankTitles = webBank.map((b) => b.title.toLowerCase()).toSet();
    final mergedBanks = <BankOffer>[
      ...webBank,
      if (structuredWeb.isEmpty) ...[
        if (baseQuote?.bank != null &&
            !existingBankTitles.contains(baseQuote!.bank!.title.toLowerCase()))
          baseQuote.bank!,
        if (baseQuote?.cashbackOffer != null &&
            !existingBankTitles.contains(baseQuote!.cashbackOffer!.title.toLowerCase()))
          baseQuote.cashbackOffer!,
      ],
    ];

    final fallbackEarnPct = (baseQuote != null && baseQuote.payNow > 0 && baseQuote.earnLater > 0)
        ? ((baseQuote.earnLater / math.max(1.0, baseQuote.bill - baseQuote.flatDisc - baseQuote.bankDisc)) * 100)
        : 0.0;
    final page = PageOffers(
      site: site,
      name: widget.restaurantName,
      offers: mergedOffers,
      bank: mergedBanks,
      earnPercent: web.cashbackPercent ?? fallbackEarnPct,
      primeEligible: resolvedPrimeEligible,
    );

    final isPaymentUnavailable = _mode == Mode.walkin && web.paymentPageUnavailable;
    final res = quoteFor(
      page: page,
      mode: _mode,
      bill: bill,
      notEligible: 0.0,
      splitCount: 1,
      guests: _guests,
      settings: adjustedSettings,
      wallet: wallet,
      bookingSlot: _bookingSlot,
      now: _selectedDate,
      isEstimated: isPaymentUnavailable,
      creditsApplicable: web.creditsAllowed,
      maxRedeemableCredits: web.maxRedeemableCredits,
      maxRedeemPercent: web.maxCreditPercent,
      feeOverride: _mode == Mode.booking ? (web.convenienceFee ?? 0.0) : checkoutFee,
      capMagicPayByBalance: _isMagicpinConnected,
    );
    final q = res.quote;
    if (q != null &&
        _mode == Mode.walkin &&
        web.retrievedFromPaymentPage &&
        web.exactPayableTotal != null &&
        web.exactPayableTotal! >= bill * 0.2 &&
        web.exactPayableTotal! <= bill * 1.15 &&
        q.bankDisc == 0 &&
        q.credit == 0) {
      return QuoteResult(
        Quote(
          site: q.site,
          mode: q.mode,
          bill: q.bill,
          notEligible: 0.0,
          eligibleBill: q.eligibleBill,
          splitCount: 1,
          offer: q.offer,
          flatDisc: web.exactDiscountAmount ?? q.flatDisc,
          bank: q.bank,
          bankDisc: 0.0,
          cashbackOffer: q.cashbackOffer,
          cashbackLater: q.cashbackLater,
          earnLater: q.earnLater,
          credit: 0.0,
          fee: web.exactFeeAmount ?? q.fee,
          coverCharge: q.coverCharge,
          payNow: web.exactPayableTotal!,
          isEstimated: false,
        ),
        res.why,
      );
    }
    return res;
  }

  double _sortMetric(Quote q) =>
      _sortMode == _QuoteSortMode.effective ? q.effectiveCost : q.payNow;

  void _recomputeEffectiveQuotes() {
    final bill = double.tryParse(_billController.text) ?? 0.0;
    final settings = _cachedSettings;
    final wallet = _cachedWallet;
    if (bill <= 0 || settings == null || wallet == null) {
      _quotes = _baseQuotes;
      return;
    }

    final updated = _baseQuotes
        .map((r) => _applyWebStateToResult(r, _siteFromQuoteResult(r), bill, settings, wallet))
        .toList();

    updated.sort((a, b) {
      if (a.quote != null && b.quote != null) {
        final cmp = _sortMetric(a.quote!).compareTo(_sortMetric(b.quote!));
        if (cmp != 0) return cmp;
        return a.quote!.payNow.compareTo(b.quote!.payNow);
      }
      if (a.quote != null) return -1;
      if (b.quote != null) return 1;
      return 0;
    });
    _quotes = updated;
    _recomputeCrossModeHint(bill, settings, wallet);
  }

  void _recomputeCrossModeHint(double bill, Settings settings, Wallet wallet) {
    final currentWinner = _quotes.where((r) => r.quote != null).map((r) => r.quote!).firstOrNull;
    if (currentWinner == null || bill <= 0) {
      _crossModeHint = null;
      _crossModeTarget = null;
      return;
    }
    final oppMode = _mode == Mode.walkin ? Mode.booking : Mode.walkin;
    Quote? bestOpp;
    for (final site in Site.values) {
      final web = _webVenueStates[site.name];
      double? oppPct;
      if (web != null && web.loaded) {
        oppPct = oppMode == Mode.booking ? web.bookingPercent : web.walkinPercent;
      }
      final discKey = '${site.name}_${oppMode == Mode.booking ? 'booking' : 'walkin'}';
      oppPct ??= _cachedCustomDiscounts[discKey];
      if (oppPct == null || oppPct <= 0) continue;
      final oppCap = web != null && web.loaded
          ? (oppMode == Mode.booking ? web.bookingCap : web.walkinCap)
          : null;
      final oppMin = web != null && web.loaded
          ? (oppMode == Mode.booking ? web.bookingMinBill : web.walkinMinBill)
          : null;
      final oppPage = PageOffers(
        site: site,
        name: widget.restaurantName,
        offers: [
          Offer(
            site: site,
            mode: oppMode,
            title: '${oppPct.round()}% OFF',
            percent: oppPct,
            cap: oppCap,
            minBill: oppMin ?? 0.0,
            fee: oppMode == Mode.booking ? 0.0 : settings.convenienceFee(site, oppMode),
            primeEligible: web?.primeEligible ?? false,
          ),
        ],
        bank: const [],
        primeEligible: web?.primeEligible ?? false,
      );
      final q = quoteFor(
        page: oppPage,
        mode: oppMode,
        bill: bill,
        notEligible: 0.0,
        splitCount: 1,
        guests: _guests,
        settings: settings,
        wallet: wallet,
        now: _selectedDate,
        capMagicPayByBalance: _isMagicpinConnected,
      ).quote;
      if (q != null && (bestOpp == null || _sortMetric(q) < _sortMetric(bestOpp))) {
        bestOpp = q;
      }
    }
    if (bestOpp != null && (_sortMetric(currentWinner) - _sortMetric(bestOpp)) >= 25.0) {
      final diff = (_sortMetric(currentWinner) - _sortMetric(bestOpp)).round();
      final modeLabel = oppMode == Mode.booking ? 'Pre-book' : 'Walk-in';
      _crossModeTarget = oppMode;
      _crossModeHint = '$modeLabel saves ₹$diff more here (${_styles[bestOpp.site]!.name})';
    } else {
      _crossModeHint = null;
      _crossModeTarget = null;
    }
  }

  void _onDateChanged(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    final now = DateTime.now();
    setState(() {
      _selectedDate = normalized;
      if (!_bookingSlot.isEnabledOnDate(normalized, now)) {
        _bookingSlot = BookingSlotInfo.defaultForTime(now);
      }
      if (_mode == Mode.booking) {
        _webVenueStates.clear();
        _timedOutVerifierKeys.clear();
      }
      _hasFetched = false;
    });
    _fetchQuotes();
  }

  void _onVenueVerified(String platformKey, WebVenueLiveState state) {
    if (!mounted) return;
    _timedOutVerifierKeys.remove(platformKey);
    _webVenueStates[platformKey] = state;
    final now = DateTime.now();
    _webVerifiedAt[platformKey] = now;
    _lastCheckedAt = now;
    final site = Site.values.cast<Site?>().firstWhere(
          (s) => s?.name == platformKey,
          orElse: () => null,
        );
    if (site != null && (state.walkinPercent != null || state.bookingPercent != null)) {
      unawaited(_offerService.saveCustomPlatformOffers(
        widget.restaurantId,
        site,
        walkin: state.walkinPercent,
        booking: state.bookingPercent,
      ));
    }
    setState(_recomputeEffectiveQuotes);
  }

  void _onVenueTimedOut(String platformKey) {
    if (!mounted) return;
    setState(() => _timedOutVerifierKeys.add(platformKey));
  }

  void _retryPlatformVerification(String platformKey) {
    HapticFeedback.lightImpact();
    setState(() {
      _timedOutVerifierKeys.remove(platformKey);
      _webVenueStates.remove(platformKey);
      _verifierRetryNonces[platformKey] = (_verifierRetryNonces[platformKey] ?? 0) + 1;
      _recomputeEffectiveQuotes();
    });
  }

  Future<void> _fetchQuotes({bool forceRefresh = false}) async {
    final bill = double.tryParse(_billController.text) ?? 0.0;
    if (bill <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a bill amount first')),
      );
      return;
    }
    final seq = ++_fetchSeq;
    setState(() {
      _isLoading = true;
      _fetchError = null;
    });
    try {
      final coords = await _ensureLocation();
      final bundle = await _offerService.getRankedQuotesBundle(
        restaurantId: widget.restaurantId,
        bill: bill,
        notEligible: 0.0,
        splitCount: 1,
        guests: _guests,
        mode: _mode,
        forceRefresh: forceRefresh,
        restaurantName: widget.restaurantName,
        lat: coords?.lat ?? _resolvedLat,
        lng: coords?.lng ?? _resolvedLng,
        locationHint: _locationHint,
        hasExactBranchCoords: _hasExactBranchCoords,
        paymentMode: _paymentMethod,
        bookingSlot: _bookingSlot,
        targetDate: _selectedDate,
      );
      if (!mounted || seq != _fetchSeq) return;
      final effectiveSettings = _effectiveSettings(bundle.settings);
      final urls = _resolveVerifierUrls(bundle.links);
      if (mounted) {
        setState(() {
          if (_lastVerifierMode != _mode) {
            for (final e in urls.entries) {
              if (_verifierUrls[e.key] != e.value) {
                _webVenueStates.remove(e.key);
                _webVerifiedAt.remove(e.key);
              }
            }
            _timedOutVerifierKeys.clear();
            _lastVerifierMode = _mode;
          }
          _cachedSettings = effectiveSettings;
          _cachedWallet = bundle.wallet;
          _cachedCustomDiscounts = bundle.customDiscounts;
          _cachedSites = bundle.cachedSites;
          _siteFetchedAt = bundle.fetchedAtBySite;
          _lastCheckedAt = DateTime.now();
          _baseQuotes = bundle.quotes;
          _verifierUrls = urls;
          _recomputeEffectiveQuotes();
          _isLoading = false;
          _hasFetched = true;
        });
        if (!_media.hasAnyMedia) {
          _loadVenueMedia(bundle.links, forceRefresh: false);
        }
      }
    } catch (e) {
      if (mounted && seq == _fetchSeq) {
        setState(() {
          _isLoading = false;
          _fetchError = e.toString();
        });
      }
    }
  }

  Future<void> _showAddLinkDialog(Site site) async {
    final style = _styles[site]!;
    final savedLink = await showDialog<PlatformLink>(
      context: context,
      builder: (_) => _AddLinkDialog(
        restaurantId: widget.restaurantId,
        site: site,
        platformName: style.name,
        offerService: _offerService,
      ),
    );
    if (savedLink == null || !mounted) return;
    setState(() {
      final key = style.schemeKey;
      _webVenueStates.remove(key);
      _webVerifiedAt.remove(key);
      _timedOutVerifierKeys.remove(key);
      _verifierRetryNonces[key] = (_verifierRetryNonces[key] ?? 0) + 1;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Saved ${style.name} link — refreshing offers...',
            style: const TextStyle(color: Colors.white),
          ),
          backgroundColor: const Color(0xFF0D8F4F),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    unawaited(_fetchQuotes(forceRefresh: true));
  }

  Future<void> _launchPlatformFlow(
    Site site, {
    required bool isBookSeat,
    bool forceWebView = false,
  }) async {
    HapticFeedback.lightImpact();
    final style = _styles[site]!;
    final activeQuote = _quotes
        .where((r) => r.quote != null && r.quote!.site == site)
        .map((r) => r.quote!)
        .firstOrNull;
    final promoCode = activeQuote?.bank?.couponCode ?? activeQuote?.cashbackOffer?.couponCode;
    if (promoCode != null && promoCode.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: promoCode));
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Copied promo code $promoCode — paste at ${style.name} checkout'),
              duration: const Duration(seconds: 3),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    }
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
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.magicpin,
            walkin: discovered.walkinPercent,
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
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.eazydiner,
            walkin: discovered.walkinPercent,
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
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.swiggy,
            walkin: discovered.walkinPercent,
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
          await _offerService.saveCustomPlatformOffers(
            widget.restaurantId,
            Site.district,
            walkin: discovered.walkinPercent,
            booking: discovered.bookingPercent,
          );
        }
      }
    }

    final beforeAccount = (await AccountStorageService.loadAccounts())[style.schemeKey];
    final creditsBefore = beforeAccount?.availableCredits ?? 0.0;
    final wasConnected = beforeAccount?.isLoggedIn == true;

    PlatformWebOutcome? outcome;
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
        Site.swiggy => 'https://www.swiggy.com/search?query=$q',
        Site.district => 'https://www.district.in/search?tab=dining&q=$q',
        Site.eazydiner => _eazyCitySlug.isNotEmpty
            ? 'https://www.eazydiner.com/$_eazyCitySlug/restaurants?q=$q'
            : 'https://www.eazydiner.com/search?q=$q',
        Site.magicpin => 'https://magicpin.in/search?query=$q',
      };
      if (!mounted) return;
      if (isBookSeat) {
        outcome = await AppLauncherService.openPlatformBookSeat(
          context: context,
          platformKey: style.schemeKey,
          platformName: style.name,
          webUrl: fallbackWebUrl,
          restaurantName: widget.restaurantName,
          forceWebView: forceWebView,
        );
      } else {
        outcome = await AppLauncherService.openPlatformPayBill(
          context: context,
          platformName: style.name,
          platformKey: style.schemeKey,
          restaurantName: widget.restaurantName,
          deepLinkUrl: site == Site.magicpin ? 'magicpin://search?query=$q' : '',
          webFallbackUrl: fallbackWebUrl,
          billAmount: double.tryParse(_billController.text),
        );
      }
      await _handleWebFlowOutcome(
        site,
        style,
        isBookSeat: isBookSeat,
        outcome: outcome,
        creditsBefore: creditsBefore,
        wasConnected: wasConnected,
      );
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
        webFallback = PlatformDiscoveryService.sanitizeSwiggyUrl(
              targetLink.fetchUrl,
              targetLink.id,
            ) ??
            'https://www.swiggy.com/search?query=$encodedQuery';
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
          deepLink = 'magicpin://profilemerchant?userId=${targetLink.id}';
        } else if (targetLink.fetchUrl.startsWith('magicpin://')) {
          deepLink = targetLink.fetchUrl;
        } else if (isNumericId) {
          deepLink = 'magicpin://paydeal?merchantUserId=${targetLink.id}';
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
      outcome = await AppLauncherService.openPlatformBookSeat(
        context: context,
        platformKey: style.schemeKey,
        platformName: style.name,
        webUrl: webFallback,
        deepLinkUrl: deepLink,
        restaurantName: widget.restaurantName,
        forceWebView: forceWebView,
      );
    } else {
      outcome = await AppLauncherService.openPlatformPayBill(
        context: context,
        platformName: style.name,
        platformKey: style.schemeKey,
        restaurantName: widget.restaurantName,
        deepLinkUrl: deepLink,
        webFallbackUrl: webFallback,
        billAmount: double.tryParse(_billController.text),
      );
    }
    await _handleWebFlowOutcome(
      site,
      style,
      isBookSeat: isBookSeat,
      outcome: outcome,
      creditsBefore: creditsBefore,
      wasConnected: wasConnected,
    );
  }

  Future<void> _syncLocalWalletBalance(Site site, double credits) async {
    final wallet = await _offerService.loadWallet();
    wallet.lots.removeWhere((l) => l.site == site);
    if (credits > 0) {
      wallet.lots.add(CreditLot(
        id: 'synced_${site.name}',
        site: site,
        amount: credits,
        note: 'Synced from ${site.label} WebView',
      ));
    }
    await _offerService.saveWallet(wallet);
    _cachedWallet = wallet;
  }

  Quote _quoteForHistoryFallback(Site site) {
    final existing = _quotes
        .where((r) => r.quote != null && r.quote!.site == site)
        .map((r) => r.quote!)
        .firstOrNull;
    if (existing != null) return existing;
    final bill = double.tryParse(_billController.text) ?? 1500.0;
    return Quote(
      site: site,
      mode: _mode,
      bill: bill,
      splitCount: 1,
      offer: Offer(site: site, mode: _mode, title: '${site.label} Deal'),
      flatDisc: 0.0,
      credit: 0.0,
      fee: 0.0,
      payNow: bill,
    );
  }

  Future<void> _handleWebFlowOutcome(
    Site site,
    _SiteStyle style, {
    required bool isBookSeat,
    required PlatformWebOutcome? outcome,
    required double creditsBefore,
    required bool wasConnected,
  }) async {
    if (!mounted) return;
    var confirmed = outcome?.confirmedTransaction == true;
    var creditsAfter = outcome?.creditsAfter;
    var creditsChanged = outcome?.creditsChanged == true;

    final supportsSync =
        PlatformSessionService.configFor(style.schemeKey)?.supportsAutoCreditSync == true;
    if (!isBookSeat &&
        !confirmed &&
        !creditsChanged &&
        supportsSync &&
        (wasConnected || outcome?.connected == true)) {
      final resynced = await BackgroundSingleSyncRunner.syncPlatformCreditsInWidgetTree(
        context: context,
        platformKey: style.schemeKey,
      );
      if (resynced != null) {
        creditsAfter = resynced;
        creditsChanged = (resynced - creditsBefore).abs() >= 1.0;
      }
    }

    if (creditsAfter != null) {
      await _syncLocalWalletBalance(site, creditsAfter);
      await AccountStorageService.updateAccountCredits(style.schemeKey, creditsAfter);
      if (mounted) setState(_recomputeEffectiveQuotes);
    }

    final matchingQuote = _quoteForHistoryFallback(site);
    if (confirmed || creditsChanged) {
      await _autoRecordDeal(
        matchingQuote,
        creditsBefore: creditsBefore,
        creditsAfter: creditsAfter,
        isBookSeat: isBookSeat,
      );
      return;
    }

    if (site == Site.magicpin && isBookSeat && outcome?.launchedNativeApp == true && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Opened Magicpin app. Blank screen on cold start?'),
            duration: const Duration(seconds: 6),
            behavior: SnackBarBehavior.floating,
            action: SnackBarAction(
              label: 'Open Web',
              onPressed: () => unawaited(_launchPlatformFlow(
                site,
                isBookSeat: true,
                forceWebView: true,
              )),
            ),
          ),
        );
      return;
    }

    if (!isBookSeat && mounted) {
      final dealKey = '${matchingQuote.site.name}_${matchingQuote.mode.name}_${matchingQuote.bill.round()}';
      if (!_recordedDeals.contains(dealKey)) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Paid on ${style.name}? Add to History'),
              duration: const Duration(seconds: 6),
              behavior: SnackBarBehavior.floating,
              action: SnackBarAction(
                label: 'Save',
                onPressed: () {
                  unawaited(_autoRecordDeal(
                    matchingQuote,
                    creditsBefore: creditsBefore,
                    creditsAfter: creditsAfter,
                    isBookSeat: false,
                  ));
                },
              ),
            ),
          );
      }
    }
  }

  DineOutQuote _toDineOutQuote(Quote item) => DineOutQuote(
        id: item.site.name,
        platformName: _styles[item.site]!.name,
        offerType: _mode == Mode.booking ? OfferType.preBook : OfferType.walkIn,
        platformOfferPercent: item.offer.percent,
        platformOfferCap: item.offer.cap,
        platformFlatDiscount: item.offer.percent <= 0 ? item.flatDisc : 0.0,
        bankName: item.bank?.title,
        bankOfferPercent: item.bank?.percent ?? 0.0,
        bankOfferCap: item.bank?.cap,
        bankFlatDiscount: (item.bank?.percent ?? 0.0) <= 0 ? item.bankDisc : 0.0,
        bankOfferMinBill:
            (item.bank != null && item.bank!.minBill > 0) ? item.bank!.minBill : null,
        convenienceFee: item.fee,
        creditsApplied: item.credit,
        coverCharge: item.coverCharge,
        cashbackValue: item.earnLater + item.cashbackLater,
      );

  String _currentSnapshotKey(double bill) =>
      '${widget.restaurantId}|${_mode.name}|${bill.round()}|${DateFormat('yyyy-MM-dd').format(_selectedDate)}|${_bookingSlot.name}';

  Future<void> _saveCurrentComparison() async {
    final validQuotes = _quotes.where((r) => r.quote != null).map((r) => r.quote!).toList();
    if (validQuotes.isEmpty) return;
    final bill = double.tryParse(_billController.text) ?? validQuotes.first.bill;
    final snapKey = _currentSnapshotKey(bill);
    HapticFeedback.lightImpact();

    final savedComp = SavedDineOutComparison(
      id: 'cmp_${DateTime.now().millisecondsSinceEpoch}',
      restaurantId: widget.restaurantId,
      restaurantJson: widget.restaurant?.toJson(),
      restaurantName: widget.restaurantName,
      totalBill: bill,
      notEligibleAmount: 0.0,
      splitCount: 1,
      bookingDate: _mode == Mode.booking ? _selectedDate : null,
      bookingSlot: _mode == Mode.booking ? _bookingSlot.name : null,
      createdAt: DateTime.now(),
      quotes: validQuotes.map(_toDineOutQuote).toList(),
    );
    await _historyService.saveDineOutComparison(savedComp);
    if (!mounted) return;
    setState(() => _savedSnapshotKeys.add(snapKey));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Comparison saved to History',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Color(0xFF0D8F4F),
        ),
      );
  }

  Future<void> _autoRecordDeal(
    Quote q, {
    required double creditsBefore,
    double? creditsAfter,
    bool isBookSeat = false,
  }) async {
    final style = _styles[q.site]!;
    final dealKey = '${q.site.name}_${q.mode.name}_${q.bill.round()}';
    if (_recordedDeals.contains(dealKey)) return;

    final savings = q.bill - q.payNow;
    final earnTotal = q.earnLater + q.cashbackLater;

    if (creditsAfter != null) {
      await _syncLocalWalletBalance(q.site, creditsAfter);
      await AccountStorageService.updateAccountCredits(style.schemeKey, creditsAfter);
    } else if (!isBookSeat) {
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
      _cachedWallet = wallet;
      final newBalance = wallet.available(q.site, DateTime.now());
      await AccountStorageService.updateAccountCredits(style.schemeKey, newBalance);
    }

    final dineOutQuotes =
        _quotes.where((r) => r.quote != null).map((r) => _toDineOutQuote(r.quote!)).toList();

    final savedComp = SavedDineOutComparison(
      id: 'deal_${DateTime.now().millisecondsSinceEpoch}',
      restaurantId: widget.restaurantId,
      restaurantJson: widget.restaurant?.toJson(),
      restaurantName: widget.restaurantName,
      totalBill: q.bill,
      notEligibleAmount: 0.0,
      splitCount: 1,
      bookingDate: _mode == Mode.booking ? _selectedDate : null,
      bookingSlot: _mode == Mode.booking ? _bookingSlot.name : null,
      createdAt: DateTime.now(),
      quotes: dineOutQuotes.isNotEmpty ? dineOutQuotes : [_toDineOutQuote(q)],
    );
    await _historyService.saveDineOutComparison(savedComp);

    if (mounted) {
      setState(() => _recordedDeals.add(dealKey));
      final delta = creditsAfter != null ? creditsAfter - creditsBefore : 0.0;
      final msg = delta >= 1.0
          ? '🎉 ${style.name} credits +₹${delta.round()} synced to Settings & saved to History!'
          : (delta <= -1.0
              ? '✅ ${style.name} balance synced (₹${creditsAfter!.round()}) & saved to History!'
              : '🎉 Auto-added to History (₹${math.max(0, savings.round())} saved)!');
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              msg,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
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
    return CompareVenueOverviewStrip(
      restaurant: widget.restaurant,
      restaurantArea: widget.restaurantArea,
      restaurantCity: widget.restaurantCity,
      venueDetails: _venueDetails,
      media: _media,
      effectivePhone: _effectivePhone,
      onDirections: _openVenueDirections,
      onCall: _callRestaurant,
      onMenu: () => _openVenuePhotosOrMenu(preferMenu: true),
      onPhotos: () => _openVenuePhotosOrMenu(preferMenu: false),
      onReviews: () => _openVenueMaps(suffix: 'reviews'),
    );
  }

  Widget _buildVenueMediaGallery(BuildContext context) {
    return CompareVenueMediaGallery(
      restaurantName: widget.restaurantName,
      restaurantEmoji: widget.restaurantEmoji,
      media: _media,
      showMenuPhotosTab: _showMenuPhotosTab,
      onTabChanged: (showMenu) => setState(() => _showMenuPhotosTab = showMenu),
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
      body: Stack(
        children: [
          Column(
            children: [
              _buildVenueOverviewStrip(context),
              CompareBillControls(
                mode: _mode,
                onModeChanged: (newMode) {
                  final now = DateTime.now();
                  setState(() {
                    _mode = newMode;
                    if (newMode == Mode.booking &&
                        !_bookingSlot.isEnabledOnDate(_selectedDate, now)) {
                      _bookingSlot = BookingSlotInfo.defaultForTime(now);
                    }
                    _hasFetched = false;
                  });
                  _fetchQuotes();
                },
                billController: _billController,
                isLoading: _isLoading,
                onCompare: _fetchQuotes,
                onInputsChanged: () => setState(() => _hasFetched = false),
                paymentMethod: _paymentMethod,
                onPaymentMethodChanged: _onPaymentMethodChanged,
                hasSavedCards: _hasSavedCards,
                hasSavedWallets: _hasSavedWallets,
                onManagePaymentMethods: _openPaymentSettings,
                selectedDate: _selectedDate,
                onDateChanged: _onDateChanged,
                bookingSlot: _bookingSlot,
                onSlotChanged: (slot) {
                  setState(() {
                    _bookingSlot = slot;
                    if (_mode == Mode.booking) {
                      _webVenueStates.clear();
                      _timedOutVerifierKeys.clear();
                    }
                    _hasFetched = false;
                  });
                  _fetchQuotes();
                },
                guests: _guests,
                onGuestsChanged: (count) {
                  setState(() {
                    _guests = math.max(1, count);
                    _recomputeEffectiveQuotes();
                  });
                },
              ),
              const Divider(height: 1),

              // Main Comparison List
              Expanded(child: _buildBody()),
            ],
          ),
          if (_verifierUrls.isNotEmpty)
            BackgroundVenueWebVerifier(
              platformUrls: _verifierUrls,
              isBooking: _mode == Mode.booking,
              hasSwiggyOne: _cachedSettings?.hasSwiggyOne ?? false,
              billAmount: double.tryParse(_billController.text) ?? 0.0,
              targetDate: _selectedDate,
              guests: _guests,
              bookingSlot: _bookingSlot,
              retryNonces: _verifierRetryNonces,
              onVenueVerified: _onVenueVerified,
              onVenueTimedOut: _onVenueTimedOut,
            ),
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
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.compare_arrows, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Text('Enter your bill and tap Compare', style: TextStyle(color: Colors.grey)),
          ],
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accentGreen = isDark ? const Color(0xFF4ADE80) : const Color(0xFF0D8F4F);
    final validQuotes = _quotes.where((q) => q.quote != null).toList();
    final failedQuotes = _quotes.where((q) => q.quote == null).toList();
    final pendingVerify = _verifierUrls.keys
        .where((k) =>
            _webVenueStates[k]?.loaded != true &&
            !_timedOutVerifierKeys.contains(k))
        .length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildVenueMediaGallery(context),
        if (pendingVerify > 0) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF0D8F4F).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF0D8F4F).withValues(alpha: 0.22)),
            ),
            child: Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0D8F4F)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _mode == Mode.booking &&
                            !BookingSlotInfo.isSameCalendarDay(_selectedDate, DateTime.now())
                        ? 'Checking live ${_bookingSlot.label} slots for ${DateFormat('EEE, d MMM').format(_selectedDate)}...'
                        : 'Checking live payment & booking pages via WebView...',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (validQuotes.isNotEmpty) ...[
          if (_crossModeHint != null && _crossModeTarget != null) ...[
            InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() {
                  _mode = _crossModeTarget!;
                  _crossModeHint = null;
                  _crossModeTarget = null;
                  _hasFetched = false;
                });
                _fetchQuotes();
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.lightbulb_outline_rounded, size: 16, color: Colors.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _crossModeHint!,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                    const Text(
                      'Switch',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0D8F4F),
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.arrow_forward_rounded, size: 14, color: Color(0xFF0D8F4F)),
                  ],
                ),
              ),
            ),
          ],
          _buildFreshnessBar(validQuotes),
          _buildWinnerBanner(validQuotes.first),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ChoiceChip(
                    label: const Text('Pay Now'),
                    selected: _sortMode == _QuoteSortMode.payNow,
                    onSelected: (_) {
                      if (_sortMode == _QuoteSortMode.payNow) return;
                      HapticFeedback.selectionClick();
                      setState(() {
                        _sortMode = _QuoteSortMode.payNow;
                        _recomputeEffectiveQuotes();
                      });
                    },
                    selectedColor: const Color(0xFF0D8F4F).withValues(alpha: isDark ? 0.30 : 0.16),
                    checkmarkColor: accentGreen,
                    side: _sortMode == _QuoteSortMode.payNow
                        ? BorderSide(color: accentGreen.withValues(alpha: 0.65))
                        : null,
                    visualDensity: VisualDensity.compact,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _sortMode == _QuoteSortMode.payNow ? accentGreen : null,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: const Text('Effective'),
                    selected: _sortMode == _QuoteSortMode.effective,
                    onSelected: (_) {
                      if (_sortMode == _QuoteSortMode.effective) return;
                      HapticFeedback.selectionClick();
                      setState(() {
                        _sortMode = _QuoteSortMode.effective;
                        _recomputeEffectiveQuotes();
                      });
                    },
                    selectedColor: const Color(0xFF0D8F4F).withValues(alpha: isDark ? 0.30 : 0.16),
                    checkmarkColor: accentGreen,
                    side: _sortMode == _QuoteSortMode.effective
                        ? BorderSide(color: accentGreen.withValues(alpha: 0.65))
                        : null,
                    visualDensity: VisualDensity.compact,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _sortMode == _QuoteSortMode.effective ? accentGreen : null,
                    ),
                  ),
                ],
              ),
              () {
                final curBill = double.tryParse(_billController.text) ?? validQuotes.first.quote!.bill;
                final saved = _savedSnapshotKeys.contains(_currentSnapshotKey(curBill));
                return OutlinedButton.icon(
                  onPressed: _saveCurrentComparison,
                  icon: Icon(
                    saved ? Icons.bookmark_added_rounded : Icons.bookmark_add_outlined,
                    size: 16,
                    color: accentGreen,
                  ),
                  label: Text(
                    saved ? 'Saved to History' : 'Save Comparison',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: accentGreen,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    side: BorderSide(color: accentGreen.withValues(alpha: 0.55)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                );
              }(),
            ],
          ),
          if (_sortMode == _QuoteSortMode.effective)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Ranked by effective cost (Pay Now minus cashback & points)',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          if (validQuotes.length > 1) ...[
            const SizedBox(height: 10),
            Text(
              _sortMode == _QuoteSortMode.effective
                  ? 'Other Platforms (Best Effective First)'
                  : 'Other Platforms (Cheapest First)',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            ...validQuotes
                .skip(1)
                .toList()
                .asMap()
                .entries
                .map((e) => _buildQuoteCard(e.value.quote!, rank: e.key + 2)),
          ],
        ] else ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded, color: Colors.orange),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _mode == Mode.booking
                        ? 'No active table booking offers found right now. Try switching to Walk-in.'
                        : 'No active Pay Bill offers found right now for ${widget.restaurantName}.',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (failedQuotes.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Unavailable / No Offer',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 4),
          ...failedQuotes.map((q) {
            final site = _siteFromQuoteResult(q);
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.block, color: Colors.grey, size: 18),
                title: Text(q.why, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                trailing: site == null
                    ? null
                    : TextButton.icon(
                        onPressed: () => _showAddLinkDialog(site),
                        icon: const Icon(Icons.add_link_rounded, size: 15),
                        label: const Text(
                          'Add / Fix link',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: accentGreen,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        ),
                      ),
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget _buildPlatformActionButton(Quote q, {required bool onGreenCard}) {
    final isBookSeat = _mode == Mode.booking;
    final style = _styles[q.site]!;
    final label = isBookSeat ? 'Book Seats' : 'Pay Bill';
    final icon = isBookSeat ? Icons.event_seat_rounded : Icons.payments_outlined;

    if (onGreenCard) {
      return SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: () => _launchPlatformFlow(q.site, isBookSeat: isBookSeat),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: const Color(0xFF0D8F4F),
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 11),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          icon: Icon(icon, size: 16),
          label: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: FilledButton.tonalIcon(
        onPressed: () => _launchPlatformFlow(q.site, isBookSeat: isBookSeat),
        style: FilledButton.styleFrom(
          backgroundColor: style.color.withValues(alpha: 0.14),
          foregroundColor: style.color,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
      ),
    );
  }

  Widget _buildBreakdownRows(Quote q, {bool onGreen = false}) {
    final textColor = onGreen ? Colors.white.withValues(alpha: 0.9) : null;
    final discColor = onGreen ? Colors.white : const Color(0xFF0D8F4F);
    final secondaryColor = onGreen ? Colors.white.withValues(alpha: 0.85) : Colors.blue;
    final creditColor = onGreen ? Colors.white : Colors.purple;
    final feeColor = onGreen ? Colors.amber.shade100 : Colors.orange;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row('Original Bill', '₹${q.bill.round()}', labelColor: textColor, color: textColor),
        _row(
          q.offer.title,
          q.flatDisc > 0 ? '−₹${q.flatDisc.round()}' : '₹0',
          labelColor: textColor,
          color: discColor,
        ),
        if (q.bankDisc > 0 && q.bank != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    q.bank!.couponCode != null && !q.bank!.title.contains(q.bank!.couponCode!)
                        ? '${q.bank!.title} • Code ${q.bank!.couponCode!}'
                        : q.bank!.title,
                    style: TextStyle(fontSize: 12, color: textColor ?? Colors.grey),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (q.bank!.couponCode != null && q.bank!.couponCode!.isNotEmpty) ...[
                  InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: q.bank!.couponCode!));
                      HapticFeedback.selectionClick();
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            content: Text('Copied ${q.bank!.couponCode!}'),
                            duration: const Duration(seconds: 2),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                    },
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: onGreen
                            ? Colors.white.withValues(alpha: 0.2)
                            : const Color(0xFF0D8F4F).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Copy',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: onGreen ? Colors.white : const Color(0xFF0D8F4F),
                        ),
                      ),
                    ),
                  ),
                ],
                Text(
                  '−₹${q.bankDisc.round()}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: secondaryColor),
                ),
              ],
            ),
          ),
        if (q.credit > 0)
          _row('Credits Applied', '−₹${q.credit.round()}', labelColor: textColor, color: creditColor),
        if (q.coverCharge > 0)
          _row(
            q.mode == Mode.booking && q.offer.feePerGuest && _guests > 1
                ? 'Redeemable Cover ($_guests guests, adj. in bill)'
                : 'Redeemable Cover (Adjusted in Bill)',
            '₹${q.coverCharge.round()} upfront',
            labelColor: textColor,
            color: secondaryColor,
          ),
        if (q.fee > 0)
          _row(
            q.mode == Mode.booking
                ? 'Booking / Cover Fee'
                : (q.site == Site.swiggy
                    ? 'Platform Fee (₹21.18 + ₹3.82 GST)'
                    : (q.site == Site.magicpin
                        ? 'Platform Fee + GST (~2%)'
                        : 'Platform Convenience Fee')),
            '+₹${q.fee.toStringAsFixed(q.fee.truncateToDouble() == q.fee ? 0 : 2)}',
            labelColor: textColor,
            color: feeColor,
          ),
      ],
    );
  }

  Widget _buildMembershipToggleCard(Quote q, bool isDark, {bool onGreen = false}) {
    final isSwiggy = q.site == Site.swiggy;
    final isMagicpin = q.site == Site.magicpin;
    final active = isSwiggy
        ? _hasSwiggyOne
        : (isMagicpin ? _hasMagicPro : _hasEazyDinerPrime);
    final brandColor = isSwiggy
        ? const Color(0xFFFC8019)
        : (isMagicpin ? const Color(0xFF8A2BE2) : const Color(0xFFE94B3C));
    final title = isSwiggy
        ? 'Swiggy One'
        : (isMagicpin ? 'Magicpin Pro' : 'EazyDiner Prime');

    String subtitle;
    if (isSwiggy) {
      final estExtra = (q.fee > 0 ? q.fee : (q.eligibleBill * 0.05).clamp(15.0, 150.0)).round();
      subtitle = active
          ? 'Member exclusives enabled (~₹$estExtra potential value on fees/offers)'
          : 'Tap to check Swiggy One (saves ~₹$estExtra via exclusive deals)';
    } else if (isMagicpin) {
      final availPts = _cachedWallet?.available(Site.magicpin, DateTime.now()).round() ?? 0;
      final fullDisc = (q.eligibleBill * q.offer.percent / 100.0).round();
      final extraMagic = math.max(0, fullDisc - availPts);
      subtitle = active
          ? 'Uncapped MagicPay % active'
          : (extraMagic > 0
              ? 'Preview Magicpin Pro (saves ~₹$extraMagic extra vs ₹$availPts pts cap)'
              : 'Preview Magicpin Pro (full MagicPay % available on this bill)');
    } else {
      final isPrimeEligible = q.offer.primeEligible;
      final guaranteed25 = isPrimeEligible ? math.min(1000.0, q.eligibleBill * 0.25) : 0.0;
      final extraPrimeSavings = math.max(0.0, guaranteed25 - q.flatDisc).round();
      if (!isPrimeEligible) {
        subtitle = active
            ? '2X EazyPoints active (No Prime % discount at this outlet)'
            : 'No extra Prime % offer listed for this outlet (2X EazyPoints on bill pay)';
      } else if (active) {
        final pts = q.earnLater.round();
        subtitle = 'Min 25% OFF + 2X EazyPoints active${pts > 0 ? ' (+₹$pts value)' : ''}';
      } else {
        subtitle = extraPrimeSavings > 0
            ? 'Break-even preview: Save ₹$extraPrimeSavings extra on this bill'
            : 'Break-even preview: Min 25% OFF + 2X EazyPoints';
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: InkWell(
        onTap: () => _toggleMembership(q.site),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: onGreen
                ? Colors.white.withValues(alpha: 0.14)
                : (active
                    ? brandColor.withValues(alpha: 0.12)
                    : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04))),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: onGreen
                  ? Colors.white38
                  : (active
                      ? brandColor.withValues(alpha: 0.6)
                      : (isDark ? Colors.white24 : Colors.grey.withValues(alpha: 0.3))),
              width: active ? 1.2 : 0.8,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: onGreen
                      ? Colors.white
                      : (active ? brandColor : Colors.grey.withValues(alpha: 0.2)),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  active ? Icons.workspace_premium : Icons.workspace_premium_outlined,
                  color: onGreen ? const Color(0xFF0D8F4F) : (active ? Colors.white : Colors.grey),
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
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: onGreen ? Colors.white : null,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: active ? brandColor : Colors.grey,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            active ? 'ACTIVE' : 'OFF',
                            style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 10,
                        color: onGreen ? Colors.white70 : (active ? brandColor : Colors.grey),
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: active,
                activeTrackColor: onGreen ? Colors.white : brandColor,
                onChanged: (_) => _toggleMembership(q.site),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFreshnessBar(List<QuoteResult> validQuotes) {
    final checkedAt = _lastCheckedAt;
    if (checkedAt == null) return const SizedBox.shrink();
    var liveCount = 0;
    var cachedCount = 0;
    var estCount = 0;
    for (final r in validQuotes) {
      final q = r.quote;
      if (q == null) continue;
      final web = _webVenueStates[_styles[q.site]!.schemeKey];
      final appOnly = _mode == Mode.walkin && web?.paymentPageUnavailable == true;
      if (appOnly || q.isEstimated) {
        estCount++;
      } else if (_isQuoteFromCache(q)) {
        cachedCount++;
      } else {
        liveCount++;
      }
    }
    final parts = <String>[
      if (liveCount > 0) '$liveCount live',
      if (cachedCount > 0) '$cachedCount cached',
      if (estCount > 0) '$estCount est.',
    ];
    final timeStr = DateFormat('h:mm a').format(checkedAt);
    DateTime? oldestCached;
    for (final r in validQuotes) {
      final q = r.quote;
      if (q == null || !_isQuoteFromCache(q)) continue;
      final at = _siteFetchedAt[q.site];
      if (at != null && (oldestCached == null || at.isBefore(oldestCached))) {
        oldestCached = at;
      }
    }
    final summary = [
      'Checked $timeStr',
      if (parts.isNotEmpty) parts.join(', '),
      if (oldestCached != null) 'cache from ${DateFormat('h:mm a').format(oldestCached)}',
    ].join(' • ');
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accentGreen = isDark ? const Color(0xFF4ADE80) : const Color(0xFF0D8F4F);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          const Icon(Icons.schedule_rounded, size: 13, color: Colors.grey),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              summary,
              style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.w500),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          InkWell(
            onTap: _isLoading ? null : () => _fetchQuotes(forceRefresh: true),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.refresh_rounded, size: 13, color: accentGreen),
                  const SizedBox(width: 3),
                  Text(
                    'Refresh',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: accentGreen,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _isQuoteFromCache(Quote q) {
    final key = _styles[q.site]!.schemeKey;
    final web = _webVenueStates[key];
    if (_mode == Mode.walkin && web?.paymentPageUnavailable == true) return false;
    if (web?.loaded == true || _webVerifiedAt.containsKey(key)) return false;
    if (q.isEstimated) return false;
    return _cachedSites.contains(q.site);
  }

  Widget _buildWinnerBanner(QuoteResult winner) {
    final q = winner.quote!;
    final style = _styles[q.site]!;
    final isEffective = _sortMode == _QuoteSortMode.effective;
    final hasLater = (q.earnLater + q.cashbackLater) > 0;
    final headlinePrice = isEffective ? q.effectiveCost : q.payNow;
    final savings = q.bill - headlinePrice;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF0D8F4F),
            const Color(0xFF0D8F4F).withValues(alpha: 0.85),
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
                child: Text(
                  _badgeLabelForQuote(q, winnerCard: true),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '₹${headlinePrice.round()}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    isEffective && hasLater
                        ? 'effective (₹${q.payNow.round()} pay now)'
                        : (q.fee > 0 ? 'you pay (incl. ₹${q.fee.round()} fee)' : 'you pay'),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 13,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (savings > 0) ...[
                const SizedBox(width: 8),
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
            ],
          ),
          const SizedBox(height: 10),
          const Divider(color: Colors.white24, height: 1),
          const SizedBox(height: 8),
          _buildBreakdownRows(q, onGreen: true),
          if (_webVenueStates[_styles[q.site]!.schemeKey]?.paymentPageUnavailable == true &&
              _mode == Mode.walkin) ...[
            const SizedBox(height: 6),
            Text(
              'Est. fee (editable in Settings) — final fee confirmed in ${q.site.label} app',
              style: TextStyle(
                color: Colors.amber.shade100,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (q.earnLater > 0 || q.cashbackLater > 0) ...[
            const SizedBox(height: 6),
            Text(
              _earnLabel(q),
              style: TextStyle(color: Colors.white.withValues(alpha: 0.92), fontSize: 12),
            ),
          ],
          if (q.site == Site.eazydiner ||
              q.site == Site.swiggy ||
              (q.site == Site.magicpin && _isMagicpinConnected && _mode == Mode.walkin))
            _buildMembershipToggleCard(q, isDark, onGreen: true),
          _buildPlatformVerifyStatusRow(q.site, onGreen: true),
          const SizedBox(height: 12),
          _buildPlatformActionButton(q, onGreenCard: true),
        ],
      ),
    );
  }

  Widget _buildQuoteCard(Quote q, {required int rank}) {
    final style = _styles[q.site]!;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isEffective = _sortMode == _QuoteSortMode.effective;
    final hasLater = (q.earnLater + q.cashbackLater) > 0;
    final isCached = _isQuoteFromCache(q);
    final savings = q.bill - q.payNow;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: style.color.withValues(alpha: 0.25),
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                          '#$rank ${style.name}',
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
                              : (isCached
                                  ? Colors.blue.withValues(alpha: 0.14)
                                  : const Color(0xFF0D8F4F).withValues(alpha: 0.14)),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          _badgeLabelForQuote(q, winnerCard: false),
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: q.isEstimated
                                ? Colors.orange.shade700
                                : (isCached ? Colors.blue.shade700 : const Color(0xFF0D8F4F)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '₹${(isEffective ? q.effectiveCost : q.payNow).round()}',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                    if (isEffective && hasLater)
                      Text(
                        'eff. (₹${q.payNow.round()} now)',
                        style: const TextStyle(fontSize: 9.5, color: Colors.grey),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 10),
            _buildBreakdownRows(q),
            const Divider(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('You Pay Now', style: TextStyle(fontWeight: FontWeight.bold)),
                Text(
                  '₹${q.payNow.round()}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            if (hasLater)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Effective (incl. cashback & pts)',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isEffective ? const Color(0xFF0D8F4F) : Colors.grey,
                        fontWeight: isEffective ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    Text(
                      '₹${q.effectiveCost.round()}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: isEffective ? const Color(0xFF0D8F4F) : Colors.grey,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            if (_webVenueStates[_styles[q.site]!.schemeKey]?.paymentPageUnavailable == true &&
                _mode == Mode.walkin)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Est. fee (editable in Settings) — final fee confirmed in ${q.site.label} app',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.orange.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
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
            if (q.site == Site.eazydiner ||
                q.site == Site.swiggy ||
                (q.site == Site.magicpin && _isMagicpinConnected && _mode == Mode.walkin))
              _buildMembershipToggleCard(q, isDark),
            _buildPlatformVerifyStatusRow(q.site),
            const SizedBox(height: 10),
            _buildPlatformActionButton(q, onGreenCard: false),
          ],
        ),
      ),
    );
  }

  Widget _buildPlatformVerifyStatusRow(Site site, {bool onGreen = false}) {
    final key = _styles[site]!.schemeKey;
    if (!_verifierUrls.containsKey(key)) return const SizedBox.shrink();
    final isLoaded = _webVenueStates[key]?.loaded == true;
    if (isLoaded) return const SizedBox.shrink();
    final timedOut = _timedOutVerifierKeys.contains(key);
    final fg = onGreen ? Colors.white : Colors.orange.shade700;
    final bg = onGreen
        ? Colors.white.withValues(alpha: 0.16)
        : Colors.amber.withValues(alpha: 0.12);

    if (!timedOut) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: fg),
              ),
              const SizedBox(width: 6),
              Text(
                'Checking live...',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: fg),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          InkWell(
            onTap: () => _retryPlatformVerification(key),
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: fg.withValues(alpha: 0.45), width: 0.7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.refresh_rounded, size: 13, color: fg),
                  const SizedBox(width: 4),
                  Text(
                    'Timed out • Retry',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg),
                  ),
                ],
              ),
            ),
          ),
          if (site == Site.district && _mode == Mode.booking)
            InkWell(
              onTap: () => _launchPlatformFlow(site, isBookSeat: true, forceWebView: true),
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: onGreen
                      ? Colors.white.withValues(alpha: 0.16)
                      : const Color(0xFFE23744).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: (onGreen ? Colors.white : const Color(0xFFE23744)).withValues(alpha: 0.4),
                    width: 0.7,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.open_in_browser_rounded,
                      size: 13,
                      color: onGreen ? Colors.white : const Color(0xFFE23744),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Verify on District',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: onGreen ? Colors.white : const Color(0xFFE23744),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _badgeLabelForQuote(Quote q, {required bool winnerCard}) {
    final web = _webVenueStates[_styles[q.site]!.schemeKey];
    if (_mode == Mode.walkin && web?.paymentPageUnavailable == true) {
      return winnerCard ? 'EST. (APP-ONLY)' : 'APP-ONLY EST';
    }
    if (web?.retrievedFromPaymentPage == true) {
      return '✓ PAYMENT PAGE';
    }
    if (q.isEstimated) {
      return winnerCard ? '🏆 #1 BEST (EST)' : 'ESTIMATED';
    }
    if (_isQuoteFromCache(q)) {
      return winnerCard ? '🏆 #1 (CACHED)' : 'CACHED';
    }
    if (winnerCard) {
      return _sortMode == _QuoteSortMode.effective ? '🏆 #1 EFFECTIVE' : '🏆 #1 CHEAPEST';
    }
    return 'LIVE';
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
    final cbLabel = switch (q.cashbackOffer?.kind) {
      PaymentKind.wallet => 'Wallet Cashback',
      PaymentKind.upi => 'UPI Cashback',
      PaymentKind.card || null => 'Bank Cashback',
    };
    final cbCode = q.cashbackOffer?.couponCode;
    final codeSuffix = (cbCode != null && cbCode.isNotEmpty) ? ' • Code $cbCode' : '';
    if (q.cashbackLater > 0 && q.earnLater > 0) {
      return '+ ₹$amt back later ($source + $cbLabel$codeSuffix)';
    } else if (q.cashbackLater > 0) {
      return '+ ₹$amt back later ($cbLabel$codeSuffix)';
    }
    return '+ ₹$amt back later ($source)';
  }

  Widget _row(String label, String value, {Color? color, Color? labelColor}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 12, color: labelColor ?? Colors.grey),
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

class _AddLinkDialog extends StatefulWidget {
  final String restaurantId;
  final Site site;
  final String platformName;
  final OfferService offerService;

  const _AddLinkDialog({
    required this.restaurantId,
    required this.site,
    required this.platformName,
    required this.offerService,
  });

  @override
  State<_AddLinkDialog> createState() => _AddLinkDialogState();
}

class _AddLinkDialogState extends State<_AddLinkDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    final parsed = parseLink(text);
    if (parsed == null) {
      setState(() => _errorText = 'Paste a valid restaurant link or app share text.');
      return;
    }
    if (parsed.site != widget.site) {
      setState(
        () => _errorText = 'That link is for ${parsed.site.label}, not ${widget.platformName}.',
      );
      return;
    }
    setState(() => _saving = true);
    final saved = await widget.offerService.addLinkFromText(widget.restaurantId, text);
    if (!mounted) return;
    if (saved == null) {
      setState(() {
        _saving = false;
        _errorText = 'Could not save this link. Check the URL and try again.';
      });
      return;
    }
    Navigator.pop(context, saved);
  }

  @override
  Widget build(BuildContext context) {
    final sampleHost = switch (widget.site) {
      Site.swiggy => 'swiggy.com/restaurants/...',
      Site.district => 'district.in/dining/...',
      Site.eazydiner => 'eazydiner.com/...',
      Site.magicpin => 'magicpin.in/...',
    };
    return AlertDialog(
      title: Text('Add / Fix ${widget.platformName} link'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Paste the ${widget.platformName} restaurant URL or app share text to check live offers here.',
              style: const TextStyle(fontSize: 12.5, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 2,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                hintText: 'https://$sampleHost',
                errorText: _errorText,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF4ADE80)
                : const Color(0xFF0D8F4F),
          ),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF0D8F4F),
            foregroundColor: Colors.white,
          ),
          child: const Text('Save & Compare'),
        ),
      ],
    );
  }
}
