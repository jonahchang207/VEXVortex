import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../theme/colors.dart';
import 'glass_container.dart';

/// Skeleton loading structures: solid placeholders shaped like the content
/// they stand in for, with a light sweeping shimmer while data loads.
/// Replaces bare spinners so screens keep their layout during fetches.
class SkeletonPulse extends StatelessWidget {
  final Widget child;

  const SkeletonPulse({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // Reduce Motion: plain static fill, no sweep.
    if (MediaQuery.of(context).disableAnimations) return child;
    // A faint sheen, not a glare: on the night river a bright sweep read as
    // a white flash across half the screen.
    final dark = Theme.of(context).brightness == Brightness.dark;
    return child
        .animate(onPlay: (controller) => controller.repeat())
        .shimmer(
          duration: 1200.ms,
          curve: Curves.linear,
          color: Colors.white.withValues(alpha: dark ? 0.08 : 0.5),
        );
  }
}

/// One rounded placeholder block.
class SkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;

  const SkeletonBox({
    super.key,
    this.width,
    this.height = 14,
    this.radius = 7,
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: glass.fillStrong,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Placeholder shaped like a [CompetitionCard]: title, two detail rows.
class SkeletonCard extends StatelessWidget {
  final bool hero;

  const SkeletonCard({super.key, this.hero = false});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: glass.fill,
        // Same pebble silhouette as GlassContainer's card step.
        borderRadius: VortexShapes.pebble,
        // Matches GlassContainer exactly: border only in dark mode, shadow
        // (stronger in dark) in both, so a skeleton and the card it stands
        // in for are the same shape.
        border: isDark ? Border.all(color: glass.border, width: 1) : null,
        boxShadow: [
          BoxShadow(
            color: glass.shadow,
            blurRadius: isDark ? 12 : 10,
            offset: Offset(0, isDark ? 4 : 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: SkeletonBox(height: hero ? 18 : 16),
              ),
              const Spacer(flex: 2),
              const SkeletonBox(width: 64, height: 20, radius: 10),
            ],
          ),
          const SizedBox(height: 14),
          const SkeletonBox(width: 150, height: 11),
          const SizedBox(height: 8),
          const SkeletonBox(width: 200, height: 11),
          if (hero) ...[
            const SizedBox(height: 16),
            const SkeletonBox(height: 46, radius: 23),
          ],
        ],
      ),
    );
  }
}

/// Placeholder shaped like a list row: leading badge + two text lines +
/// trailing figure.
class SkeletonTile extends StatelessWidget {
  const SkeletonTile({super.key});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: glass.fill,
        // Same pebble silhouette as GlassContainer's card step.
        borderRadius: VortexShapes.pebble,
        // Matches GlassContainer exactly: border only in dark mode, shadow
        // (stronger in dark) in both, so a skeleton and the card it stands
        // in for are the same shape.
        border: isDark ? Border.all(color: glass.border, width: 1) : null,
        boxShadow: [
          BoxShadow(
            color: glass.shadow,
            blurRadius: isDark ? 12 : 10,
            offset: Offset(0, isDark ? 4 : 3),
          ),
        ],
      ),
      child: Row(
        children: [
          // Circular stone badge placeholder (matches IconChip).
          const SkeletonBox(width: 38, height: 38, radius: 19),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                SkeletonBox(width: 120, height: 13),
                SizedBox(height: 7),
                SkeletonBox(width: 180, height: 10),
              ],
            ),
          ),
          const SizedBox(width: 12),
          const SkeletonBox(width: 34, height: 22, radius: 16),
        ],
      ),
    );
  }
}

/// A pulsing column of placeholders, matching the standard list padding.
/// [cards] switches between card-shaped and row-shaped placeholders.
class SkeletonList extends StatelessWidget {
  final int count;
  final bool cards;
  final EdgeInsetsGeometry padding;

  const SkeletonList({
    super.key,
    this.count = 6,
    this.cards = false,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 24),
  });

  @override
  Widget build(BuildContext context) {
    return SkeletonPulse(
      // shrinkWrap: the placeholder also stands in for a sliver list
      // (SliverToBoxAdapter, unbounded height), where a plain ListView fails
      // to lay out and the page sits blank until the data arrives.
      child: ListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        children: [
          for (var i = 0; i < count; i++)
            cards ? const SkeletonCard() : const SkeletonTile(),
        ],
      ),
    );
  }
}
