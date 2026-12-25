import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../data/restaurant_repository.dart';
import '../models/connected_accounts.dart';
import '../models/restaurant_deal.dart';
import '../services/account_storage_service.dart';
import '../services/discovery/restaurant_merger.dart';
import '../services/nearby_service.dart';
import '../services/offer_service.dart';
import '../services/restaurant_cache_service.dart';
import '../services/restaurant_media_service.dart';
import '../services/saved_restaurants_service.dart';
import '../widgets/connected_status_strip.dart';
import '../widgets/discovery_sheets.dart';
import '../widgets/nearby_map_view.dart';
import '../widgets/restaurant_deal_helpers.dart';
import '../widgets/restaurant_thumbnail.dart';
import '../widgets/shimmer_skeleton.dart';
import '../widgets/voice_search_button.dart';
import 'connected_accounts_screen.dart';
import 'live_compare_screen.dart';

class HomeRestaurantsScreen extends StatefulWidget {
  const HomeRestaurantsScreen({super.key});

  @override
  State<HomeRestaurantsScreen> createState() => _HomeRestaurantsScreenState();
}

class _HomeRestaurantsScreenState extends State<HomeRestaurantsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final OfferService _offerService = OfferService();

  DiscoveryFilters _filters = DiscoveryFilters.empty;
  VegModeConfig _vegMode = const VegModeConfig();
  bool _isPureVegLoading = false;
  String? _pureVegLoadedCoordsKey;
  String _selectedSort = 'relevance'; // 'relevance', 'distance', 'discount', 'rating_desc', 'price_asc', 'price_desc'
  String _currentLocation = 'Detecting location...';
  bool _isDetectingLocation = true;
  bool _locationFailed = false;
  bool _refreshFailed = false;
  bool _showingCachedRestaurants = false;
  DateTime? _restaurantsUpdatedAt;
  bool _isCustomLocation = false;
  double? _userLat;
  double? _userLng;
  int _locationLoadSeq = 0;

  Timer? _searchDebounce;
  int _searchSeq = 0;
  bool _isLiveSearching = false;
  String _activeLiveSearchQuery = '';
  List<Restaurant> _liveSearchResults = [];
  int _mediaEnrichmentEpoch = 0;
  final Set<String> _mediaEnrichedIds = {};

  List<Restaurant> _allRestaurants = [];
  List<Restaurant> _filteredRestaurants = [];

  Set<String> _savedIds = {};
  List<Restaurant> _savedRestaurants = [];

  Map<String, PlatformAccount> _accounts = {};
  bool _isLoading = true;
  bool _showMapView = false;

  @override
  void initState() {
    super.initState();
    SavedRestaurantsService.changes.addListener(_onSavedUpdated);
    AccountStorageService.changes.addListener(_onAccountsUpdated);
    _loadData();
    _loadVegMode();
    _loadCacheAndDetect();
  }

  Future<void> _loadVegMode() async {
    final cfg = await VegModeStorage.load();
    if (!mounted) return;
    setState(() => _vegMode = cfg);
    if (cfg.isActiveOnDate(DateTime.now()) && cfg.pureVegOnly) {
      unawaited(_ensurePureVegLoaded());
    }
    _applyFilters();
  }

  Future<void> _ensurePureVegLoaded() async {
    if (_userLat == null || _userLng == null || _isPureVegLoading) return;
    final key = '${_userLat!.toStringAsFixed(2)},${_userLng!.toStringAsFixed(2)}';
    if (_pureVegLoadedCoordsKey == key) return;
    setState(() => _isPureVegLoading = true);
    try {
      final extraVeg = await NearbyService.searchPureVegNearby(lat: _userLat!, lng: _userLng!);
      if (!mounted) return;
      _pureVegLoadedCoordsKey = key;
      if (extraVeg.isNotEmpty) {
        _allRestaurants = RestaurantMerger.mergeLists(_allRestaurants, extraVeg);
      }
    } catch (_) {}
    if (mounted) {
      setState(() => _isPureVegLoading = false);
      _applyFilters();
    }
  }

  @override
  void dispose() {
    SavedRestaurantsService.changes.removeListener(_onSavedUpdated);
    AccountStorageService.changes.removeListener(_onAccountsUpdated);
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSavedUpdated() {
    if (mounted) _loadData();
  }

  void _onAccountsUpdated() {
    if (mounted) _loadData();
  }

  Future<void> _loadCacheAndDetect() async {
    // 1. Check if the user has selected a custom desired location
    final customLoc = await RestaurantCacheService.loadSelectedLocation();
    if (customLoc != null) {
      if (mounted) {
        setState(() {
          _isCustomLocation = true;
          _currentLocation = customLoc.displayName;
          _userLat = customLoc.lat;
          _userLng = customLoc.lng;
          _locationFailed = false;
        });
      }
      final cache = await RestaurantCacheService.loadCache(
        currentLat: customLoc.lat,
        currentLng: customLoc.lng,
      );
      if (cache != null && mounted) {
        setState(() {
          _allRestaurants = cache.restaurants;
          _restaurantsUpdatedAt = cache.cachedAt;
          _showingCachedRestaurants = true;
          _isLoading = false;
          _isDetectingLocation = false;
        });
        _applyFilters();
      }
      await _loadRestaurantsAtCoordinates(
        customLoc.lat,
        customLoc.lng,
        displayNameOverride: customLoc.displayName,
      );
      return;
    }

    // 2. Live GPS mode: check last known position to validate cache city
    Position? lastPos;
    try {
      lastPos = await Geolocator.getLastKnownPosition();
    } catch (_) {}

    final cache = await RestaurantCacheService.loadCache(
      currentLat: lastPos?.latitude,
      currentLng: lastPos?.longitude,
    );
    if (cache != null && mounted) {
      setState(() {
        _currentLocation = cache.location;
        _allRestaurants = cache.restaurants;
        _restaurantsUpdatedAt = cache.cachedAt;
        _showingCachedRestaurants = true;
        if (lastPos != null) {
          _userLat = lastPos.latitude;
          _userLng = lastPos.longitude;
        }
        _isLoading = false;
        _isDetectingLocation = false;
      });
      _applyFilters();
    }

    // 3. Detect fresh live GPS location & nearby restaurants anywhere
    _detectLocationAndRestaurants();
  }

  Future<void> _loadRestaurantsAtCoordinates(
    double lat,
    double lng, {
    String? displayNameOverride,
  }) async {
    final seq = ++_locationLoadSeq;
    if (mounted) {
      setState(() {
        _isDetectingLocation = true;
        _locationFailed = false;
        _refreshFailed = false;
      });
    }
    try {
      final resolvedDisplay = displayNameOverride != null && displayNameOverride.trim().isNotEmpty
          ? displayNameOverride.trim()
          : (await NearbyService.getAreaDetails(lat, lng)).displayName;
      final places = await NearbyService.fetchNearbyRestaurants(lat: lat, lng: lng);
      if (!mounted || seq != _locationLoadSeq) return;

      setState(() {
        _userLat = lat;
        _userLng = lng;
        _currentLocation = resolvedDisplay;
        _allRestaurants = places;
        _restaurantsUpdatedAt = DateTime.now();
        _showingCachedRestaurants = false;
        _refreshFailed = false;
        _isLoading = false;
        _isDetectingLocation = false;
        _locationFailed = false;
      });
      _applyFilters();
      await RestaurantCacheService.saveCache(
        resolvedDisplay,
        places,
        lat: lat,
        lng: lng,
      );
      unawaited(_scheduleHomeMediaEnrichment(places, updateNearbyCache: true));
    } catch (_) {
      if (mounted && seq == _locationLoadSeq) {
        setState(() {
          _isDetectingLocation = false;
          _refreshFailed = true;
          if (_allRestaurants.isEmpty) _locationFailed = true;
        });
      }
    }
  }

  Future<void> _refreshActiveLocation() {
    if (_isCustomLocation && _userLat != null && _userLng != null) {
      return _loadRestaurantsAtCoordinates(
        _userLat!,
        _userLng!,
        displayNameOverride: _currentLocation,
      );
    }
    return _detectLocationAndRestaurants(forceFresh: true);
  }

  Future<void> _selectCustomLocation(LocationSearchResult loc) async {
    var resolved = loc;
    if (!resolved.hasCoordinates && resolved.googlePlaceId != null) {
      if (mounted) {
        setState(() {
          _isDetectingLocation = true;
          _currentLocation = loc.displayName;
        });
      }
      final fetched = await NearbyService.resolveSearchResultCoordinates(loc);
      if (fetched != null && fetched.hasCoordinates) {
        resolved = fetched;
      } else {
        if (mounted) {
          setState(() => _isDetectingLocation = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not resolve coordinates for "${loc.title}". Try another area.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }
    }
    await RestaurantCacheService.saveSelectedLocation(
      displayName: resolved.displayName,
      lat: resolved.lat,
      lng: resolved.lng,
    );
    if (!mounted) return;
    setState(() {
      _locationLoadSeq++;
      _isCustomLocation = true;
      _userLat = resolved.lat;
      _userLng = resolved.lng;
      _currentLocation = resolved.displayName;
      _allRestaurants = [];
      _filteredRestaurants = [];
      _liveSearchResults = [];
      _activeLiveSearchQuery = '';
      _pureVegLoadedCoordsKey = null;
      _restaurantsUpdatedAt = null;
      _showingCachedRestaurants = false;
      _refreshFailed = false;
      _isDetectingLocation = true;
      _locationFailed = false;
      _isLoading = false;
    });
    await _loadRestaurantsAtCoordinates(
      resolved.lat,
      resolved.lng,
      displayNameOverride: resolved.displayName,
    );
    if (_vegMode.isActiveOnDate(DateTime.now()) && _vegMode.pureVegOnly) {
      unawaited(_ensurePureVegLoaded());
    }
  }

  Future<void> _useCurrentGpsLocation() async {
    await RestaurantCacheService.clearSelectedLocation();
    if (!mounted) return;
    setState(() {
      _locationLoadSeq++;
      _isCustomLocation = false;
      _currentLocation = 'Detecting location...';
      _allRestaurants = [];
      _filteredRestaurants = [];
      _liveSearchResults = [];
      _activeLiveSearchQuery = '';
      _restaurantsUpdatedAt = null;
      _showingCachedRestaurants = false;
      _refreshFailed = false;
      _isDetectingLocation = true;
      _locationFailed = false;
    });
    await _detectLocationAndRestaurants(forceFresh: true);
  }

  Future<void> _showLocationPickerSheet() async {
    HapticFeedback.lightImpact();
    final recent = await RestaurantCacheService.loadRecentLocations();
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _LocationPickerSheet(
        isCustomLocation: _isCustomLocation,
        currentLocation: _currentLocation,
        currentLat: _userLat,
        currentLng: _userLng,
        recentLocations: recent,
        onUseGps: _useCurrentGpsLocation,
        onSelectLocation: _selectCustomLocation,
      ),
    );
  }

  Future<void> _detectLocationAndRestaurants({bool forceFresh = false}) async {
    if (_isCustomLocation && !forceFresh) return;
    final seq = ++_locationLoadSeq;
    if (_allRestaurants.isEmpty) {
      setState(() {
        _isDetectingLocation = true;
        _locationFailed = false;
        _refreshFailed = false;
      });
    } else {
      setState(() {
        _isDetectingLocation = true;
        _refreshFailed = false;
      });
    }

    try {
      final pos = await NearbyService.getCurrentPosition(forceFresh: forceFresh);
      if (pos != null) {
        if (!mounted || seq != _locationLoadSeq || _isCustomLocation) return;
        _userLat = pos.latitude;
        _userLng = pos.longitude;
        final areaDetails = await NearbyService.getAreaDetails(pos.latitude, pos.longitude);
        final places = await NearbyService.fetchNearbyRestaurants(
          lat: pos.latitude,
          lng: pos.longitude,
        );

        if (mounted && seq == _locationLoadSeq && !_isCustomLocation) {
          setState(() {
            _currentLocation = areaDetails.displayName;
            _allRestaurants = places;
            _restaurantsUpdatedAt = DateTime.now();
            _showingCachedRestaurants = false;
            _refreshFailed = false;
            _isLoading = false;
            _isDetectingLocation = false;
            _locationFailed = false;
          });
          _applyFilters();
          await RestaurantCacheService.saveCache(
            _currentLocation,
            places,
            lat: pos.latitude,
            lng: pos.longitude,
          );
          unawaited(_scheduleHomeMediaEnrichment(places, updateNearbyCache: true));
          return;
        }
      }
    } catch (_) {}

    if (mounted && seq == _locationLoadSeq) {
      setState(() {
        _refreshFailed = true;
        if (_allRestaurants.isEmpty) {
          _currentLocation = 'Location unavailable';
          _locationFailed = true;
        }
        _isLoading = false;
        _isDetectingLocation = false;
      });
    }
  }

  Future<void> _scheduleHomeMediaEnrichment(
    List<Restaurant> venues, {
    bool updateNearbyCache = false,
  }) async {
    final epoch = ++_mediaEnrichmentEpoch;
    final candidates = <Restaurant>[];
    for (final r in venues) {
      if (_mediaEnrichedIds.contains(r.id)) continue;
      final uniquePhotos = <String>{
        if (r.imageUrl != null && r.imageUrl!.startsWith('http')) r.imageUrl!,
        ...r.galleryImages.where((u) => u.startsWith('http')),
      };
      final onlyMagicpin = (r.imageUrl ?? '').contains('magicpin');
      if (uniquePhotos.length < 2 || onlyMagicpin) {
        _mediaEnrichedIds.add(r.id);
        candidates.add(r);
        if (candidates.length >= 12) break;
      }
    }
    if (candidates.isEmpty) return;

    var anyUpdated = false;
    for (var i = 0; i < candidates.length; i += 3) {
      if (!mounted || epoch != _mediaEnrichmentEpoch) return;
      final batch = candidates.sublist(i, (i + 3).clamp(0, candidates.length));
      final enriched = await Future.wait(
        batch.map((r) => RestaurantMediaService.enrichHomeRestaurant(r, offerService: _offerService)),
      );
      if (!mounted || epoch != _mediaEnrichmentEpoch) return;

      final updatesById = <String, Restaurant>{};
      for (final r in enriched) {
        if (r != null) updatesById[r.id] = r;
      }
      if (updatesById.isEmpty) continue;

      anyUpdated = true;
      setState(() {
        _allRestaurants = _allRestaurants
            .map((r) => updatesById[r.id] ?? r)
            .toList(growable: false);
        _liveSearchResults = _liveSearchResults
            .map((r) => updatesById[r.id] ?? r)
            .toList(growable: false);
      });
      _applyFilters();
    }

    if (anyUpdated && updateNearbyCache && mounted && _userLat != null && _userLng != null) {
      await RestaurantCacheService.saveCache(
        _currentLocation,
        _allRestaurants,
        lat: _userLat,
        lng: _userLng,
      );
    }
  }

  Future<void> _loadData() async {
    final accsFuture = AccountStorageService.loadAccounts();
    final savedFuture = SavedRestaurantsService.loadSavedRestaurants();
    final accs = await accsFuture;
    final saved = await savedFuture;
    if (mounted) {
      setState(() {
        _accounts = accs;
        _savedRestaurants = saved;
        _savedIds = saved.map((r) => r.id).toSet();
        _isLoading = false;
      });
      if (_filters.dealModes.contains('saved')) {
        _applyFilters();
      }
    }
  }

  Future<void> _toggleBookmark(Restaurant restaurant) async {
    HapticFeedback.lightImpact();
    final nowSaved = await SavedRestaurantsService.toggleSaved(restaurant);
    final saved = await SavedRestaurantsService.loadSavedRestaurants();
    if (!mounted) return;
    setState(() {
      _savedRestaurants = saved;
      _savedIds = saved.map((r) => r.id).toSet();
    });
    if (_filters.dealModes.contains('saved')) {
      _applyFilters();
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            nowSaved
                ? 'Saved ${restaurant.name} to bookmarks'
                : 'Removed ${restaurant.name} from bookmarks',
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _onSearchChanged(String query) {
    final trimmed = query.trim();
    final link = parseLink(trimmed);
    if (link != null) {
      _searchDebounce?.cancel();
      _handlePastedLink(trimmed, link);
      return;
    }

    if (trimmed.length < 3) {
      _searchDebounce?.cancel();
      _searchSeq++;
      if (_isLiveSearching || _liveSearchResults.isNotEmpty || _activeLiveSearchQuery.isNotEmpty) {
        setState(() {
          _isLiveSearching = false;
          _liveSearchResults = [];
          _activeLiveSearchQuery = '';
        });
      }
      _applyFilters();
      return;
    }

    if (_activeLiveSearchQuery.toLowerCase() != trimmed.toLowerCase() && _liveSearchResults.isNotEmpty) {
      _liveSearchResults = [];
    }

    _applyFilters();

    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final current = _searchController.text.trim();
      if (current == trimmed && current.length >= 3) {
        _triggerLiveSearch(current);
      }
    });
  }

  Future<void> _triggerLiveSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) return;
    if (_activeLiveSearchQuery.toLowerCase() == trimmed.toLowerCase() &&
        !_isLiveSearching &&
        _liveSearchResults.isNotEmpty) {
      return;
    }

    final seq = ++_searchSeq;
    setState(() {
      _isLiveSearching = true;
      _activeLiveSearchQuery = trimmed;
    });

    double? refLat = _userLat;
    double? refLng = _userLng;
    if (refLat == null || refLng == null) {
      try {
        final pos = await NearbyService.getCurrentPosition();
        refLat = pos?.latitude;
        refLng = pos?.longitude;
      } catch (_) {}
    }
    if (!mounted || seq != _searchSeq) return;
    refLat ??= 28.6139;
    refLng ??= 77.2090;

    try {
      final results = await NearbyService.searchRestaurants(
        trimmed,
        userLat: refLat,
        userLng: refLng,
      );
      if (!mounted || seq != _searchSeq) return;
      if (_searchController.text.trim().toLowerCase() != trimmed.toLowerCase()) return;
      setState(() {
        _liveSearchResults = results;
        _isLiveSearching = false;
      });
      _applyFilters();
      unawaited(_scheduleHomeMediaEnrichment(results));
    } catch (_) {
      if (mounted && seq == _searchSeq && _searchController.text.trim().toLowerCase() == trimmed.toLowerCase()) {
        setState(() => _isLiveSearching = false);
      }
    }
  }

  void _handlePastedLink(String url, PlatformLink link) async {
    String name = _extractNameFromUrl(url);
    final newRest = RestaurantRepository.createCustomRestaurant(
      name: name,
      area: _currentLocation != 'Detecting location...' && _currentLocation != 'Location unavailable'
          ? _currentLocation
          : '',
    );

    await _offerService.addLinkFromText(newRest.id, url);

    if (mounted) {
      _searchController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '🔗 Linked ${link.site.label} for $name! Opening comparison...',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          backgroundColor: const Color(0xFF0D8F4F),
          behavior: SnackBarBehavior.floating,
        ),
      );
      _openRestaurant(newRest);
    }
  }

  String _extractNameFromUrl(String url) {
    try {
      final uri = Uri.parse(url);
      final segments = uri.pathSegments
          .where((s) => s.isNotEmpty && s != 'dineout' && s != 'dining' && s != 'restaurants' && s != 'delhi-ncr' && s != 'ncr')
          .toList();
      if (segments.isNotEmpty) {
        String slug = segments.last;
        slug = slug.replaceAll(RegExp(r'-\d+$'), '');
        slug = slug.replaceAll(RegExp(r'^\d+-'), '');
        final words = slug
            .split(RegExp(r'[-_]'))
            .where((w) => w.isNotEmpty && w.length > 1)
            .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
            .join(' ');
        if (words.isNotEmpty) return words;
      }
    } catch (_) {}
    return 'Shared Restaurant';
  }

  void _handleSearchSubmit(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    _searchDebounce?.cancel();

    final link = parseLink(clean);
    if (link != null) {
      _handlePastedLink(clean, link);
      return;
    }

    final exactMatch = _filteredRestaurants.cast<Restaurant?>().firstWhere(
          (r) => r!.name.toLowerCase() == clean.toLowerCase(),
          orElse: () => null,
        );
    if (exactMatch != null) {
      _openRestaurant(exactMatch);
      return;
    }

    if (_filteredRestaurants.length == 1) {
      _openRestaurant(_filteredRestaurants.first);
      return;
    }

    // Trigger live cross-platform search in the list first so city/franchise searches
    // like "anardana delhi" display matching Delhi branch cards cleanly.
    if (_activeLiveSearchQuery.toLowerCase() != clean.toLowerCase() || _liveSearchResults.isEmpty) {
      await _triggerLiveSearch(clean);
      if (!mounted) return;
      if (_filteredRestaurants.length == 1) {
        _openRestaurant(_filteredRestaurants.first);
        return;
      }
      if (_filteredRestaurants.isNotEmpty) {
        FocusScope.of(context).unfocus();
        return;
      }
    }

    final tempRest = RestaurantRepository.createCustomRestaurant(
      name: clean,
      area: _currentLocation != 'Detecting location...' && _currentLocation != 'Location unavailable'
          ? _currentLocation
          : 'Nearby',
    );
    _openRestaurant(tempRest);
  }

  Future<void> _openSortSheet() async {
    final chosen = await showSortBottomSheet(context, currentSort: _selectedSort);
    if (chosen != null && chosen != _selectedSort && mounted) {
      setState(() => _selectedSort = chosen);
      _applyFilters();
    }
  }

  Future<void> _openFiltersSheet() async {
    final updated = await showFiltersBottomSheet(context, currentFilters: _filters);
    if (updated != null && mounted) {
      setState(() => _filters = updated);
      _applyFilters();
    }
  }

  bool _isStrictPureVeg(Restaurant rest) {
    final tagLower = rest.tags.map((t) => t.toLowerCase()).toList();
    if (tagLower.any((t) => t == 'serves non-veg' || t == 'non-veg')) return false;
    final text = '${rest.name} ${rest.cuisine} ${tagLower.join(" ")}'.toLowerCase();
    return tagLower.any((t) => t == 'pure veg' || t.contains('pure veg') || t.contains('pure vegeterian')) ||
        text.contains('pure veg') ||
        text.contains('pure vegetarian');
  }

  bool _matchesDietary(Restaurant rest, String dietaryKey) {
    final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
    switch (dietaryKey) {
      case 'pure_veg':
        return _isStrictPureVeg(rest);
      case 'non_veg':
        return !_isStrictPureVeg(rest);
      case 'jain':
        return text.contains('jain');
      case 'vegan':
        return text.contains('vegan');
      default:
        return true;
    }
  }

  bool _matchesVibe(Restaurant rest, String vibeKey) {
    final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
    switch (vibeKey) {
      case 'alcohol':
        return text.contains('alcohol') ||
            text.contains('byob') ||
            text.contains('bar') ||
            text.contains('pub') ||
            text.contains('brew') ||
            text.contains('cocktail') ||
            text.contains('beer') ||
            text.contains('wine');
      case 'rooftop':
        return text.contains('rooftop') ||
            text.contains('outdoor') ||
            text.contains('terrace') ||
            text.contains('open air') ||
            text.contains('courtyard');
      case 'buffet':
        return text.contains('buffet') || text.contains('brunch') || text.contains('unlimited');
      case 'sports':
        return text.contains('sports') || text.contains('screening');
      case 'romantic':
        return text.contains('romantic') || text.contains('cozy') || text.contains('candle');
      case 'family':
        return text.contains('family') ||
            text.contains('kids') ||
            text.contains('casual dining') ||
            text.contains('thali');
      case 'pet_friendly':
        return text.contains('pet friendly') || text.contains('pet-friendly');
      case 'wheelchair':
        return text.contains('wheelchair');
      case 'parking':
        return text.contains('parking') || text.contains('valet');
      case 'nightlife':
        return text.contains('nightlife') ||
            text.contains('live music') ||
            text.contains('dj') ||
            text.contains('lounge') ||
            text.contains('club');
      default:
        return true;
    }
  }

  bool _matchesCuisine(Restaurant rest, String cuisineKey) {
    final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
    switch (cuisineKey) {
      case 'north_indian':
        return text.contains('north indian') ||
            text.contains('punjabi') ||
            text.contains('thali') ||
            text.contains('mughlai') ||
            text.contains('tandoor') ||
            text.contains('kebab');
      case 'chinese_asian':
        return text.contains('chinese') ||
            text.contains('asian') ||
            text.contains('noodles') ||
            text.contains('dim sum') ||
            text.contains('momos') ||
            text.contains('sushi') ||
            text.contains('thai') ||
            text.contains('japanese') ||
            text.contains('oriental');
      case 'pizza_italian':
        return text.contains('pizza') ||
            text.contains('italian') ||
            text.contains('pasta') ||
            text.contains('burger') ||
            text.contains('fast food');
      case 'south_indian':
        return text.contains('south indian') ||
            text.contains('dosa') ||
            text.contains('idli') ||
            text.contains('uttapam') ||
            text.contains('sambhar');
      case 'cafe_dessert':
        return rest.tags.contains('Cafe') ||
            text.contains('cafe') ||
            text.contains('coffee') ||
            text.contains('bakery') ||
            text.contains('bistro') ||
            text.contains('dessert') ||
            text.contains('waffle') ||
            text.contains('cake');
      case 'continental':
        return text.contains('continental') ||
            text.contains('mediterranean') ||
            text.contains('european') ||
            text.contains('modern indian') ||
            text.contains('fine dining');
      case 'pubs_bars':
        return rest.tags.contains('Pub & Drinks') ||
            rest.tags.contains('Nightlife') ||
            text.contains('pub') ||
            text.contains('bar') ||
            text.contains('brew') ||
            text.contains('lounge');
      default:
        return true;
    }
  }

  bool _isNameMatch(Restaurant rest, List<String> tokens) {
    if (tokens.isEmpty) return true;
    final nameText = RestaurantMerger.normalizeSearchText('${rest.name} ${rest.aliases.join(" ")}');
    return tokens.every((tok) => nameText.contains(tok));
  }

  double _relevanceScore(Restaurant r, List<String> queryTokens) {
    double s = r.maxDiscountPercentage * 0.7;
    s += r.platformOffers.length * 7.5;
    s += r.rating * 5.0;
    if (r.distanceKm > 0) {
      s -= (r.distanceKm * 1.8).clamp(0.0, 28.0);
    }
    if (queryTokens.isNotEmpty && _isNameMatch(r, queryTokens)) {
      s += 200.0;
    }
    if (_vegMode.isActiveOnDate(DateTime.now()) && _isStrictPureVeg(r)) {
      s += 12.0;
    }
    return s;
  }

  void _applyFilters() {
    final cleanQuery = _searchController.text.trim().toLowerCase();
    final normQuery = RestaurantMerger.normalizeSearchText(_searchController.text);
    final tokens = normQuery.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final vegModeActive = _vegMode.isActiveOnDate(DateTime.now());

    List<Restaurant> candidates = [];
    final Set<String> seenIds = {};

    for (final rest in _allRestaurants) {
      if (tokens.isNotEmpty) {
        final searchableText = RestaurantMerger.normalizeSearchText(
          '${rest.name} ${rest.aliases.join(" ")} ${rest.cuisine} ${rest.area} ${rest.city} ${rest.tags.join(" ")} ${rest.platformOffers.keys.join(" ")}',
        );
        if (!tokens.every((token) => searchableText.contains(token))) continue;
      }
      if (seenIds.add(rest.id)) {
        candidates.add(rest);
      }
    }

    // Merge live cross-platform search results (includes Tier-2 dish/menu matches)
    if (cleanQuery.isNotEmpty &&
        _activeLiveSearchQuery.toLowerCase() == cleanQuery &&
        _liveSearchResults.isNotEmpty) {
      candidates = RestaurantMerger.mergeLists(candidates, _liveSearchResults);
      for (final r in candidates) {
        seenIds.add(r.id);
      }
    }

    // Include bookmarked spots from other searches/cities when filtering by Saved
    if (_filters.dealModes.contains('saved') && _savedRestaurants.isNotEmpty) {
      for (final savedRest in _savedRestaurants) {
        if (tokens.isNotEmpty) {
          final searchableText = RestaurantMerger.normalizeSearchText(
            '${savedRest.name} ${savedRest.aliases.join(" ")} ${savedRest.cuisine} ${savedRest.area} ${savedRest.city} ${savedRest.tags.join(" ")}',
          );
          if (!tokens.every((token) => searchableText.contains(token))) continue;
        }
        if (seenIds.add(savedRest.id)) {
          candidates.add(savedRest);
        }
      }
    }

    List<Restaurant> list = candidates.where((rest) {
      // 0. Zomato-style Veg Mode:
      // - pureVegOnly == false ("All restaurants") keeps 100% of restaurants intact!
      // - pureVegOnly == true ("Pure Veg restaurants only") filters strictly to Pure Veg.
      if (vegModeActive && _vegMode.pureVegOnly && !_isStrictPureVeg(rest)) {
        return false;
      }

      // 1. Deals & Booking Modes (AND across selected deal toggles)
      for (final mode in _filters.dealModes) {
        if (mode == 'saved' && !_savedIds.contains(rest.id)) return false;
        if (mode == 'open_now' &&
            rest.isOpenNow != true &&
            !rest.tags.any((t) => t.toLowerCase() == 'open now')) {
          return false;
        }
        if (mode == 'discount_25' && rest.maxDiscountPercentage < 25.0) return false;
        if (mode == 'discount_40' && rest.maxDiscountPercentage < 40.0) return false;
        if (mode == 'discount_50' && rest.maxDiscountPercentage < 50.0) return false;
        if (mode == 'prebook' &&
            !rest.tags.contains('Pre-book') &&
            !rest.platformOffers.values.any((o) => o.preBook.percentage > 0)) {
          return false;
        }
        if (mode == 'walkin' &&
            !rest.tags.contains('Walk-in') &&
            !rest.platformOffers.values.any((o) => o.walkIn.percentage > 0)) {
          return false;
        }
        if (mode == 'prime' &&
            !rest.tags.any((t) => t.toLowerCase().contains('prime')) &&
            !rest.platformOffers.containsKey('eazydiner')) {
          return false;
        }
      }

      // 2. Minimum Rating & Max Distance (unknown ratings excluded when filter active)
      if (_filters.minRating != null && (rest.rating <= 0 || rest.rating < _filters.minRating!)) {
        return false;
      }
      if (_filters.maxDistanceKm != null && rest.distanceKm > _filters.maxDistanceKm!) {
        return false;
      }

      // 3. Cost for Two (OR across selected cost brackets)
      if (_filters.costBuckets.isNotEmpty) {
        final cost = rest.priceForTwo;
        final matchesCost = _filters.costBuckets.any((bucket) {
          if (bucket == 'budget') return cost > 0 && cost < 1000.0;
          if (bucket == 'mid') return cost >= 1000.0 && cost <= 2000.0;
          if (bucket == 'luxury') return cost >= 2000.0;
          return true;
        });
        if (!matchesCost) return false;
      }

      // 4. Dietary preferences (OR across selected dietary filters)
      if (_filters.dietary.isNotEmpty) {
        if (!_filters.dietary.any((d) => _matchesDietary(rest, d))) return false;
      }

      // 5. Drinks, Seating & Experience Vibes (OR across selected vibes)
      if (_filters.vibes.isNotEmpty) {
        if (!_filters.vibes.any((v) => _matchesVibe(rest, v))) return false;
      }

      // 6. Cuisines (OR across selected cuisines)
      if (_filters.cuisines.isNotEmpty) {
        if (!_filters.cuisines.any((c) => _matchesCuisine(rest, c))) return false;
      }

      return true;
    }).toList();

    // Comparator inside each tier (Tier 1 name matches always stay above Tier 2 menu/dish matches!)
    int compareRestaurants(Restaurant a, Restaurant b) {
      if (tokens.isNotEmpty) {
        final aName = _isNameMatch(a, tokens);
        final bName = _isNameMatch(b, tokens);
        if (aName != bName) return aName ? -1 : 1;
      }
      switch (_selectedSort) {
        case 'relevance':
          return _relevanceScore(b, tokens).compareTo(_relevanceScore(a, tokens));
        case 'discount':
          final cmp = b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
          if (cmp != 0) return cmp;
          return a.distanceKm.compareTo(b.distanceKm);
        case 'distance':
          final da = a.distanceKm > 0 ? a.distanceKm : 999.0;
          final db = b.distanceKm > 0 ? b.distanceKm : 999.0;
          final cmp = da.compareTo(db);
          if (cmp != 0) return cmp;
          return b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
        case 'rating_desc':
          final cmp = b.rating.compareTo(a.rating);
          if (cmp != 0) return cmp;
          return b.reviewsCount.compareTo(a.reviewsCount);
        case 'price_asc':
          final pa = a.priceForTwo > 0 ? a.priceForTwo : 99999.0;
          final pb = b.priceForTwo > 0 ? b.priceForTwo : 99999.0;
          final cmp = pa.compareTo(pb);
          if (cmp != 0) return cmp;
          return b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
        case 'price_desc':
          final pa = a.priceForTwo > 0 ? a.priceForTwo : 0.0;
          final pb = b.priceForTwo > 0 ? b.priceForTwo : 0.0;
          final cmp = pb.compareTo(pa);
          if (cmp != 0) return cmp;
          return b.rating.compareTo(a.rating);
        default:
          return 0;
      }
    }

    list.sort(compareRestaurants);

    setState(() {
      _filteredRestaurants = list;
    });
  }

  String _formatDistance(double km) {
    if (km <= 0) return '';
    if (km < 1.0) {
      final meters = (km * 1000).round();
      return '$meters m away';
    }
    if (km == km.roundToDouble()) {
      return '${km.toInt()} km away';
    }
    return '${km.toStringAsFixed(1)} km away';
  }

  void _openRestaurant(Restaurant restaurant) async {
    HapticFeedback.lightImpact();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveCompareScreen(
          restaurantId: restaurant.id,
          restaurantName: restaurant.name,
          restaurantEmoji: restaurant.iconEmoji,
          restaurantArea: restaurant.area,
          restaurantCity: restaurant.city,
          userLat: _userLat,
          userLng: _userLng,
          restaurantLat: restaurant.lat,
          restaurantLng: restaurant.lng,
          restaurant: restaurant,
        ),
      ),
    );
    _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final dinecash = _accounts['swiggy']?.availableCredits ?? 0.0;
    final eazyPoints = _accounts['eazydiner']?.availableCredits ?? 0.0;
    final districtCredits = _accounts['district']?.availableCredits ?? 0.0;
    final magicCredits = _accounts['magicpin']?.availableCredits ?? 0.0;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: _showLocationPickerSheet,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isCustomLocation ? Icons.pin_drop_rounded : Icons.location_on,
                      color: const Color(0xFF0D8F4F),
                      size: 16,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        _currentLocation,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: Color(0xFF0D8F4F)),
                    if (_isDetectingLocation) ...[
                      const SizedBox(width: 6),
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0D8F4F)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Text(
              () {
                String? ageLabel;
                if (_restaurantsUpdatedAt != null) {
                  final dt = _restaurantsUpdatedAt!;
                  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
                  final min = dt.minute.toString().padLeft(2, '0');
                  final ampm = dt.hour < 12 ? 'AM' : 'PM';
                  ageLabel = '$hour12:$min $ampm';
                }
                if (_refreshFailed && _allRestaurants.isNotEmpty) {
                  return 'Refresh failed • showing saved list${ageLabel != null ? ' ($ageLabel)' : ''}';
                }
                if (_showingCachedRestaurants && ageLabel != null) {
                  return 'Cached $ageLabel • refreshing offers...';
                }
                return _isCustomLocation
                    ? 'Selected location • Tap above to change'
                    : 'Tap location to change • Comparing 4 platforms';
              }(),
              style: TextStyle(
                fontSize: 11,
                color: _refreshFailed && _allRestaurants.isNotEmpty
                    ? (isDark ? Colors.amber.shade300 : Colors.orange.shade800)
                    : (isDark ? Colors.white60 : Colors.black54),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_location_alt_outlined),
            tooltip: 'Change Location',
            onPressed: _showLocationPickerSheet,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings & Accounts',
            onPressed: () async {
              HapticFeedback.lightImpact();
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ConnectedAccountsScreen(
                    onAccountsUpdated: _loadData,
                  ),
                ),
              );
              _loadData();
            },
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Modern Search Bar (with Mic) + Veg Mode Toggle (Zomato-style)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 14, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          onChanged: _onSearchChanged,
                          textInputAction: TextInputAction.search,
                          onSubmitted: _handleSearchSubmit,
                          decoration: InputDecoration(
                            hintText: 'Search restaurant or dish (e.g. burger)...',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_searchController.text.isNotEmpty)
                                  IconButton(
                                    icon: const Icon(Icons.clear, size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      _onSearchChanged('');
                                    },
                                  ),
                                VoiceSearchButton(
                                  controller: _searchController,
                                  tooltip: 'Speak restaurant or food item',
                                  onTranscript: (text, {required isFinal}) {
                                    _onSearchChanged(text);
                                    if (isFinal && text.length >= 2) {
                                      _triggerLiveSearch(text);
                                    }
                                  },
                                ),
                              ],
                            ),
                            filled: true,
                            fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: () async {
                          HapticFeedback.selectionClick();
                          final updated = await showVegModeBottomSheet(
                            context,
                            current: _vegMode,
                          );
                          if (updated != null && mounted) {
                            await VegModeStorage.save(updated);
                            setState(() => _vegMode = updated);
                            if (updated.pureVegOnly) unawaited(_ensurePureVegLoaded());
                            _applyFilters();
                          }
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'VEG\nMODE',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 9,
                                height: 1.05,
                                fontWeight: FontWeight.w900,
                                color: _vegMode.isActiveOnDate(DateTime.now())
                                    ? const Color(0xFF0D8F4F)
                                    : (isDark ? Colors.white70 : Colors.black87),
                              ),
                            ),
                            const SizedBox(height: 2),
                            SizedBox(
                              height: 24,
                              width: 40,
                              child: FittedBox(
                                fit: BoxFit.contain,
                                child: Switch.adaptive(
                                  value: _vegMode.isActiveOnDate(DateTime.now()),
                                  activeTrackColor: const Color(0xFF0D8F4F),
                                  onChanged: (turnOn) async {
                                    HapticFeedback.selectionClick();
                                    if (turnOn) {
                                      final updated = await showVegModeBottomSheet(
                                        context,
                                        current: _vegMode,
                                      );
                                      if (updated != null && mounted) {
                                        await VegModeStorage.save(updated);
                                        setState(() => _vegMode = updated);
                                        if (updated.pureVegOnly) unawaited(_ensurePureVegLoaded());
                                        _applyFilters();
                                      }
                                    } else {
                                      final off = _vegMode.copyWith(enabled: false);
                                      await VegModeStorage.save(off);
                                      if (!mounted) return;
                                      setState(() => _vegMode = off);
                                      _applyFilters();
                                    }
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // Official Platform Session Status Strip ("X/4 platforms connected")
                ConnectedStatusStrip(
                  onTap: () async {
                    HapticFeedback.lightImpact();
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ConnectedAccountsScreen(
                          onAccountsUpdated: _loadData,
                        ),
                      ),
                    );
                    _loadData();
                  },
                ),

                // User Credits Quick Bar
                if (dinecash > 0 || eazyPoints > 0 || districtCredits > 0 || magicCredits > 0)
                  InkWell(
                    onTap: () async {
                      HapticFeedback.lightImpact();
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ConnectedAccountsScreen(
                            onAccountsUpdated: _loadData,
                          ),
                        ),
                      );
                      _loadData();
                    },
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0D8F4F).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF0D8F4F).withValues(alpha: 0.2),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.wallet, color: Color(0xFF0D8F4F), size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  if (dinecash > 0)
                                    _buildCreditChip('DineCash', dinecash, const Color(0xFFFC8019)),
                                  if (dinecash > 0 && (eazyPoints > 0 || districtCredits > 0 || magicCredits > 0))
                                    const SizedBox(width: 8),
                                  if (eazyPoints > 0)
                                    _buildCreditChip('EazyPoints', eazyPoints, const Color(0xFFE94B3C)),
                                  if (eazyPoints > 0 && (districtCredits > 0 || magicCredits > 0))
                                    const SizedBox(width: 8),
                                  if (districtCredits > 0)
                                    _buildCreditChip('District', districtCredits, const Color(0xFFE23744)),
                                  if (districtCredits > 0 && magicCredits > 0)
                                    const SizedBox(width: 8),
                                  if (magicCredits > 0)
                                    _buildCreditChip('Magicpin', magicCredits, const Color(0xFF8A2BE2)),
                                ],
                              ),
                            ),
                          ),
                          const Icon(Icons.chevron_right, size: 16, color: Colors.grey),
                        ],
                      ),
                    ),
                  ),

                // Compact Sort & Filters Action Bar (District / Swiggy Dineout / EazyDiner style)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Sort Button
                        OutlinedButton.icon(
                          onPressed: _openSortSheet,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _selectedSort != 'relevance'
                                ? const Color(0xFF0D8F4F)
                                : (isDark ? Colors.white : Colors.black87),
                            backgroundColor: _selectedSort != 'relevance'
                                ? const Color(0xFF0D8F4F).withValues(alpha: 0.1)
                                : (isDark ? const Color(0xFF1E1E1E) : Colors.white),
                            side: BorderSide(
                              color: _selectedSort != 'relevance'
                                  ? const Color(0xFF0D8F4F)
                                  : Colors.grey.withValues(alpha: 0.35),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.swap_vert_rounded, size: 16),
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _selectedSort == 'relevance'
                                    ? 'Sort'
                                    : (DiscoveryFilters.sortLabels[_selectedSort] ?? 'Sort'),
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(width: 2),
                              const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Filters Button
                        OutlinedButton.icon(
                          onPressed: _openFiltersSheet,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: !_filters.isEmpty
                                ? const Color(0xFF0D8F4F)
                                : (isDark ? Colors.white : Colors.black87),
                            backgroundColor: !_filters.isEmpty
                                ? const Color(0xFF0D8F4F).withValues(alpha: 0.1)
                                : (isDark ? const Color(0xFF1E1E1E) : Colors.white),
                            side: BorderSide(
                              color: !_filters.isEmpty
                                  ? const Color(0xFF0D8F4F)
                                  : Colors.grey.withValues(alpha: 0.35),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.tune_rounded, size: 16),
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text(
                                'Filters',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                              if (_filters.activeCount > 0) ...[
                                const SizedBox(width: 5),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0D8F4F),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '${_filters.activeCount}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // List / Map View Toggle
                        OutlinedButton.icon(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            setState(() => _showMapView = !_showMapView);
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _showMapView
                                ? const Color(0xFF0D8F4F)
                                : (isDark ? Colors.white : Colors.black87),
                            backgroundColor: _showMapView
                                ? const Color(0xFF0D8F4F).withValues(alpha: 0.1)
                                : (isDark ? const Color(0xFF1E1E1E) : Colors.white),
                            side: BorderSide(
                              color: _showMapView
                                  ? const Color(0xFF0D8F4F)
                                  : Colors.grey.withValues(alpha: 0.35),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: Icon(
                            _showMapView ? Icons.view_list_rounded : Icons.map_outlined,
                            size: 16,
                          ),
                          label: Text(
                            _showMapView ? 'List' : 'Map',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        ),

                        // Removable Active Filter Chips
                        for (final chip in _filters.activeChips) ...[
                          const SizedBox(width: 6),
                          InputChip(
                            label: Text(chip.label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                            deleteIcon: const Icon(Icons.close_rounded, size: 14),
                            onDeleted: () {
                              HapticFeedback.selectionClick();
                              setState(() => _filters = _filters.removeChip(chip.group, chip.key));
                              _applyFilters();
                            },
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            backgroundColor: const Color(0xFF0D8F4F).withValues(alpha: 0.12),
                            side: BorderSide(color: const Color(0xFF0D8F4F).withValues(alpha: 0.3)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                // Active Filter Status / Results Count
                if ((_allRestaurants.isNotEmpty || _filteredRestaurants.isNotEmpty || _isLiveSearching || _isPureVegLoading) &&
                    (_searchController.text.trim().isNotEmpty ||
                        !_filters.isEmpty ||
                        _selectedSort != 'relevance' ||
                        _vegMode.isActiveOnDate(DateTime.now())))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.filter_alt_outlined,
                          size: 14,
                          color: Color(0xFF0D8F4F),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _isLiveSearching && _filteredRestaurants.isEmpty
                              ? 'Searching live platforms...'
                              : '${_filteredRestaurants.length} ${_filteredRestaurants.length == 1 ? "restaurant" : "restaurants"} found',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark ? Colors.white70 : Colors.black87,
                          ),
                        ),
                        if (_vegMode.isActiveOnDate(DateTime.now())) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () async {
                              final updated = await showVegModeBottomSheet(context, current: _vegMode);
                              if (updated != null && mounted) {
                                await VegModeStorage.save(updated);
                                setState(() => _vegMode = updated);
                                if (updated.pureVegOnly) unawaited(_ensurePureVegLoaded());
                                _applyFilters();
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0D8F4F).withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                _vegMode.pureVegOnly ? 'Veg: Pure Veg Only' : 'Veg Mode On',
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF0D8F4F),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (_searchController.text.trim().isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'for "${_searchController.text.trim()}"',
                              style: const TextStyle(
                                fontSize: 12,
                                fontStyle: FontStyle.italic,
                                color: Color(0xFF0D8F4F),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                        const Spacer(),
                        InkWell(
                          onTap: () {
                            HapticFeedback.mediumImpact();
                            _searchDebounce?.cancel();
                            _searchController.clear();
                            _liveSearchResults = [];
                            _activeLiveSearchQuery = '';
                            _isLiveSearching = false;
                            _filters = DiscoveryFilters.empty;
                            _selectedSort = 'relevance';
                            _applyFilters();
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Text(
                              'Reset',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0D8F4F),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                if (_isLiveSearching || _isPureVegLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                    child: LinearProgressIndicator(
                      minHeight: 2,
                      color: Color(0xFF0D8F4F),
                    ),
                  ),

                // Restaurant List or Interactive Map Radar View
                Expanded(
                  child: _showMapView
                      ? NearbyMapView(
                          restaurants: _filteredRestaurants,
                          userLat: _userLat,
                          userLng: _userLng,
                          onOpenRestaurant: _openRestaurant,
                        )
                      : RefreshIndicator(
                          onRefresh: _refreshActiveLocation,
                          color: const Color(0xFF0D8F4F),
                          child: _buildRestaurantListView(isDark),
                        ),
                ),
              ],
            ),
    );
  }

  Widget _buildRestaurantListView(bool isDark) {
    final query = _searchController.text.trim();

    // Loading State with Shimmer Skeleton (only when not actively searching)
    if (_isDetectingLocation && _allRestaurants.isEmpty && query.isEmpty) {
      return const ShimmerSkeletonLoading();
    }

    // Location Failed & Empty
    if (_allRestaurants.isEmpty && _locationFailed && query.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 60),
          const Icon(Icons.location_off_rounded, size: 56, color: Colors.grey),
          const SizedBox(height: 16),
          const Center(
            child: Text(
              'Location Access Needed',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              'Enable GPS or choose any city/neighborhood manually to view nearby dining offers.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: isDark ? Colors.white60 : Colors.black54),
            ),
          ),
          const SizedBox(height: 24),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              FilledButton.icon(
                onPressed: _showLocationPickerSheet,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0D8F4F),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
                icon: const Icon(Icons.search_rounded),
                label: const Text('Choose Location'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  _refreshActiveLocation();
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
                icon: const Icon(Icons.refresh),
                label: const Text('Retry GPS'),
              ),
            ],
          ),
        ],
      );
    }

    // Live Search Loading State when query has no local matches yet
    if (_filteredRestaurants.isEmpty && query.isNotEmpty && _isLiveSearching) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(28),
        children: [
          const SizedBox(height: 60),
          const Center(
            child: CircularProgressIndicator(color: Color(0xFF0D8F4F)),
          ),
          const SizedBox(height: 20),
          Center(
            child: Text(
              'Searching "$query"...',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              'Finding matching outlets on Swiggy Dineout, District, EazyDiner & Magicpin',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: isDark ? Colors.white60 : Colors.black54),
            ),
          ),
        ],
      );
    }

    // No search results matching query
    if (_filteredRestaurants.isEmpty) {
      if (query.isNotEmpty) {
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 40),
            Center(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D8F4F).withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.storefront_rounded, size: 48, color: Color(0xFF0D8F4F)),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Text(
                'Compare "$query"',
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: Text(
                'Not listed in your nearby results? Search across all 4 platforms or open direct comparison for "$query"!',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: isDark ? Colors.white60 : Colors.black54,
                ),
              ),
            ),
            const SizedBox(height: 22),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: () => _handleSearchSubmit(query),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF0D8F4F),
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.compare_arrows_rounded),
                  label: Text(
                    'Compare "$query" Now',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    _activeLiveSearchQuery = '';
                    _triggerLiveSearch(query);
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.search),
                  label: const Text('Retry Live Search'),
                ),
              ],
            ),
          ],
        );
      }

      final isSavedCategory = _filters.dealModes.contains('saved') && _filters.activeCount == 1;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          Icon(
            isSavedCategory ? Icons.favorite_border_rounded : Icons.restaurant_menu,
            size: 52,
            color: isSavedCategory ? const Color(0xFFE23744) : Colors.grey,
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              isSavedCategory ? 'No saved spots yet' : 'No restaurants match these filters',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Center(
              child: Text(
                isSavedCategory
                    ? 'Tap the heart icon on any restaurant to save it to your dining wishlist'
                    : 'Try clearing some filters or adjusting your sort criteria',
                textAlign: TextAlign.center,
                style: TextStyle(color: isDark ? Colors.white54 : Colors.black45),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: FilledButton.icon(
              onPressed: () {
                setState(() => _filters = DiscoveryFilters.empty);
                _applyFilters();
              },
              icon: const Icon(Icons.explore_outlined, size: 18),
              label: Text(isSavedCategory ? 'Explore Nearby Deals' : 'Clear All Filters'),
            ),
          ),
        ],
      );
    }

    final hasExactMatch = query.isEmpty ||
        _filteredRestaurants.any((r) => r.name.toLowerCase() == query.toLowerCase());
    final showCompareFooter = query.isNotEmpty && !hasExactMatch;
    final topSteals = (query.isEmpty && _filters.isEmpty && (_selectedSort == 'relevance' || _selectedSort == 'distance'))
        ? (_filteredRestaurants
                .where((r) => r.maxDiscountPercentage >= 15.0 || r.isTrending)
                .toList()
              ..sort((a, b) {
                final cmp = b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
                if (cmp != 0) return cmp;
                return b.rating.compareTo(a.rating);
              }))
            .take(6)
            .toList()
        : <Restaurant>[];
    final showSpotlight = topSteals.isNotEmpty;
    final listOffset = showSpotlight ? 1 : 0;

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _filteredRestaurants.length + listOffset + (showCompareFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (showSpotlight && index == 0) {
          return _buildTopStealsCarousel(topSteals, isDark);
        }
        final restIndex = index - listOffset;
        if (restIndex == _filteredRestaurants.length && showCompareFooter) {
          return Container(
            margin: const EdgeInsets.only(top: 4, bottom: 12),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF0D8F4F), Color(0xFF087A42)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0D8F4F).withValues(alpha: 0.3),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _handleSearchSubmit(query),
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.compare_arrows_rounded, color: Colors.white, size: 22),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Compare "$query" directly',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Check live prices on District, Swiggy, EazyDiner & Magicpin',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios, color: Colors.white70, size: 16),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        final restaurant = _filteredRestaurants[restIndex];
        return _buildRestaurantCard(restaurant);
      },
    );
  }

  Widget _buildTopStealsCarousel(List<Restaurant> steals, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14, top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_fire_department_rounded, size: 18, color: Color(0xFFF59E0B)),
              const SizedBox(width: 6),
              const Text(
                "Today's Top Steals",
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2),
              ),
              const Spacer(),
              InkWell(
                onTap: () {
                  setState(() {
                    _filters = _filters.copyWith(
                      dealModes: {..._filters.dealModes, 'discount_25'},
                    );
                  });
                  _applyFilters();
                },
                borderRadius: BorderRadius.circular(12),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    'All 25%+ Deals →',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0D8F4F),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 172,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: steals.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final rest = steals[i];
                final directPct = rest.maxDirectDiscountPercentage.toInt();
                final pct = directPct > 0 ? directPct : rest.maxDiscountPercentage.toInt();
                final isVoucherOnly = directPct <= 0 && pct > 0;
                final isSaved = _savedIds.contains(rest.id);
                final accent = RestaurantRepository.cuisineColor(rest.cuisine);
                return SizedBox(
                  width: 218,
                  child: InkWell(
                    onTap: () => _openRestaurant(rest),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1A2229) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: const Color(0xFF0D8F4F).withValues(alpha: isDark ? 0.35 : 0.22),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              RestaurantImageBox(
                                imageUrl: rest.imageUrl,
                                emoji: rest.iconEmoji,
                                accentColor: accent,
                                width: 218,
                                height: 84,
                                borderRadius: BorderRadius.zero,
                              ),
                              Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Colors.black.withValues(alpha: 0.35),
                                        Colors.transparent,
                                        Colors.black.withValues(alpha: 0.45),
                                      ],
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                    ),
                                  ),
                                ),
                              ),
                              if (pct > 0)
                                Positioned(
                                  top: 8,
                                  left: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: isVoucherOnly
                                          ? const Color(0xFF8A2BE2)
                                          : const Color(0xFF0D8F4F),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      isVoucherOnly ? 'UP TO $pct% VCH' : 'UP TO $pct% OFF',
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned(
                                top: 6,
                                right: 6,
                                child: GestureDetector(
                                  onTap: () => _toggleBookmark(rest),
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: const BoxDecoration(
                                      color: Colors.black45,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      isSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                      size: 16,
                                      color: isSaved ? const Color(0xFFE23744) : Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    rest.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    rest.area.isNotEmpty ? rest.area : rest.cuisine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark ? Colors.white60 : Colors.black54,
                                    ),
                                  ),
                                  const Spacer(),
                                  Row(
                                    children: [
                                      if (rest.rating > 0) ...[
                                        const Icon(Icons.star_rounded, size: 13, color: Color(0xFFF59E0B)),
                                        const SizedBox(width: 2),
                                        Text(
                                          rest.rating.toStringAsFixed(1),
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                        ),
                                      ],
                                      const Spacer(),
                                      if (rest.priceForTwo > 0)
                                        Text(
                                          '₹${rest.priceForTwo.toInt()} for 2',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: isDark ? Colors.white70 : Colors.black54,
                                          ),
                                        )
                                      else if (rest.distanceKm > 0)
                                        Text(
                                          _formatDistance(rest.distanceKm),
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: isDark ? Colors.white60 : Colors.black54,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreditChip(String label, double amount, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '$label: ₹${amount.toStringAsFixed(0)}',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }

  Widget _buildRestaurantCard(Restaurant restaurant) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gradientColor = RestaurantRepository.cuisineColor(restaurant.cuisine);
    final cardPhotos = <String>{
      if (restaurant.imageUrl != null && restaurant.imageUrl!.startsWith('http')) restaurant.imageUrl!,
      ...restaurant.galleryImages.where((u) => u.startsWith('http')),
    }.toList();
    final hasPhoto = cardPhotos.isNotEmpty;
    final isSaved = _savedIds.contains(restaurant.id);
    final directPct = restaurant.maxDirectDiscountPercentage.toInt();
    final maxPct = directPct > 0 ? directPct : restaurant.maxDiscountPercentage.toInt();
    final isVoucherOnly = directPct <= 0 && maxPct > 0;
    final rawSearch = _searchController.text.trim();
    final searchNorm = RestaurantMerger.normalizeSearchText(rawSearch);
    final searchTokens = searchNorm.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final isNameHit = rawSearch.length < 2 || searchTokens.isEmpty || _isNameMatch(restaurant, searchTokens);
    final displayMeta = RestaurantDisplayHelpers.resolveDisplayTitle(
      restaurant: restaurant,
      rawQuery: rawSearch,
      isNameMatch: isNameHit,
    );
    final showCuisineBadge = RestaurantDisplayHelpers.shouldShowCuisineMatchBadge(
      restaurant: restaurant,
      rawQuery: rawSearch,
      isNameMatch: isNameHit,
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: (isDark ? Colors.black : Colors.grey).withValues(alpha: 0.12),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Swipeable Photo Carousel Header (swipe left/right across all venue photos right on Home)
            if (hasPhoto)
              CardPhotoCarousel(
                images: cardPhotos,
                emoji: restaurant.iconEmoji,
                accentColor: gradientColor,
                height: 156,
                onTap: () => _openRestaurant(restaurant),
                topLeftBadge: maxPct > 0
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isVoucherOnly
                              ? const Color(0xFF8A2BE2)
                              : const Color(0xFF0D8F4F),
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                        ),
                        child: Text(
                          isVoucherOnly ? 'UP TO $maxPct% VCH' : 'UP TO $maxPct% OFF',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.2,
                          ),
                        ),
                      )
                    : null,
                topRightOverlay: InkWell(
                  onTap: () => _toggleBookmark(restaurant),
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: const BoxDecoration(
                      color: Colors.black45,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                      size: 18,
                      color: isSaved ? const Color(0xFFE23744) : Colors.white,
                    ),
                  ),
                ),
                bottomContent: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayMeta.title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 16.5,
                              shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            restaurant.cuisine,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 12,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (restaurant.rating > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0D8F4F),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              restaurant.rating.toStringAsFixed(1),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 2),
                            const Icon(Icons.star, color: Colors.white, size: 10),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              )
            else
              InkWell(
                onTap: () => _openRestaurant(restaurant),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        gradientColor,
                        gradientColor.withValues(alpha: 0.8),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          restaurant.iconEmoji,
                          style: const TextStyle(fontSize: 24),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayMeta.title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              restaurant.cuisine,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 12,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      InkWell(
                        onTap: () => _toggleBookmark(restaurant),
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            isSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                            size: 20,
                            color: isSaved ? const Color(0xFFE23744) : Colors.white70,
                          ),
                        ),
                      ),
                      if (restaurant.rating > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0D8F4F),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                restaurant.rating.toStringAsFixed(1),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(width: 2),
                              const Icon(Icons.star, color: Colors.white, size: 10),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            // Bottom Details & Platform Offer Preview
            InkWell(
              onTap: () => _openRestaurant(restaurant),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.place_outlined, size: 14, color: isDark ? Colors.white60 : Colors.black54),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                restaurant.area.isNotEmpty ? restaurant.area : 'Nearby',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isDark ? Colors.white60 : Colors.black54,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (displayMeta.otherAliases.isNotEmpty)
                                Text(
                                  'Also: ${displayMeta.otherAliases.join(', ')}',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: Color(0xFF0D8F4F),
                                    fontWeight: FontWeight.w600,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        if (restaurant.isOpenNow != null) ...[
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: restaurant.isOpenNow!
                                  ? const Color(0xFF0D8F4F).withValues(alpha: 0.12)
                                  : Colors.red.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: restaurant.isOpenNow!
                                        ? const Color(0xFF0D8F4F)
                                        : Colors.redAccent,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  restaurant.isOpenNow! ? 'Open' : 'Closed',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: restaurant.isOpenNow!
                                        ? const Color(0xFF0D8F4F)
                                        : Colors.redAccent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (restaurant.priceForTwo > 0) ...[
                          Container(
                            margin: EdgeInsets.only(right: restaurant.distanceKm > 0 ? 6 : 0),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.07)
                                  : Colors.black.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '₹${restaurant.priceForTwo.toInt()} for 2',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.white70 : Colors.black87,
                              ),
                            ),
                          ),
                        ],
                        if (restaurant.distanceKm > 0) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.navigation_outlined, size: 11, color: Color(0xFF0D8F4F)),
                                const SizedBox(width: 2),
                                Text(
                                  RestaurantDisplayHelpers.formatDistanceWithCity(
                                    restaurant.distanceKm,
                                    restaurant.city,
                                    _formatDistance(restaurant.distanceKm),
                                    area: restaurant.area,
                                  ),
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (restaurant.maxDiscountPercentage > 0) ...[
                      const SizedBox(height: 6),
                      RestaurantDealSummaryRow(restaurant: restaurant),
                    ],
                    if (showCuisineBadge)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '🍽️ Serves "$rawSearch" • Menu & cuisine match',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.deepOrangeAccent,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),
                    const Divider(height: 1),
                    const SizedBox(height: 8),
                    // 4 Platform Icons Bar + Compare Action
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                _buildPlatformBadge(
                                  () {
                                    final dist = restaurant.platformOffers['district'];
                                    final w = dist?.walkIn.percentage ?? 0.0;
                                    final b = dist?.preBook.percentage ?? 0.0;
                                    if (w > 0) return 'District ${w.toInt()}%';
                                    if (b > 0) return 'District ${b.toInt()}%';
                                    return 'District';
                                  }(),
                                  const Color(0xFFE23744),
                                ),
                                const SizedBox(width: 4),
                                _buildPlatformBadge(
                                  () {
                                    final sw = restaurant.platformOffers['swiggy'];
                                    final w = sw?.walkIn.percentage ?? 0.0;
                                    final b = sw?.preBook.percentage ?? 0.0;
                                    if (w > 0) return 'Swiggy ${w.toInt()}%';
                                    if (b > 0) return 'Swiggy ${b.toInt()}%';
                                    return 'Swiggy';
                                  }(),
                                  const Color(0xFFFC8019),
                                ),
                                const SizedBox(width: 4),
                                _buildPlatformBadge(
                                  () {
                                    final ez = restaurant.platformOffers['eazydiner'];
                                    final w = ez?.walkIn.percentage ?? 0.0;
                                    final b = ez?.preBook.percentage ?? 0.0;
                                    if (w > 0) return 'EazyDiner ${w.toInt()}%';
                                    if (b > 0) return 'EazyDiner ${b.toInt()}%';
                                    return 'EazyDiner';
                                  }(),
                                  const Color(0xFFE94B3C),
                                ),
                                const SizedBox(width: 4),
                                _buildPlatformBadge(
                                  () {
                                    final mp = restaurant.platformOffers['magicpin'];
                                    final w = mp?.walkIn.percentage ?? 0.0;
                                    final isVch = mp?.walkIn.isVoucher ?? false;
                                    final b = mp?.preBook.percentage ?? 0.0;
                                    if (b > 0) return 'Magicpin ${b.toInt()}%';
                                    if (w > 0) {
                                      return isVch ? 'Magicpin ${w.toInt()}% Vch' : 'Magicpin ${w.toInt()}%';
                                    }
                                    return 'Magicpin';
                                  }(),
                                  const Color(0xFF8A2BE2),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Row(
                          children: [
                            Text(
                              'Compare',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.arrow_forward_ios,
                              size: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlatformBadge(String name, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.3), width: 0.5),
      ),
      child: Text(
        name,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}

class _LocationPickerSheet extends StatefulWidget {
  final bool isCustomLocation;
  final String currentLocation;
  final double? currentLat;
  final double? currentLng;
  final List<({String displayName, double lat, double lng})> recentLocations;
  final Future<void> Function() onUseGps;
  final Future<void> Function(LocationSearchResult loc) onSelectLocation;

  const _LocationPickerSheet({
    required this.isCustomLocation,
    required this.currentLocation,
    required this.currentLat,
    required this.currentLng,
    required this.recentLocations,
    required this.onUseGps,
    required this.onSelectLocation,
  });

  @override
  State<_LocationPickerSheet> createState() => _LocationPickerSheetState();
}

class _LocationPickerSheetState extends State<_LocationPickerSheet> {
  final TextEditingController _locController = TextEditingController();
  Timer? _debounce;
  bool _isSearching = false;
  List<LocationSearchResult> _results = [];

  static const List<String> _popularPlaces = [
    'Connaught Place, Delhi',
    'Hauz Khas, Delhi',
    'Saket, New Delhi',
    'Gurugram',
    'Noida',
    'Faridabad',
    'Indiranagar, Bengaluru',
    'Bandra West, Mumbai',
    'Pune',
    'Hyderabad',
    'Goa',
  ];

  @override
  void dispose() {
    _debounce?.cancel();
    _locController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    final clean = value.trim();
    _debounce?.cancel();
    if (clean.length < 2) {
      setState(() {
        _results = [];
        _isSearching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _runSearch(clean));
  }

  Future<void> _runSearch(String query) async {
    final clean = query.trim();
    if (clean.length < 2) return;
    setState(() => _isSearching = true);
    final hits = await NearbyService.searchLocations(
      clean,
      biasLat: widget.currentLat,
      biasLng: widget.currentLng,
    );
    if (!mounted || _locController.text.trim() != clean) return;
    setState(() {
      _results = hits;
      _isSearching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final viewInsets = MediaQuery.of(context).viewInsets;

    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Select Location',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Show nearby restaurants anywhere in India',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            // Location Search Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _locController,
                onChanged: _onQueryChanged,
                onSubmitted: _runSearch,
                textInputAction: TextInputAction.search,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'Search area, city or landmark (e.g. Sector 126 Noida)...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_locController.text.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _locController.clear();
                            _onQueryChanged('');
                          },
                        ),
                      VoiceSearchButton(
                        controller: _locController,
                        tooltip: 'Speak area or city name',
                        onTranscript: (text, {required isFinal}) {
                          _onQueryChanged(text);
                          if (isFinal && text.length >= 2) {
                            _runSearch(text);
                          }
                        },
                      ),
                    ],
                  ),
                  filled: true,
                  fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Switch to Live GPS Card
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: InkWell(
                onTap: () {
                  Navigator.pop(context);
                  widget.onUseGps();
                },
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D8F4F).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFF0D8F4F).withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.my_location, color: Color(0xFF0D8F4F), size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Use Current GPS Location',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0D8F4F),
                                fontSize: 14,
                              ),
                            ),
                            Text(
                              !widget.isCustomLocation
                                  ? 'Currently active (${widget.currentLocation})'
                                  : 'Auto-detect via device GPS',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: isDark ? Colors.white60 : Colors.black54,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (!widget.isCustomLocation)
                        const Icon(Icons.check_circle, color: Color(0xFF0D8F4F), size: 18),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            if (_isSearching)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: LinearProgressIndicator(minHeight: 2, color: Color(0xFF0D8F4F)),
              ),

            Expanded(
              child: _locController.text.trim().length >= 2
                  ? (_results.isEmpty && !_isSearching
                      ? Center(
                          child: Text(
                            'No matching places found for "${_locController.text.trim()}"',
                            style: const TextStyle(color: Colors.grey),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          itemCount: _results.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final item = _results[idx];
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                              leading: CircleAvatar(
                                backgroundColor: const Color(0xFF0D8F4F).withValues(alpha: 0.12),
                                radius: 18,
                                child: const Icon(Icons.location_on_outlined, color: Color(0xFF0D8F4F), size: 18),
                              ),
                              title: Text(item.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                              subtitle: Text(
                                item.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                              onTap: () {
                                Navigator.pop(context);
                                widget.onSelectLocation(item);
                              },
                            );
                          },
                        ))
                  : ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      children: [
                        if (widget.recentLocations.isNotEmpty) ...[
                          const Text(
                            'RECENT LOCATIONS',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.6),
                          ),
                          const SizedBox(height: 6),
                          ...widget.recentLocations.map(
                            (r) => ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                              leading: const Icon(Icons.history, size: 18, color: Colors.grey),
                              title: Text(r.displayName, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                              trailing: widget.isCustomLocation && widget.currentLocation == r.displayName
                                  ? const Icon(Icons.check_circle, color: Color(0xFF0D8F4F), size: 16)
                                  : null,
                              onTap: () {
                                Navigator.pop(context);
                                widget.onSelectLocation(
                                  LocationSearchResult(
                                    title: r.displayName.split(',').first.trim(),
                                    subtitle: r.displayName,
                                    displayName: r.displayName,
                                    lat: r.lat,
                                    lng: r.lng,
                                    isAreaBoundary: true,
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        const Text(
                          'POPULAR AREAS & CITIES',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.6),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: _popularPlaces.map((place) {
                            return ActionChip(
                              avatar: const Icon(Icons.place_outlined, size: 15, color: Color(0xFF0D8F4F)),
                              label: Text(place, style: const TextStyle(fontSize: 12)),
                              onPressed: () {
                                _locController.text = place;
                                _locController.selection = TextSelection.fromPosition(
                                  TextPosition(offset: place.length),
                                );
                                _runSearch(place);
                              },
                            );
                          }).toList(),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
