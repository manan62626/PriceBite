import 'package:flutter/material.dart';

/// Brand emblem for PriceBite rendered from the unified app icon asset.
class PriceBiteLogo extends StatelessWidget {
  final double size;

  const PriceBiteLogo({super.key, this.size = 34});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.28),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0D8F4F).withValues(alpha: 0.28),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/pricebite_logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          color: const Color(0xFF0D8F4F),
          child: const Icon(Icons.restaurant_rounded, color: Colors.white, size: 18),
        ),
      ),
    );
  }
}
