import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../core/pricing.dart';
import '../core/state.dart';
import '../models/dine_out_quote.dart';
import '../models/saved_dine_out_comparison.dart';
import '../services/account_storage_service.dart';
import '../services/app_launcher_service.dart';
import '../services/history_storage_service.dart';
import '../services/nearby_service.dart';
import '../services/offer_service.dart';
import 'link_platforms_screen.dart';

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
  });

  @override
  State<LiveCompareScreen> createState() => _LiveCompareScreenState();
}

class _LiveCompareScreenState extends State<LiveCompareScreen> {
  final OfferService _offerService = OfferService();
  final HistoryStorageService _historyService = const HistoryStorageService();
  final TextEditingController _billController = TextEditingController(text: '1500');

  Mode _mode = Mode.walkin;
  List<QuoteResult> _quotes = [];
  bool _isLoading = false;
  bool _hasFetched = false;
  String? _fetchError;
  bool _hasLinks = false;
  final Set<String> _recordedDeals = {};
  String _selectedCard = 'all';
  bool _hasEazyDinerPrime = false;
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
    _checkLinks();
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
    if (settings.cards.isEmpty) {
      _selectedCard = 'none';
    } else if (settings.cards.contains('all') || settings.cards.contains('any')) {
      _selectedCard = 'all';
    } else {
      _selectedCard = settings.cards.first.toLowerCase();
    }
    _hasEazyDinerPrime = settings.hasEazyDinerPrime;
    await _ensureLocation();
    final links = await _offerService.loadLinks(widget.restaurantId);
    if (mounted) setState(() => _hasLinks = links.isNotEmpty);
    _fetchQuotes();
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

  void _onCardSelected(String cardKey) async {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedCard = cardKey;
    });
    final settings = await _offerService.loadSettings();
    if (cardKey == 'none') {
      settings.cards = [];
    } else if (cardKey == 'all') {
      settings.cards = ['all'];
    } else {
      settings.cards = [cardKey];
    }
    await _offerService.saveSettings(settings);
    _fetchQuotes();
  }

  Widget _buildCardChip(String label, String cardKey, IconData icon) {
    final isSelected = _selectedCard == cardKey;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        selected: isSelected,
        showCheckmark: false,
        avatar: Icon(
          icon,
          size: 13,
          color: isSelected ? Colors.white : const Color(0xFF0D8F4F),
        ),
        label: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color: isSelected ? Colors.white : (isDark ? Colors.white70 : Colors.black87),
          ),
        ),
        selectedColor: const Color(0xFF0D8F4F),
        backgroundColor: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.05),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isSelected ? const Color(0xFF0D8F4F) : (isDark ? Colors.white24 : Colors.grey.withValues(alpha: 0.3)),
            width: 0.8,
          ),
        ),
        onSelected: (_) {
          HapticFeedback.selectionClick();
          _onCardSelected(cardKey);
        },
      ),
    );
  }

  Future<void> _fetchQuotes() async {
    final bill = double.tryParse(_billController.text) ?? 0.0;
    if (bill <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a bill amount first')),
      );
      return;
    }
    setState(() {
      _isLoading = true;
      _fetchError = null;
    });
    try {
      final coords = await _ensureLocation();
      final results = await _offerService.getRankedQuotes(
        restaurantId: widget.restaurantId,
        bill: bill,
        mode: _mode,
        restaurantName: widget.restaurantName,
        lat: coords?.lat ?? _resolvedLat,
        lng: coords?.lng ?? _resolvedLng,
        locationHint: _locationHint,
        hasExactBranchCoords: _hasExactBranchCoords,
      );
      final updatedLinks = await _offerService.loadLinks(widget.restaurantId);
      if (mounted) {
        setState(() {
          _quotes = results;
          _hasLinks = updatedLinks.isNotEmpty;
          _isLoading = false;
          _hasFetched = true;
        });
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

  Future<void> _openLinkScreen() async {
    await _ensureLocation();
    if (!mounted) return;
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => LinkPlatformsScreen(
          restaurantId: widget.restaurantId,
          restaurantName: _parsedRestaurantQuery ?? widget.restaurantName,
          swiggyCity: _swiggyCity,
          eazyCitySlug: _eazyCitySlug,
        ),
      ),
    );
    if (result == true || mounted) await _checkLinks();
  }

  Future<void> _launchApp(Site site) async {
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
            content: Text('Opening search for "${widget.restaurantName}" on ${style.name}...'),
            backgroundColor: style.color,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      await _searchOnPlatform(site);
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
        if (_mode == Mode.booking && isNumericId) {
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
    await AppLauncherService.openPlatformPayBill(
      context: context,
      platformName: style.name,
      deepLinkUrl: deepLink,
      webFallbackUrl: webFallback,
    );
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
            cashbackValue: item.credit,
          );
        })
        .toList();

    final savedComp = SavedDineOutComparison(
      id: 'deal_${DateTime.now().millisecondsSinceEpoch}',
      restaurantName: widget.restaurantName,
      totalBill: q.bill,
      notEligibleAmount: 0.0,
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
            icon: Icon(_hasLinks ? Icons.link : Icons.add_link),
            tooltip: _hasLinks ? 'Platform Links Active' : 'Link Platform Pages',
            onPressed: _openLinkScreen,
          ),
        ],
      ),
      body: Column(
        children: [
          // Input Bar: Walkin vs Prebook toggle + Bill Input
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            color: Theme.of(context).colorScheme.surface,
            child: Column(
              children: [
                SegmentedButton<Mode>(
                  segments: const [
                    ButtonSegment(
                      value: Mode.walkin,
                      label: Text('🚶 Walk-in'),
                      icon: Icon(Icons.directions_walk, size: 16),
                    ),
                    ButtonSegment(
                      value: Mode.booking,
                      label: Text('📅 Pre-book'),
                      icon: Icon(Icons.calendar_today, size: 16),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (s) {
                    HapticFeedback.mediumImpact();
                    setState(() {
                      _mode = s.first;
                      _hasFetched = false;
                    });
                    _fetchQuotes();
                  },
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _billController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'))],
                        decoration: const InputDecoration(
                          labelText: 'Total Bill (incl. taxes)',
                          prefixText: '₹ ',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (_) => setState(() => _hasFetched = false),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: _isLoading
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              _fetchQuotes();
                            },
                      icon: _isLoading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.compare_arrows, size: 18),
                      label: const Text('Compare'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Bank Card Offer Stacking Row
                Row(
                  children: [
                    const Icon(Icons.credit_card, size: 14, color: Color(0xFF0D8F4F)),
                    const SizedBox(width: 5),
                    const Text(
                      'Bank Card Offer Stacking',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _selectedCard == 'none'
                            ? '(No card)'
                            : (_selectedCard == 'all' ? '(Best bank offer stacked)' : '(${_selectedCard.toUpperCase()} offer stacked)'),
                        style: TextStyle(fontSize: 10.5, color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildCardChip('All Cards', 'all', Icons.auto_awesome),
                      _buildCardChip('HDFC', 'hdfc', Icons.credit_card),
                      _buildCardChip('ICICI', 'icici', Icons.credit_card),
                      _buildCardChip('IndusInd', 'indusind', Icons.credit_card),
                      _buildCardChip('Axis', 'axis', Icons.credit_card),
                      _buildCardChip('Kotak', 'kotak', Icons.credit_card),
                      _buildCardChip('SBI', 'sbi', Icons.credit_card),
                      _buildCardChip('UPI', 'upi', Icons.account_balance),
                      _buildCardChip('No Card', 'none', Icons.close),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Main Comparison List
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Future<void> _searchOnPlatform(Site site) async {
    await _ensureLocation();
    if (!mounted) return;
    final cleanQuery = (_parsedRestaurantQuery != null && _parsedRestaurantQuery!.isNotEmpty)
        ? _parsedRestaurantQuery!
        : widget.restaurantName;
    final query = Uri.encodeComponent(cleanQuery);
    if (site == Site.magicpin) {
      await AppLauncherService.openPlatformPayBill(
        context: context,
        platformName: 'Magicpin',
        deepLinkUrl: 'magicpin://search?query=$query',
        webFallbackUrl: 'https://magicpin.in/search?query=$query',
      );
      return;
    }
    String url = '';
    switch (site) {
      case Site.swiggy:
        url = _swiggyCity.isNotEmpty
            ? 'https://www.swiggy.com/dineout/$_swiggyCity'
            : 'https://www.swiggy.com/dineout';
        break;
      case Site.district:
        url = 'https://www.district.in/search?tab=dining&q=$query';
        break;
      case Site.eazydiner:
        url = _eazyCitySlug.isNotEmpty
            ? 'https://www.eazydiner.com/$_eazyCitySlug/restaurants?q=$query'
            : 'https://www.eazydiner.com/search?q=$query';
        break;
      case Site.magicpin:
        url = 'magicpin://search?query=$query';
        break;
    }
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Future<void> _pastePlatformLink(Site site) async {
    try {
      final data = await Clipboard.getData('text/plain');
      final text = data?.text?.trim() ?? '';
      if (text.isNotEmpty) {
        final link = await _offerService.addLinkFromText(widget.restaurantId, text);
        if (link != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('${_styles[site]!.name} linked! ✓'),
              backgroundColor: const Color(0xFF0D8F4F),
              behavior: SnackBarBehavior.floating,
            ),
          );
          await _checkLinks();
          return;
        }
      }
    } catch (_) {}
    _openLinkScreen();
  }

  Widget _buildQuickFindCard(Site site) {
    final style = _styles[site]!;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: style.color.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(style.icon, color: style.color, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                style.name,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => _searchOnPlatform(site),
              style: OutlinedButton.styleFrom(
                foregroundColor: style.color,
                side: BorderSide(color: style.color.withValues(alpha: 0.5)),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              icon: const Icon(Icons.search, size: 14),
              label: const Text('Find', style: TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 8),
            IconButton(
              icon: const Icon(Icons.paste_rounded, size: 18),
              tooltip: 'Paste link for ${style.name}',
              color: const Color(0xFF0D8F4F),
              visualDensity: VisualDensity.compact,
              onPressed: () => _pastePlatformLink(site),
            ),
          ],
        ),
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
              'Searching District, Swiggy Dineout & EazyDiner...',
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
                    ? 'The saved link may be incorrect or outdated. Try re-linking this restaurant.'
                    : _fetchError!,
                style: const TextStyle(color: Colors.grey, fontSize: 13),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _openLinkScreen,
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('Re-link'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _fetchQuotes,
                    style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0D8F4F)),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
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
                  TextButton(
                    onPressed: _openLinkScreen,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Link URL', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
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
          const SizedBox(height: 16),
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.link, size: 18, color: Color(0xFF0D8F4F)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Link Live Pages for "${widget.restaurantName}"',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Tap Find to search in each app, copy the link from the share sheet, and tap Paste to verify exact real-time web offers:',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  const SizedBox(height: 12),
                  _buildQuickFindCard(Site.district),
                  _buildQuickFindCard(Site.swiggy),
                  _buildQuickFindCard(Site.eazydiner),
                  _buildQuickFindCard(Site.magicpin),
                ],
              ),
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

          // Actions
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => _launchApp(q.site),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF0D8F4F),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: Text('Open ${style.name}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: isUsed ? null : () {
                  HapticFeedback.mediumImpact();
                  _recordDealUsed(q);
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white70),
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: Icon(isUsed ? Icons.check_circle : Icons.bookmark_add_outlined, size: 16),
                label: Text(isUsed ? 'Recorded' : 'Used Deal', style: const TextStyle(fontSize: 12)),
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
                  child: Text(
                    style.name,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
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
                const Text('You Pay Now', style: TextStyle(fontWeight: FontWeight.bold)),
                Text(
                  '₹${q.payNow.round()}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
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

            // Card Action Buttons
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _launchApp(q.site),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: style.color,
                      side: BorderSide(color: style.color.withValues(alpha: 0.5)),
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: const Icon(Icons.open_in_new, size: 14),
                    label: Text('Open ${style.name}', style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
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
