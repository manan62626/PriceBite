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
import '../services/nearby_service.dart';
import '../services/offer_service.dart';
import '../services/restaurant_cache_service.dart';
import '../widgets/shimmer_skeleton.dart';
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

  String _selectedCategory = 'All';
  String _selectedSort = 'distance'; // Default is 📍 Nearest! ('distance', 'discount', 'rating', 'price')
  String _currentLocation = 'Detecting location...';
  bool _isDetectingLocation = true;
  bool _locationFailed = false;
  bool _isCustomLocation = false;
  double? _userLat;
  double? _userLng;

  Timer? _searchDebounce;
  bool _isLiveSearching = false;
  String _activeLiveSearchQuery = '';
  List<Restaurant> _liveSearchResults = [];

  List<Restaurant> _allRestaurants = [];
  List<Restaurant> _filteredRestaurants = [];

  static const List<String> _categories = [
    'All',
    '🔥 Best Deals (25%+)',
    '📅 Pre-book Deals',
    '🚶 Walk-in Offers',
    '🍛 North Indian',
    '🍜 Chinese & Asian',
    '🍕 Fast Food & Pizza',
    '🥘 South Indian',
    '☕ Cafes & Desserts',
    '🍻 Pubs & Bars',
  ];

  Map<String, PlatformAccount> _accounts = {};
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadData();
    _loadCacheAndDetect();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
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
    if (mounted) {
      setState(() {
        _isDetectingLocation = true;
        _locationFailed = false;
      });
    }
    try {
      final resolvedDisplay = displayNameOverride != null && displayNameOverride.trim().isNotEmpty
          ? displayNameOverride.trim()
          : (await NearbyService.getAreaDetails(lat, lng)).displayName;
      final places = await NearbyService.fetchNearbyRestaurants(lat: lat, lng: lng);

      if (mounted) {
        setState(() {
          _userLat = lat;
          _userLng = lng;
          _currentLocation = resolvedDisplay;
          _allRestaurants = places;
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
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isDetectingLocation = false;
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
    await RestaurantCacheService.saveSelectedLocation(
      displayName: loc.displayName,
      lat: loc.lat,
      lng: loc.lng,
    );
    if (!mounted) return;
    setState(() {
      _isCustomLocation = true;
      _userLat = loc.lat;
      _userLng = loc.lng;
      _currentLocation = loc.displayName;
      _allRestaurants = [];
      _filteredRestaurants = [];
      _liveSearchResults = [];
      _activeLiveSearchQuery = '';
      _isDetectingLocation = true;
      _locationFailed = false;
      _isLoading = false;
    });
    await _loadRestaurantsAtCoordinates(
      loc.lat,
      loc.lng,
      displayNameOverride: loc.displayName,
    );
  }

  Future<void> _useCurrentGpsLocation() async {
    await RestaurantCacheService.clearSelectedLocation();
    if (!mounted) return;
    setState(() {
      _isCustomLocation = false;
      _currentLocation = 'Detecting location...';
      _allRestaurants = [];
      _filteredRestaurants = [];
      _liveSearchResults = [];
      _activeLiveSearchQuery = '';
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
    if (_allRestaurants.isEmpty) {
      setState(() {
        _isDetectingLocation = true;
        _locationFailed = false;
      });
    } else {
      setState(() {
        _isDetectingLocation = true;
      });
    }

    try {
      final pos = await NearbyService.getCurrentPosition(forceFresh: forceFresh);
      if (pos != null) {
        if (_isCustomLocation) return; // User switched to custom location while GPS resolved
        _userLat = pos.latitude;
        _userLng = pos.longitude;
        final areaDetails = await NearbyService.getAreaDetails(pos.latitude, pos.longitude);
        final places = await NearbyService.fetchNearbyRestaurants(
          lat: pos.latitude,
          lng: pos.longitude,
        );

        if (mounted && !_isCustomLocation) {
          setState(() {
            _currentLocation = areaDetails.displayName;
            _allRestaurants = places;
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
          return;
        }
      }
    } catch (_) {}

    if (mounted) {
      setState(() {
        if (_allRestaurants.isEmpty) {
          _currentLocation = 'Location unavailable';
          _locationFailed = true;
        }
        _isLoading = false;
        _isDetectingLocation = false;
      });
    }
  }

  Future<void> _loadData() async {
    final accs = await AccountStorageService.loadAccounts();
    if (mounted) {
      setState(() {
        _accounts = accs;
        _isLoading = false;
      });
    }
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
    refLat ??= 28.6139;
    refLng ??= 77.2090;

    try {
      final results = await NearbyService.searchRestaurants(
        trimmed,
        userLat: refLat,
        userLng: refLng,
      );
      if (!mounted) return;
      if (_searchController.text.trim().toLowerCase() != trimmed.toLowerCase()) return;
      setState(() {
        _liveSearchResults = results;
        _isLiveSearching = false;
      });
      _applyFilters();
    } catch (_) {
      if (mounted && _searchController.text.trim().toLowerCase() == trimmed.toLowerCase()) {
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
          content: Text('🔗 Linked ${link.site.label} for $name! Opening comparison...'),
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

  void _onCategorySelected(String category) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedCategory = category;
    });
    _applyFilters();
  }

  void _applyFilters() {
    final cleanQuery = _searchController.text.trim().toLowerCase();
    final tokens = cleanQuery.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

    final List<Restaurant> candidates = [];
    final Set<String> seenIds = {};

    for (final rest in _allRestaurants) {
      if (tokens.isNotEmpty) {
        final searchableText =
            '${rest.name} ${rest.cuisine} ${rest.area} ${rest.city} ${rest.tags.join(" ")} ${rest.platformOffers.keys.join(" ")}'
                .toLowerCase();
        if (!tokens.every((token) => searchableText.contains(token))) continue;
      }
      if (seenIds.add(rest.id)) {
        candidates.add(rest);
      }
    }

    // Merge live cross-platform search results (e.g. "anardana delhi" or "toit bangalore")
    if (cleanQuery.isNotEmpty &&
        _activeLiveSearchQuery.toLowerCase() == cleanQuery &&
        _liveSearchResults.isNotEmpty) {
      for (final liveRest in _liveSearchResults) {
        if (!seenIds.add(liveRest.id)) continue;
        final isDuplicateBranch = candidates.any((existing) {
          if (existing.name.toLowerCase() != liveRest.name.toLowerCase()) return false;
          if (existing.lat != null &&
              existing.lng != null &&
              liveRest.lat != null &&
              liveRest.lng != null) {
            return Geolocator.distanceBetween(
                  existing.lat!,
                  existing.lng!,
                  liveRest.lat!,
                  liveRest.lng!,
                ) <=
                1200;
          }
          return existing.area.toLowerCase() == liveRest.area.toLowerCase();
        });
        if (!isDuplicateBranch) {
          candidates.add(liveRest);
        }
      }
    }

    List<Restaurant> list = candidates.where((rest) {
      // Category & Cuisine Filter
      if (_selectedCategory == 'All') return true;
      if (_selectedCategory == '🔥 Best Deals (25%+)') return rest.maxDiscountPercentage >= 25.0;
      if (_selectedCategory == '📅 Pre-book Deals') {
        return rest.tags.contains('Pre-book') ||
            rest.platformOffers.values.any((o) => o.preBook.percentage > 0);
      }
      if (_selectedCategory == '🚶 Walk-in Offers') {
        return rest.tags.contains('Walk-in') ||
            rest.platformOffers.values.any((o) => o.walkIn.percentage > 0);
      }
      if (_selectedCategory == '🍛 North Indian') {
        final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
        return text.contains('north indian') ||
            text.contains('punjabi') ||
            text.contains('thali') ||
            text.contains('mughlai') ||
            text.contains('tandoor');
      }
      if (_selectedCategory == '🍜 Chinese & Asian') {
        final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
        return text.contains('chinese') ||
            text.contains('asian') ||
            text.contains('noodles') ||
            text.contains('dim sum') ||
            text.contains('momos') ||
            text.contains('oriental');
      }
      if (_selectedCategory == '🍕 Fast Food & Pizza') {
        final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
        return text.contains('fast food') ||
            text.contains('pizza') ||
            text.contains('burger') ||
            text.contains('sandwich') ||
            text.contains('roll') ||
            text.contains('wrap') ||
            text.contains('street food');
      }
      if (_selectedCategory == '🥘 South Indian') {
        final text = '${rest.name} ${rest.cuisine} ${rest.tags.join(" ")}'.toLowerCase();
        return text.contains('south indian') ||
            text.contains('dosa') ||
            text.contains('idli') ||
            text.contains('uttapam') ||
            text.contains('vada') ||
            text.contains('sambhar');
      }
      if (_selectedCategory == '☕ Cafes & Desserts') {
        final text = '${rest.name} ${rest.cuisine} ${rest.area} ${rest.tags.join(" ")}'.toLowerCase();
        return rest.tags.contains('Cafe') ||
            text.contains('cafe') ||
            text.contains('coffee') ||
            text.contains('bakery') ||
            text.contains('bistro') ||
            text.contains('tea') ||
            text.contains('dessert') ||
            text.contains('waffle') ||
            text.contains('ice cream') ||
            text.contains('cake');
      }
      if (_selectedCategory == '🍻 Pubs & Bars') {
        final text = '${rest.name} ${rest.cuisine} ${rest.area} ${rest.tags.join(" ")}'.toLowerCase();
        return rest.tags.contains('Pub & Drinks') ||
            rest.tags.contains('Nightlife') ||
            text.contains('pub') ||
            text.contains('bar') ||
            text.contains('brew') ||
            text.contains('club') ||
            text.contains('lounge') ||
            text.contains('beer') ||
            text.contains('nightlife');
      }

      return true;
    }).toList();

    // Apply Sorting
    switch (_selectedSort) {
      case 'discount':
        list.sort((a, b) {
          final cmp = b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
          if (cmp != 0) return cmp;
          return a.distanceKm.compareTo(b.distanceKm);
        });
        break;
      case 'distance':
        list.sort((a, b) {
          final da = a.distanceKm > 0 ? a.distanceKm : 999.0;
          final db = b.distanceKm > 0 ? b.distanceKm : 999.0;
          final cmp = da.compareTo(db);
          if (cmp != 0) return cmp;
          return b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
        });
        break;
      case 'rating':
        list.sort((a, b) {
          final cmp = b.rating.compareTo(a.rating);
          if (cmp != 0) return cmp;
          return b.reviewsCount.compareTo(a.reviewsCount);
        });
        break;
      case 'price':
        list.sort((a, b) {
          final pa = a.priceForTwo > 0 ? a.priceForTwo : 9999.0;
          final pb = b.priceForTwo > 0 ? b.priceForTwo : 9999.0;
          final cmp = pa.compareTo(pb);
          if (cmp != 0) return cmp;
          return b.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
        });
        break;
    }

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
              _isCustomLocation
                  ? 'Selected location • Tap above to change'
                  : 'Tap location to change • Comparing 4 platforms',
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white60 : Colors.black54,
              ),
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
            icon: const Icon(Icons.account_balance_wallet_outlined),
            tooltip: 'Connected Accounts & Credits',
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
                // Modern Search Bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: TextField(
                    controller: _searchController,
                    onChanged: _onSearchChanged,
                    textInputAction: TextInputAction.search,
                    onSubmitted: _handleSearchSubmit,
                    decoration: InputDecoration(
                      hintText: 'Search restaurants or city (e.g. Anardana Delhi)...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                _onSearchChanged('');
                              },
                            )
                          : IconButton(
                              icon: const Icon(Icons.content_paste_rounded, size: 18),
                              tooltip: 'Paste link',
                              onPressed: () async {
                                final data = await Clipboard.getData('text/plain');
                                if (data?.text != null && data!.text!.trim().isNotEmpty) {
                                  _searchController.text = data.text!.trim();
                                  _onSearchChanged(data.text!.trim());
                                }
                              },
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

                // Smart Sorting Pills Row
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 2),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                          margin: const EdgeInsets.only(right: 6),
                          decoration: BoxDecoration(
                            color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.tune_rounded, size: 13, color: isDark ? Colors.white60 : Colors.black54),
                              const SizedBox(width: 4),
                              Text(
                                'SORT',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: isDark ? Colors.white60 : Colors.black54,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _buildSortChip('discount', '⚡ Highest Discount', isDark),
                        const SizedBox(width: 6),
                        _buildSortChip('distance', '📍 Nearest', isDark),
                        const SizedBox(width: 6),
                        _buildSortChip('rating', '⭐ Top Rated', isDark),
                        const SizedBox(width: 6),
                        _buildSortChip('price', '₹ Cost (Low)', isDark),
                      ],
                    ),
                  ),
                ),

                // Category & Cuisine Chips Filter
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Row(
                    children: _categories.map((category) {
                      final isSelected = _selectedCategory == category;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilterChip(
                          label: Text(category),
                          selected: isSelected,
                          selectedColor: const Color(0xFF0D8F4F).withValues(alpha: 0.2),
                          checkmarkColor: const Color(0xFF0D8F4F),
                          labelStyle: TextStyle(
                            color: isSelected
                                ? const Color(0xFF0D8F4F)
                                : (isDark ? Colors.white70 : Colors.black87),
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            fontSize: 12,
                          ),
                          onSelected: (_) => _onCategorySelected(category),
                        ),
                      );
                    }).toList(),
                  ),
                ),

                // Active Filter Status / Results Count
                if ((_allRestaurants.isNotEmpty || _filteredRestaurants.isNotEmpty || _isLiveSearching) &&
                    (_searchController.text.trim().isNotEmpty || _selectedCategory != 'All' || _selectedSort != 'distance'))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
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
                            _selectedCategory = 'All';
                            _selectedSort = 'distance';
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

                if (_isLiveSearching)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                    child: LinearProgressIndicator(
                      minHeight: 2,
                      color: Color(0xFF0D8F4F),
                    ),
                  ),

                // Restaurant List
                Expanded(
                  child: RefreshIndicator(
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

      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          const Icon(Icons.restaurant_menu, size: 48, color: Colors.grey),
          const SizedBox(height: 12),
          Center(
            child: Text(
              'No restaurants found in this category',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              'Try selecting another category or searching above',
              style: TextStyle(color: isDark ? Colors.white54 : Colors.black45),
            ),
          ),
        ],
      );
    }

    final hasExactMatch = query.isEmpty ||
        _filteredRestaurants.any((r) => r.name.toLowerCase() == query.toLowerCase());
    final showCompareFooter = query.isNotEmpty && !hasExactMatch;

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _filteredRestaurants.length + (showCompareFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _filteredRestaurants.length && showCompareFooter) {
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

        final restaurant = _filteredRestaurants[index];
        return _buildRestaurantCard(restaurant);
      },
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

  Widget _buildSortChip(String sortKey, String label, bool isDark) {
    final isSelected = _selectedSort == sortKey;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        if (_selectedSort != sortKey) {
          setState(() {
            _selectedSort = sortKey;
          });
          _applyFilters();
        }
      },
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFF0D8F4F)
              : (isDark ? const Color(0xFF1E1E1E) : Colors.grey.shade200),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected
                ? const Color(0xFF0D8F4F)
                : (isDark ? Colors.white12 : Colors.black12),
            width: 1,
          ),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: const Color(0xFF0D8F4F).withValues(alpha: 0.35),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSelected) ...[
              const Icon(Icons.check, size: 12, color: Colors.white),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected
                    ? Colors.white
                    : (isDark ? Colors.white70 : Colors.black87),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRestaurantCard(Restaurant restaurant) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gradientColor = RestaurantRepository.cuisineColor(restaurant.cuisine);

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
        child: InkWell(
          onTap: () => _openRestaurant(restaurant),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Rich Styled Cuisine Header Banner
              Container(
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
                            restaurant.name,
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
                    const SizedBox(width: 8),
                    // Rating Badge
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
                            restaurant.rating > 0 ? restaurant.rating.toString() : '4.3',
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
                ),
              ),

              // Bottom Details & Platform Offer Preview
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.place_outlined, size: 14, color: isDark ? Colors.white60 : Colors.black54),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            restaurant.area.isNotEmpty ? restaurant.area : 'Nearby',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white60 : Colors.black54,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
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
                                  _formatDistance(restaurant.distanceKm),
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
                      () {
                        final dist = restaurant.platformOffers['district'];
                        final sw = restaurant.platformOffers['swiggy'];
                        final ez = restaurant.platformOffers['eazydiner'];
                        final mp = restaurant.platformOffers['magicpin'];

                        final ezW = ez?.walkIn.percentage ?? 0.0;
                        final ezB = ez?.preBook.percentage ?? 0.0;
                        final mpW = mp?.walkIn.percentage ?? 0.0;
                        final mpB = mp?.preBook.percentage ?? 0.0;
                        final swW = sw?.walkIn.percentage ?? 0.0;
                        final swB = sw?.preBook.percentage ?? 0.0;
                        final distW = dist?.walkIn.percentage ?? 0.0;
                        final distB = dist?.preBook.percentage ?? 0.0;

                        final ezMax = ezW > ezB ? ezW : ezB;
                        final mpMax = mpW > mpB ? mpW : mpB;
                        final swMax = swW > swB ? swW : swB;
                        final distMax = distW > distB ? distW : distB;

                        double topDisc = 0.0;
                        String dealText = '';
                        Color dealColor = const Color(0xFF0D8F4F);

                        if (ezMax > topDisc) {
                          topDisc = ezMax;
                          dealText = ezW > 0 && ezB > ezW
                              ? 'Save ${ezW.toInt()}% PayEazy • Up to ${ezB.toInt()}% Pre-book'
                              : 'Save ${ezMax.toInt()}% • EazyDiner';
                          dealColor = const Color(0xFFE94B3C);
                        }
                        if (mpMax > topDisc) {
                          topDisc = mpMax;
                          dealText = mpW > 0 && mpB > mpW
                              ? 'Save ${mpW.toInt()}% Magicpin • Up to ${mpB.toInt()}% Pre-book'
                              : 'Save ${mpMax.toInt()}% • Magicpin';
                          dealColor = const Color(0xFF8A2BE2);
                        }
                        if (swMax > topDisc) {
                          topDisc = swMax;
                          dealText = swW > 0 && swB > swW
                              ? 'Save ${swW.toInt()}% SwiggyPay • Up to ${swB.toInt()}% Pre-book'
                              : 'Save ${swMax.toInt()}% • Swiggy Dineout';
                          dealColor = const Color(0xFFFC8019);
                        }
                        if (distMax > topDisc) {
                          topDisc = distMax;
                          dealText = distW > 0 && distB > distW
                              ? 'Save ${distW.toInt()}% District • Up to ${distB.toInt()}% Pre-book'
                              : 'Save ${distMax.toInt()}% • District Dining';
                          dealColor = const Color(0xFFE23744);
                        }

                        final activeCount = (ezMax > 0 ? 1 : 0) + (mpMax > 0 ? 1 : 0) + (swMax > 0 ? 1 : 0) + (distMax > 0 ? 1 : 0);
                        if (activeCount >= 2) {
                          final deals = [
                            if (distMax > 0) (name: 'District', pct: distMax.toInt(), color: const Color(0xFFE23744)),
                            if (swMax > 0) (name: 'Swiggy', pct: swMax.toInt(), color: const Color(0xFFFC8019)),
                            if (ezMax > 0) (name: 'EazyDiner', pct: ezMax.toInt(), color: const Color(0xFFE94B3C)),
                            if (mpMax > 0) (name: 'Magicpin', pct: mpMax.toInt(), color: const Color(0xFF8A2BE2)),
                          ]..sort((a, b) => b.pct.compareTo(a.pct));

                          if (deals.length >= 2) {
                            dealText = 'Save ${deals[0].pct}% ${deals[0].name} • ${deals[1].pct}% ${deals[1].name}';
                            dealColor = deals[0].color;
                          }
                        }

                        if (dealText.isEmpty) {
                          dealText = 'Save ${restaurant.maxDiscountPercentage.toInt()}% • Dining Offer';
                          dealColor = const Color(0xFF0D8F4F);
                        }

                        return Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: dealColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: dealColor.withValues(alpha: 0.3), width: 0.5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.bolt, size: 12, color: dealColor),
                                  const SizedBox(width: 3),
                                  Text(
                                    dealText,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.bold,
                                      color: dealColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      }(),
                    ],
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
                                    final b = mp?.preBook.percentage ?? 0.0;
                                    if (w > 0) return 'Magicpin ${w.toInt()}%';
                                    if (b > 0) return 'Magicpin ${b.toInt()}%';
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
            ],
          ),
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
                  hintText: 'Search area, city or landmark (e.g. Hauz Khas Delhi)...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _locController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _locController.clear();
                            _onQueryChanged('');
                          },
                        )
                      : null,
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
