import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/restaurant_deal.dart';
import '../theme/app_theme.dart';

/// Interactive pin-radar map view displaying nearby restaurants spatially relative
/// to the active GPS coordinate with discount badges, tap-to-inspect preview card,
/// and Google Maps launch support. Works smoothly cross-platform with zero extra SDK overhead.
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

  @override
  State<NearbyMapView> createState() => _NearbyMapViewState();
}

class _NearbyMapViewState extends State<NearbyMapView> {
  Restaurant? _selected;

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

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final withCoords = widget.restaurants
        .where((r) => r.lat != null && r.lng != null)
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

    final centerLat = widget.userLat ?? withCoords.first.lat!;
    final centerLng = widget.userLng ?? withCoords.first.lng!;
    final cosLat = math.cos(centerLat * math.pi / 180.0).clamp(0.2, 1.0);

    var maxRadiusM = 1200.0;
    final offsets = <({Restaurant r, double dxM, double dyM, double distM})>[];
    for (final r in withCoords.take(60)) {
      final dyM = (r.lat! - centerLat) * 111320.0;
      final dxM = (r.lng! - centerLng) * 111320.0 * cosLat;
      final d = math.sqrt(dxM * dxM + dyM * dyM);
      if (d > maxRadiusM && d < 25000.0) maxRadiusM = d;
      offsets.add((r: r, dxM: dxM, dyM: dyM, distM: d));
    }

    final selected = _selected ?? offsets.first.r;

    return Column(
      children: [
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF15201B) : const Color(0xFFF3F8F5),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: AppTheme.cheapestGreen.withValues(alpha: 0.25),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                final halfMin = math.min(w, h) * 0.42;

                return Stack(
                  children: [
                    InteractiveViewer(
                      minScale: 0.85,
                      maxScale: 3.5,
                      child: SizedBox(
                        width: w,
                        height: h,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _RadarGridPainter(isDark: isDark),
                              ),
                            ),
                            // Center "You" pin
                            Positioned(
                              left: w / 2 - 12,
                              top: h / 2 - 12,
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: Colors.blueAccent,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 2.5),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.blueAccent.withValues(alpha: 0.4),
                                      blurRadius: 10,
                                    ),
                                  ],
                                ),
                                child: const Icon(Icons.my_location, size: 12, color: Colors.white),
                              ),
                            ),
                            // Restaurant pins
                            ...offsets.map((entry) {
                              final normX = (entry.dxM / maxRadiusM).clamp(-1.05, 1.05);
                              final normY = (-entry.dyM / maxRadiusM).clamp(-1.05, 1.05);
                              final px = (w / 2) + normX * halfMin;
                              final py = (h / 2) + normY * halfMin;
                              final maxDisc = entry.r.maxDiscountPercentage.round();
                              final isSel = selected.id == entry.r.id;

                              return Positioned(
                                left: (px - 36).clamp(6.0, w - 86.0),
                                top: (py - 16).clamp(6.0, h - 38.0),
                                child: GestureDetector(
                                  onTap: () => setState(() => _selected = entry.r),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: isSel
                                          ? AppTheme.cheapestGreen
                                          : (maxDisc >= 20
                                              ? const Color(0xFF1E8E3E)
                                              : (isDark ? const Color(0xFF242E29) : Colors.white)),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: isSel ? Colors.white : AppTheme.cheapestGreen,
                                        width: isSel ? 2 : 1,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.18),
                                          blurRadius: isSel ? 8 : 4,
                                          offset: const Offset(0, 2),
                                        ),
                                      ],
                                    ),
                                    child: Text(
                                      maxDisc > 0
                                          ? '${entry.r.iconEmoji} $maxDisc%'
                                          : '${entry.r.iconEmoji} ${entry.r.name.split(' ').first}',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w800,
                                        color: (isSel || maxDisc >= 20)
                                            ? Colors.white
                                            : (isDark ? Colors.white : Colors.black87),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark ? Colors.black54 : Colors.white.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${offsets.length} pinned • Radius ${(maxRadiusM / 1000).toStringAsFixed(1)} km',
                          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        // Bottom selected restaurant detail strip
        Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: AppTheme.cheapestGreen.withValues(alpha: 0.12),
                radius: 22,
                child: Text(selected.iconEmoji, style: const TextStyle(fontSize: 20)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selected.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${selected.area} • ${selected.distanceKm > 0 ? '${selected.distanceKm} km' : '${(Geolocator.distanceBetween(centerLat, centerLng, selected.lat!, selected.lng!) / 1000).toStringAsFixed(1)} km'}${selected.maxDiscountPercentage > 0 ? ' • Up to ${selected.maxDiscountPercentage.round()}% OFF' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white60 : Colors.black54),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => _openInGoogleMaps(selected),
                icon: const Icon(Icons.directions_rounded, color: Color(0xFF1A73E8)),
                tooltip: 'Open in Maps',
              ),
              FilledButton(
                onPressed: () => widget.onOpenRestaurant(selected),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.cheapestGreen,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: const Size(0, 34),
                ),
                child: const Text('Compare', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RadarGridPainter extends CustomPainter {
  final bool isDark;
  const _RadarGridPainter({required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = math.min(size.width, size.height) * 0.44;
    final linePaint = Paint()
      ..color = (isDark ? Colors.white : AppTheme.cheapestGreen).withValues(alpha: 0.12)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    for (final factor in [0.33, 0.66, 1.0]) {
      canvas.drawCircle(center, maxR * factor, linePaint);
    }
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), linePaint);
    canvas.drawLine(Offset(center.dx, 0), Offset(center.dx, size.height), linePaint);
  }

  @override
  bool shouldRepaint(covariant _RadarGridPainter oldDelegate) => oldDelegate.isDark != isDark;
}
