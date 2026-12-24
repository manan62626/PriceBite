import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:url_launcher/url_launcher.dart';
import '../models/restaurant_deal.dart';
import '../theme/app_theme.dart';
import 'restaurant_thumbnail.dart';

class MapVenueCluster {
  final List<Restaurant> members;
  final double lat;
  final double lng;
  final double maxDiscount;

  const MapVenueCluster({
    required this.members,
    required this.lat,
    required this.lng,
    required this.maxDiscount,
  });

  Restaurant get lead => members.first;
  int get count => members.length;
  bool get isMulti => members.length > 1;
}

/// Google Maps–inspired full-bleed map view displaying nearby restaurants with
/// crisp zoom-safe tiles (up to zoom 20), Google-style light/dark palette,
/// spatial marker decluttering, mall pin clustering, blue GPS puck, floating controls,
/// and a swipeable bottom restaurant deck.
class NearbyMapView extends StatefulWidget {
  final List<Restaurant> restaurants;
  final double? userLat;
  final double? userLng;
  final ValueChanged<Restaurant> onOpenRestaurant;

  const NearbyMapView({
    super.key,
    required this.restaurants,
    required this.userLat,
    required this.userLng,
    required this.onOpenRestaurant,
  });

  /// Groups venues sharing the same mall/building coordinates (<= [radiusMeters])
  /// into single map clusters sorted with the highest-discount venue first.
  static List<MapVenueCluster> groupMallClusters(
    List<Restaurant> venues, {
    double radiusMeters = 75.0,
  }) {
    final valid = venues
        .where((r) => r.lat != null && r.lng != null && r.lat!.isFinite && r.lng!.isFinite)
        .toList();
    final buckets = <List<Restaurant>>[];
    for (final v in valid) {
      var placed = false;
      for (final b in buckets) {
        final anchor = b.first;
        final d = Geolocator.distanceBetween(anchor.lat!, anchor.lng!, v.lat!, v.lng!);
        if (d <= radiusMeters) {
          b.add(v);
          placed = true;
          break;
        }
      }
      if (!placed) {
        buckets.add([v]);
      }
    }
    return buckets.map((b) {
      final sorted = List<Restaurant>.from(b)
        ..sort((a, c) {
          final dCmp = c.maxDiscountPercentage.compareTo(a.maxDiscountPercentage);
          if (dCmp != 0) return dCmp;
          return c.rating.compareTo(a.rating);
        });
      final lead = sorted.first;
      return MapVenueCluster(
        members: sorted,
        lat: lead.lat!,
        lng: lead.lng!,
        maxDiscount: lead.maxDiscountPercentage,
      );
    }).toList();
  }

  @override
  State<NearbyMapView> createState() => _NearbyMapViewState();
}

class _NearbyMapViewState extends State<NearbyMapView> {
  static const double _minZoom = 4.0;
  static const double _maxZoom = 20.0;

  // Hue-preserving luminance inversion matrix for Google Maps Night Mode look on OSM tiles.
  static const List<double> _googleDarkTileMatrix = <double>[
    0.0837, -0.8209, -0.0828, 0, 224.0,
    -0.2443, -0.4929, -0.0828, 0, 229.0,
    -0.2443, -0.8209, 0.2452, 0, 236.0,
    0, 0, 0, 1, 0,
  ];

  // Subtle desaturation + brightening for crisp Google Maps daytime pastel palette on OSM tiles.
  static const List<double> _googleLightTileMatrix = <double>[
    0.5972, 0.3296, 0.0333, 0, 10.0,
    0.0980, 0.8288, 0.0333, 0, 11.0,
    0.0980, 0.3296, 0.5325, 0, 13.0,
    0, 0, 0, 1, 0,
  ];

  final MapController _mapController = MapController();
  final TileProvider _safeTileProvider = NetworkTileProvider(
    headers: {
      'User-Agent': 'PriceBite/1.0.6 (https://github.com/manan62626/PriceBite)',
    },
    silenceExceptions: true,
    attemptDecodeOfHttpErrorResponses: false,
    abortObsoleteRequests: true,
  );

  late final PageController _pageController;
  Restaurant? _selected;
  bool _programmaticPageMove = false;
  bool _disposed = false;
  bool _satelliteMode = false;
  double _zoom = 14.0;
  int _zoomBucket = 14;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 0.89);
  }

  @override
  void dispose() {
    _disposed = true;
    _pageController.dispose();
    _safeTileProvider.dispose();
    _mapController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant NearbyMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selected != null && !widget.restaurants.any((r) => r.id == _selected!.id)) {
      _selected = null;
    }
  }

  Future<void> _openInGoogleMaps(Restaurant r) async {
    final uri = (r.lat != null && r.lng != null)
        ? Uri.https('www.google.com', '/maps/search/', {
            'api': '1',
            'query': '${r.name}, ${r.area}',
            if (r.googlePlaceId != null && r.googlePlaceId!.isNotEmpty)
              'query_place_id': r.googlePlaceId!,
          })
        : Uri.https('www.google.com', '/maps/search/', {
            'api': '1',
            'query': '${r.name}, ${r.area}, ${r.city}',
          });
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  void _moveMap(double lat, double lng, [double? zoom]) {
    if (!mounted || _disposed || !lat.isFinite || !lng.isFinite) return;
    try {
      final rawZoom = zoom ?? _zoom;
      final targetZoom = (rawZoom.isFinite ? rawZoom : 14.0).clamp(_minZoom, _maxZoom);
      _zoom = targetZoom;
      _mapController.move(LatLng(lat, lng), targetZoom);
      final nextBucket = targetZoom.floor();
      if (nextBucket != _zoomBucket) {
        setState(() => _zoomBucket = nextBucket);
      }
    } catch (_) {}
  }

  void _selectRestaurant(
    Restaurant rest,
    int index, {
    bool scrollDeck = true,
    double? zoomOverride,
  }) {
    if (!mounted || _disposed) return;
    setState(() => _selected = rest);
    if (rest.lat != null && rest.lng != null) {
      _moveMap(rest.lat!, rest.lng!, zoomOverride);
    }
    if (scrollDeck && _pageController.hasClients) {
      _programmaticPageMove = true;
      _pageController
          .animateToPage(
            index,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() => _programmaticPageMove = false);
    }
  }

  String _formatDistanceKm(Restaurant rest, double centerLat, double centerLng) {
    final km = rest.distanceKm > 0
        ? rest.distanceKm
        : (rest.lat != null && rest.lng != null
            ? Geolocator.distanceBetween(centerLat, centerLng, rest.lat!, rest.lng!) / 1000.0
            : 0.0);
    if (km <= 0 || !km.isFinite) return '';
    return km < 1.0 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km';
  }

  ({String label, Color color})? _bestDealBadge(Restaurant rest) {
    var bestDirectPct = 0.0;
    var bestVoucherPct = 0.0;
    var bestDirectPlat = '';
    var bestVoucherPlat = '';
    var bestDirectColor = AppTheme.cheapestGreen;
    var bestVoucherColor = const Color(0xFF8A2BE2);
    const platMeta = <String, ({String name, Color color})>{
      'district': (name: 'District', color: Color(0xFFE23744)),
      'swiggy': (name: 'Swiggy', color: Color(0xFFFC8019)),
      'eazydiner': (name: 'EazyDiner', color: Color(0xFFE94B3C)),
      'magicpin': (name: 'Magicpin', color: Color(0xFF8A2BE2)),
    };
    for (final entry in rest.platformOffers.entries) {
      final meta = platMeta[entry.key];
      final platName = meta?.name ?? entry.value.platformName;
      final platColor = meta?.color ?? AppTheme.cheapestGreen;
      final wPct = entry.value.walkIn.percentage;
      final bPct = entry.value.preBook.percentage;
      final directMax = math.max(
        entry.value.walkIn.isVoucher ? 0.0 : wPct,
        entry.value.preBook.isVoucher ? 0.0 : bPct,
      );
      if (directMax > bestDirectPct) {
        bestDirectPct = directMax;
        bestDirectPlat = platName;
        bestDirectColor = platColor;
      }
      final vchMax = math.max(
        entry.value.walkIn.isVoucher ? wPct : 0.0,
        entry.value.preBook.isVoucher ? bPct : 0.0,
      );
      if (vchMax > bestVoucherPct) {
        bestVoucherPct = vchMax;
        bestVoucherPlat = platName;
        bestVoucherColor = platColor;
      }
    }
    if (bestDirectPct > 0) {
      final prefix = bestDirectPlat.isNotEmpty ? '$bestDirectPlat ' : '';
      return (label: '$prefix${bestDirectPct.round()}% OFF', color: bestDirectColor);
    }
    if (bestVoucherPct > 0) {
      final prefix = bestVoucherPlat.isNotEmpty ? '$bestVoucherPlat ' : '';
      return (label: '$prefix${bestVoucherPct.round()}% Vch', color: bestVoucherColor);
    }
    return null;
  }

  ({double x, double y}) _worldPixel(double lat, double lng, double zoom) {
    final clampedLat = lat.clamp(-85.0, 85.0);
    final sinLat = math.sin(clampedLat * math.pi / 180.0);
    final scale = 256.0 * math.pow(2.0, zoom);
    final x = (lng + 180.0) / 360.0 * scale;
    final y = (0.5 - math.log((1 + sinLat) / (1 - sinLat)) / (4 * math.pi)) * scale;
    return (x: x, y: y);
  }

  /// De-crowds overlapping nearby venues on the canvas: highest-deal / selected
  /// restaurants keep full Google Maps–style discount pills, while tightly stacked
  /// neighbors collapse into compact dots until the user zooms closer.
  Set<String> _computeFullPillIds(List<Restaurant> venues, Restaurant selected, double zoom) {
    final ordered = <({Restaurant rest, int idx, double px, double py})>[];
    for (var i = 0; i < venues.length; i++) {
      final r = venues[i];
      if (r.lat == null || r.lng == null) continue;
      final p = _worldPixel(r.lat!, r.lng!, zoom);
      ordered.add((rest: r, idx: i, px: p.x, py: p.y));
    }

    ordered.sort((a, b) {
      if (a.rest.id == selected.id) return -1;
      if (b.rest.id == selected.id) return 1;
      final dCmp = b.rest.maxDiscountPercentage.compareTo(a.rest.maxDiscountPercentage);
      if (dCmp != 0) return dCmp;
      return b.rest.rating.compareTo(a.rest.rating);
    });

    final minDistSq = zoom >= 17.0 ? (34.0 * 34.0) : (zoom >= 15.0 ? (48.0 * 48.0) : (62.0 * 62.0));
    final placed = <({double px, double py})>[];
    final fullIds = <String>{};

    for (final item in ordered) {
      if (item.rest.id == selected.id) {
        fullIds.add(item.rest.id);
        placed.add((px: item.px, py: item.py));
        continue;
      }
      var tooClose = false;
      for (final p in placed) {
        final dx = item.px - p.px;
        final dy = item.py - p.py;
        if ((dx * dx + dy * dy) < minDistSq) {
          tooClose = true;
          break;
        }
      }
      if (!tooClose) {
        fullIds.add(item.rest.id);
        placed.add((px: item.px, py: item.py));
      }
    }
    return fullIds;
  }

  Widget _buildFullPillMarker({
    required Restaurant rest,
    required bool isSelected,
    required bool isDark,
    required VoidCallback onTap,
    String? labelOverride,
    String? selectedSubtitleOverride,
  }) {
    final directMax = rest.maxDirectDiscountPercentage.round();
    final anyMax = rest.maxDiscountPercentage.round();
    final isVoucherOnly = directMax <= 0 && anyMax > 0;
    final maxDisc = directMax > 0 ? directMax : anyMax;
    final shortLabel = labelOverride ??
        (maxDisc > 0
            ? (isVoucherOnly ? '$maxDisc% Vch' : '$maxDisc% OFF')
            : (rest.rating > 0 ? '★ ${rest.rating.toStringAsFixed(1)}' : 'Dine'));
    final pillBg = isSelected
        ? AppTheme.cheapestGreen
        : (isDark ? const Color(0xFF1E252D) : Colors.white);
    final pillFg = isSelected
        ? Colors.white
        : (isDark ? Colors.white : const Color(0xFF202124));
    final dotColor = isSelected
        ? Colors.white
        : (maxDisc >= 20 ? AppTheme.cheapestGreen : const Color(0xFFE94B3C));

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: isSelected ? 10 : 8,
              vertical: isSelected ? 5 : 4,
            ),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isSelected
                    ? Colors.white
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.16)
                        : Colors.black.withValues(alpha: 0.08)),
                width: isSelected ? 1.8 : 0.9,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isSelected ? 0.36 : 0.18),
                  blurRadius: isSelected ? 10 : 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    shortLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isSelected ? 11.5 : 10.5,
                      fontWeight: FontWeight.w700,
                      color: pillFg,
                      height: 1.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Transform.translate(
            offset: const Offset(0, -1),
            child: CustomPaint(
              size: const Size(10, 5),
              painter: _PinPointerPainter(color: pillBg),
            ),
          ),
          if (isSelected)
            Container(
              margin: const EdgeInsets.only(top: 1),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              constraints: const BoxConstraints(maxWidth: 132),
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF11161C) : Colors.white).withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(6),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 4,
                  ),
                ],
              ),
              child: Text(
                selectedSubtitleOverride ?? rest.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: isDark ? Colors.white : const Color(0xFF202124),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCompactDotMarker({
    required Restaurant rest,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    final hasDeal = rest.maxDiscountPercentage >= 15;
    final dotBg = hasDeal ? AppTheme.cheapestGreen : const Color(0xFFE94B3C);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Center(
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: dotBg,
            shape: BoxShape.circle,
            border: Border.all(
              color: isDark ? const Color(0xFF1B2027) : Colors.white,
              width: 2.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 3,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    required bool isDark,
    Color? iconColor,
  }) {
    final bg = (isDark ? const Color(0xFF1F252D) : Colors.white).withValues(alpha: 0.96);
    return Material(
      color: bg,
      shape: const CircleBorder(),
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.28),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        constraints: const BoxConstraints.tightFor(width: 42, height: 42),
        padding: EdgeInsets.zero,
        icon: Icon(
          icon,
          size: 20,
          color: iconColor ?? (isDark ? Colors.white : const Color(0xFF3C4043)),
        ),
      ),
    );
  }

  Widget _buildPlaceCard({
    required BuildContext context,
    required Restaurant rest,
    required bool isDark,
    required double centerLat,
    required double centerLng,
    MapVenueCluster? cluster,
    List<Restaurant> allCoords = const [],
  }) {
    final surface = isDark ? const Color(0xFF1C2229) : Colors.white;
    final subText = isDark ? Colors.white60 : const Color(0xFF5F6368);
    final distStr = _formatDistanceKm(rest, centerLat, centerLng);
    final dealBadge = _bestDealBadge(rest);
    final isClustered = cluster != null && cluster.isMulti;
    final clusterPos = isClustered
        ? math.max(0, cluster.members.indexWhere((m) => m.id == rest.id))
        : 0;

    return GestureDetector(
      onTap: () => widget.onOpenRestaurant(rest),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        padding: EdgeInsets.symmetric(horizontal: 11, vertical: isClustered ? 9 : 11),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.09)
                : Colors.black.withValues(alpha: 0.05),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.14),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: RestaurantImageBox(
                imageUrl: rest.imageUrl,
                emoji: rest.iconEmoji,
                accentColor: AppTheme.cheapestGreen,
                width: 82,
                height: 82,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    rest.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  SizedBox(height: isClustered ? 2 : 4),
                  Row(
                    children: [
                      if (rest.rating > 0) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: AppTheme.cheapestGreen.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '${rest.rating.toStringAsFixed(1)} ★',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.cheapestGreen,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          [rest.area, if (distStr.isNotEmpty) distStr]
                              .where((s) => s.isNotEmpty)
                              .join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: subText),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: isClustered ? 4 : 6),
                  Row(
                    children: [
                      if (dealBadge != null)
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: dealBadge.color.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              dealBadge.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: dealBadge.color,
                              ),
                            ),
                          ),
                        ),
                      if (dealBadge != null && rest.priceForTwo > 0) const SizedBox(width: 6),
                      if (rest.priceForTwo > 0)
                        Flexible(
                          child: Text(
                            '₹${rest.priceForTwo.round()} for 2',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: subText),
                          ),
                        ),
                    ],
                  ),
                  if (isClustered) ...[
                    const SizedBox(height: 3),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A73E8).withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              InkWell(
                                onTap: () {
                                  final prevIdx = (clusterPos - 1 + cluster.count) % cluster.count;
                                  final target = cluster.members[prevIdx];
                                  final deckIdx = allCoords.indexWhere((r) => r.id == target.id);
                                  if (deckIdx >= 0) _selectRestaurant(target, deckIdx);
                                },
                                child: const Icon(Icons.chevron_left, size: 15, color: Color(0xFF1A73E8)),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 3),
                                child: Text(
                                  '${clusterPos + 1}/${cluster.count} at spot',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF1A73E8),
                                  ),
                                ),
                              ),
                              InkWell(
                                onTap: () {
                                  final nextIdx = (clusterPos + 1) % cluster.count;
                                  final target = cluster.members[nextIdx];
                                  final deckIdx = allCoords.indexWhere((r) => r.id == target.id);
                                  if (deckIdx >= 0) _selectRestaurant(target, deckIdx);
                                },
                                child: const Icon(Icons.chevron_right, size: 15, color: Color(0xFF1A73E8)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Material(
                  color: const Color(0xFF1A73E8).withValues(alpha: 0.12),
                  shape: const CircleBorder(),
                  child: IconButton(
                    onPressed: () => _openInGoogleMaps(rest),
                    icon: const Icon(Icons.directions_rounded, size: 18, color: Color(0xFF1A73E8)),
                    tooltip: 'Directions in Google Maps',
                    constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ),
                ),
                FilledButton(
                  onPressed: () => widget.onOpenRestaurant(rest),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.cheapestGreen,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    minimumSize: const Size(0, 34),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Compare', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final withCoords = widget.restaurants
        .where((r) => r.lat != null && r.lng != null && r.lat!.isFinite && r.lng!.isFinite)
        .take(70)
        .toList();

    if (withCoords.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No GPS-pinned restaurants match the current filter.',
            style: TextStyle(color: isDark ? Colors.white60 : Colors.black54),
          ),
        ),
      );
    }

    final rawLat = widget.userLat ?? withCoords.first.lat!;
    final rawLng = widget.userLng ?? withCoords.first.lng!;
    final centerLat = rawLat.isFinite ? rawLat : withCoords.first.lat!;
    final centerLng = rawLng.isFinite ? rawLng : withCoords.first.lng!;
    final selected = _selected ?? withCoords.first;
    final selectedIdx = math.max(0, withCoords.indexWhere((r) => r.id == selected.id));

    final tileUrl = _satelliteMode
        ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
        : 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}';

    final clusters = NearbyMapView.groupMallClusters(withCoords);
    final clusterById = <String, MapVenueCluster>{
      for (final c in clusters)
        for (final m in c.members) m.id: c,
    };

    final compactDots = <Marker>[];
    final fullMarkers = <Marker>[];
    Marker? selectedMarker;

    if (_zoomBucket < 18) {
      final clusterReps = clusters.map((c) {
        final containsSelected = c.members.any((m) => m.id == selected.id);
        return containsSelected ? selected : c.lead;
      }).toList();
      final fullPillIds = _computeFullPillIds(clusterReps, selected, _zoomBucket.toDouble());

      for (final cluster in clusters) {
        final containsSelected = cluster.members.any((m) => m.id == selected.id);
        final rep = containsSelected ? selected : cluster.lead;
        final isMulti = cluster.isMulti;
        final posInCluster = containsSelected
            ? math.max(0, cluster.members.indexWhere((m) => m.id == selected.id))
            : 0;
        final pillLabel = isMulti
            ? (cluster.maxDiscount > 0
                ? '${cluster.count} spots • ${cluster.maxDiscount.round()}%'
                : '${cluster.count} spots')
            : null;
        final subtitle = isMulti
            ? '${rep.name} (${posInCluster + 1}/${cluster.count})'
            : null;

        void onClusterTap() {
          if (containsSelected && isMulti) {
            final next = cluster.members[(posInCluster + 1) % cluster.count];
            final idx = withCoords.indexWhere((r) => r.id == next.id);
            if (idx >= 0) _selectRestaurant(next, idx);
          } else {
            final idx = withCoords.indexWhere((r) => r.id == rep.id);
            if (idx >= 0) {
              _selectRestaurant(
                rep,
                idx,
                zoomOverride: isMulti && _zoom < 17.0 ? 17.5 : null,
              );
            }
          }
        }

        if (containsSelected) {
          selectedMarker = Marker(
            point: LatLng(cluster.lat, cluster.lng),
            width: 156,
            height: 66,
            alignment: Alignment.center,
            child: _buildFullPillMarker(
              rest: rep,
              isSelected: true,
              isDark: isDark,
              labelOverride: pillLabel,
              selectedSubtitleOverride: subtitle,
              onTap: onClusterTap,
            ),
          );
        } else if (fullPillIds.contains(rep.id) || isMulti) {
          fullMarkers.add(
            Marker(
              point: LatLng(cluster.lat, cluster.lng),
              width: isMulti ? 132 : 116,
              height: 40,
              alignment: Alignment.topCenter,
              child: _buildFullPillMarker(
                rest: rep,
                isSelected: false,
                isDark: isDark,
                labelOverride: pillLabel,
                onTap: onClusterTap,
              ),
            ),
          );
        } else {
          final deckIdx = withCoords.indexWhere((r) => r.id == rep.id);
          compactDots.add(
            Marker(
              point: LatLng(cluster.lat, cluster.lng),
              width: 24,
              height: 24,
              alignment: Alignment.center,
              child: _buildCompactDotMarker(
                rest: rep,
                isDark: isDark,
                onTap: () {
                  if (deckIdx >= 0) {
                    _selectRestaurant(
                      rep,
                      deckIdx,
                      zoomOverride: _zoom < 16.0 ? math.min(16.5, _zoom + 1.5) : null,
                    );
                  }
                },
              ),
            ),
          );
        }
      }
    } else {
      final fullPillIds = _computeFullPillIds(withCoords, selected, _zoomBucket.toDouble());
      for (var i = 0; i < withCoords.length; i++) {
        final rest = withCoords[i];
        final isSel = rest.id == selected.id;
        if (isSel) {
          selectedMarker = Marker(
            point: LatLng(rest.lat!, rest.lng!),
            width: 140,
            height: 66,
            alignment: Alignment.center,
            child: _buildFullPillMarker(
              rest: rest,
              isSelected: true,
              isDark: isDark,
              onTap: () => _selectRestaurant(rest, i),
            ),
          );
        } else if (fullPillIds.contains(rest.id)) {
          fullMarkers.add(
            Marker(
              point: LatLng(rest.lat!, rest.lng!),
              width: 116,
              height: 40,
              alignment: Alignment.topCenter,
              child: _buildFullPillMarker(
                rest: rest,
                isSelected: false,
                isDark: isDark,
                onTap: () => _selectRestaurant(rest, i),
              ),
            ),
          );
        } else {
          compactDots.add(
            Marker(
              point: LatLng(rest.lat!, rest.lng!),
              width: 24,
              height: 24,
              alignment: Alignment.center,
              child: _buildCompactDotMarker(
                rest: rest,
                isDark: isDark,
                onTap: () => _selectRestaurant(
                  rest,
                  i,
                  zoomOverride: _zoom < 16.0 ? math.min(16.5, _zoom + 1.5) : null,
                ),
              ),
            ),
          );
        }
      }
    }

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: LatLng(centerLat, centerLng),
            initialZoom: _zoom,
            minZoom: _minZoom,
            maxZoom: _maxZoom,
            backgroundColor: _satelliteMode
                ? const Color(0xFF14181F)
                : (isDark ? const Color(0xFF1B2028) : const Color(0xFFF3F5F7)),
            onPositionChanged: (camera, _) {
              if (!camera.zoom.isFinite) return;
              _zoom = camera.zoom.clamp(_minZoom, _maxZoom);
            },
            onMapEvent: (evt) {
              if (!mounted || _disposed) return;
              final nextBucket = _zoom.floor();
              if (nextBucket != _zoomBucket &&
                  (evt is MapEventMoveEnd ||
                      evt is MapEventFlingAnimationEnd ||
                      evt is MapEventDoubleTapZoomEnd ||
                      evt is MapEventScrollWheelZoom)) {
                setState(() => _zoomBucket = nextBucket);
              }
            },
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          ),
          children: [
            TileLayer(
              urlTemplate: tileUrl,
              userAgentPackageName: 'com.pricebite.pricebite',
              tileProvider: _safeTileProvider,
              maxZoom: _maxZoom,
              // Cap native zoom to prevent missing/404 tiles ("Map data not yet available");
              // flutter_map scales crisp z16 tiles smoothly up to _maxZoom (20.0).
              maxNativeZoom: _satelliteMode ? 17 : 16,
              panBuffer: 0,
              keepBuffer: 2,
              evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
              errorTileCallback: (_, _, _) {},
              tileDisplay: const TileDisplay.fadeIn(
                duration: Duration(milliseconds: 140),
              ),
              tileBuilder: _satelliteMode
                  ? null
                  : (context, tileWidget, tile) => ColorFiltered(
                        colorFilter: ColorFilter.matrix(
                          isDark ? _googleDarkTileMatrix : _googleLightTileMatrix,
                        ),
                        child: tileWidget,
                      ),
            ),
            MarkerLayer(
              markers: [
                if (widget.userLat != null &&
                    widget.userLng != null &&
                    widget.userLat!.isFinite &&
                    widget.userLng!.isFinite)
                  Marker(
                    point: LatLng(widget.userLat!, widget.userLng!),
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A73E8).withValues(alpha: 0.20),
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A73E8),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 2.5),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.30),
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ...compactDots,
                ...fullMarkers,
                ?selectedMarker,
              ],
            ),
          ],
        ),

        // Top-left floating Google Maps–style status pill
        Positioned(
          top: 12,
          left: 14,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
            decoration: BoxDecoration(
              color: (isDark ? const Color(0xFF1F252D) : Colors.white).withValues(alpha: 0.95),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.16),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.restaurant_menu_rounded, size: 13.5, color: AppTheme.cheapestGreen),
                const SizedBox(width: 6),
                Text(
                  '${withCoords.length} dining spots',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),

        // Top-right Map Layers toggle (Clean Street vs Satellite) + Attribution
        Positioned(
          top: 12,
          right: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _buildFloatingButton(
                icon: _satelliteMode ? Icons.map_rounded : Icons.satellite_alt_rounded,
                tooltip: _satelliteMode ? 'Switch to Street Map' : 'Switch to Satellite',
                iconColor: _satelliteMode ? AppTheme.cheapestGreen : null,
                isDark: isDark,
                onPressed: () {
                  setState(() {
                    _satelliteMode = !_satelliteMode;
                    if (_satelliteMode && _zoom > 17.5) {
                      final cur = _selected ?? withCoords[selectedIdx];
                      _moveMap(cur.lat ?? centerLat, cur.lng ?? centerLng, 17.0);
                    }
                  });
                },
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (isDark ? Colors.black : Colors.white).withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  _satelliteMode ? '© Esri Satellite' : '© Esri • OSM',
                  style: TextStyle(fontSize: 8.5, color: isDark ? Colors.white60 : Colors.black54),
                ),
              ),
            ],
          ),
        ),

        // Bottom-right Google Maps–style Zoom & Re-center controls
        Positioned(
          right: 12,
          bottom: 152,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Material(
                color: (isDark ? const Color(0xFF1F252D) : Colors.white).withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(21),
                elevation: 3,
                shadowColor: Colors.black.withValues(alpha: 0.28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Zoom in',
                      onPressed: () {
                        final cur = (selectedIdx < withCoords.length)
                            ? (_selected ?? withCoords[selectedIdx])
                            : null;
                        _moveMap(cur?.lat ?? centerLat, cur?.lng ?? centerLng, _zoom + 1.0);
                      },
                      constraints: const BoxConstraints.tightFor(width: 40, height: 38),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.add, size: 19),
                    ),
                    Container(
                      width: 24,
                      height: 0.8,
                      color: isDark ? Colors.white12 : Colors.black12,
                    ),
                    IconButton(
                      tooltip: 'Zoom out',
                      onPressed: () {
                        final cur = (selectedIdx < withCoords.length)
                            ? (_selected ?? withCoords[selectedIdx])
                            : null;
                        _moveMap(cur?.lat ?? centerLat, cur?.lng ?? centerLng, _zoom - 1.0);
                      },
                      constraints: const BoxConstraints.tightFor(width: 40, height: 38),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.remove, size: 19),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              _buildFloatingButton(
                icon: Icons.my_location_rounded,
                tooltip: 'Re-center map',
                iconColor: const Color(0xFF1A73E8),
                isDark: isDark,
                onPressed: () => _moveMap(centerLat, centerLng, 14.5),
              ),
            ],
          ),
        ),

        // Bottom Google Maps–style swipeable place cards
        Positioned(
          left: 0,
          right: 0,
          bottom: 12,
          height: 128,
          child: PageView.builder(
            controller: _pageController,
            itemCount: withCoords.length,
            onPageChanged: (idx) {
              if (_programmaticPageMove) return;
              if (idx >= 0 && idx < withCoords.length) {
                _selectRestaurant(withCoords[idx], idx, scrollDeck: false);
              }
            },
            itemBuilder: (context, idx) => _buildPlaceCard(
              context: context,
              rest: withCoords[idx],
              isDark: isDark,
              centerLat: centerLat,
              centerLng: centerLng,
              cluster: clusterById[withCoords[idx].id],
              allCoords: withCoords,
            ),
          ),
        ),
      ],
    );
  }
}

class _PinPointerPainter extends CustomPainter {
  final Color color;
  const _PinPointerPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _PinPointerPainter oldDelegate) => oldDelegate.color != color;
}
