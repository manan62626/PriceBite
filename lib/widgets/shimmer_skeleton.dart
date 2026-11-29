import 'package:flutter/material.dart';

/// Animated shimmering skeleton placeholders displayed while restaurants are loading.
class ShimmerSkeletonLoading extends StatefulWidget {
  final int itemCount;

  const ShimmerSkeletonLoading({
    super.key,
    this.itemCount = 4,
  });

  @override
  State<ShimmerSkeletonLoading> createState() => _ShimmerSkeletonLoadingState();
}

class _ShimmerSkeletonLoadingState extends State<ShimmerSkeletonLoading>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return ListView.builder(
          physics: const NeverScrollableScrollPhysics(),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          itemCount: widget.itemCount,
          itemBuilder: (context, index) {
            return _buildSkeletonCard(isDark, _controller.value);
          },
        );
      },
    );
  }

  Widget _buildSkeletonCard(bool isDark, double animValue) {
    final baseColor = isDark ? const Color(0xFF1E1E1E) : Colors.grey.shade200;
    final highlightColor = isDark ? const Color(0xFF2C2C2C) : Colors.grey.shade100;

    final gradient = LinearGradient(
      begin: Alignment(-1.5 + (animValue * 3), -0.3),
      end: Alignment(-0.5 + (animValue * 3), 0.3),
      colors: [baseColor, highlightColor, baseColor],
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF181818) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.05),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top Row: Icon + Name / Cuisine + Rating Badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildShimmerBox(width: 46, height: 46, radius: 12, gradient: gradient),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildShimmerBox(width: 160, height: 16, radius: 4, gradient: gradient),
                    const SizedBox(height: 8),
                    _buildShimmerBox(width: 110, height: 12, radius: 4, gradient: gradient),
                  ],
                ),
              ),
              _buildShimmerBox(width: 42, height: 22, radius: 8, gradient: gradient),
            ],
          ),
          const SizedBox(height: 14),
          // Location & Distance
          Row(
            children: [
              _buildShimmerBox(width: 120, height: 12, radius: 4, gradient: gradient),
              const Spacer(),
              _buildShimmerBox(width: 50, height: 14, radius: 4, gradient: gradient),
            ],
          ),
          const SizedBox(height: 12),
          // Deal Banner
          _buildShimmerBox(width: double.infinity, height: 26, radius: 8, gradient: gradient),
          const SizedBox(height: 12),
          // Platform Badges & Compare button
          Row(
            children: [
              _buildShimmerBox(width: 48, height: 20, radius: 6, gradient: gradient),
              const SizedBox(width: 6),
              _buildShimmerBox(width: 48, height: 20, radius: 6, gradient: gradient),
              const SizedBox(width: 6),
              _buildShimmerBox(width: 48, height: 20, radius: 6, gradient: gradient),
              const SizedBox(width: 6),
              _buildShimmerBox(width: 48, height: 20, radius: 6, gradient: gradient),
              const Spacer(),
              _buildShimmerBox(width: 70, height: 16, radius: 4, gradient: gradient),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildShimmerBox({
    required double width,
    required double height,
    required double radius,
    required Gradient gradient,
  }) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: gradient,
      ),
    );
  }
}
