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
    // Its own layer: the repeating sweep repaints only the placeholders,
    // not whatever sits around them.
    return RepaintBoundary(
      child: child
          .animate(onPlay: (controller) => controller.repeat())
          .shimmer(
            duration: 1200.ms,
            curve: Curves.linear,
            color: Colors.white.withValues(alpha: dark ? 0.08 : 0.5),
          ),
    );
  }
}

/// One rounded placeholder block.
class SkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;

  const SkeletonBox({super.key, this.width, this.height = 14, this.radius = 3});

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

/// A standalone panel surface, matching GlassContainer exactly: the panel
/// fill and pebble radius, a 1 px frame-rule border in both appearances, and
/// the faint enamel-settle shadow in light only (dark panels carry none).
BoxDecoration _panelDecoration(BuildContext context) {
  final glass = GlassPalette.of(context);
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    color: glass.fill,
    borderRadius: VortexShapes.pebble,
    border: Border.all(color: glass.border, width: 1),
    boxShadow: isDark
        ? null
        : [
            BoxShadow(
              color: glass.shadow,
              blurRadius: 6,
              offset: const Offset(0, 1),
            ),
          ],
  );
}

/// Placeholder shaped like a [CompetitionCard]: title, two detail rows.
class SkeletonCard extends StatelessWidget {
  final bool hero;

  const SkeletonCard({super.key, this.hero = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: _panelDecoration(context),
      child: _CardContent(hero: hero),
    );
  }
}

/// The lines inside a card placeholder: title and chip, two detail rows,
/// and for the hero a button plate.
class _CardContent extends StatelessWidget {
  final bool hero;

  const _CardContent({required this.hero});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(flex: 3, child: SkeletonBox(height: hero ? 18 : 16)),
            const Spacer(flex: 2),
            const SkeletonBox(width: 64, height: 20),
          ],
        ),
        const SizedBox(height: 14),
        const SkeletonBox(width: 150, height: 11),
        const SizedBox(height: 8),
        const SkeletonBox(width: 200, height: 11),
        if (hero) ...[
          const SizedBox(height: 16),
          const SkeletonBox(height: 46, radius: 4),
        ],
      ],
    );
  }
}

/// Placeholder shaped like a list row: leading badge + two text lines +
/// trailing figure.
class SkeletonTile extends StatelessWidget {
  const SkeletonTile({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: _panelDecoration(context),
      child: const _TileContent(),
    );
  }
}

/// The row inside a tile placeholder: badge, two text lines, trailing figure.
class _TileContent extends StatelessWidget {
  const _TileContent();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Badge plate placeholder (matches IconChip).
        const SkeletonBox(width: 38, height: 38, radius: 4),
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
        const SkeletonBox(width: 34, height: 22),
      ],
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
      // A fixed number of children, so no scrollable (and no shrinkWrap
      // measuring) is needed. It also stands in for a sliver list
      // (SliverToBoxAdapter, unbounded height), where a plain ListView fails
      // to lay out; the non-scrolling scroll view clips instead of
      // overflowing when the parent is shorter than the placeholders.
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        child: _SkeletonBoard(count: count, cards: cards),
      ),
    );
  }
}

/// Placeholder rows as one grouped board, like the loaded list: a single
/// panel (hairline frame, no shadow, as GroupedColumn paints it) with rows
/// split by 0.5 px hairlines inset 16 px, so loading to loaded doesn't jump.
class _SkeletonBoard extends StatelessWidget {
  final int count;
  final bool cards;

  const _SkeletonBoard({required this.count, required this.cards});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: glass.fill,
        borderRadius: VortexShapes.pebble,
        border: Border.all(color: glass.border, width: isDark ? 1.0 : 0.5),
      ),
      child: Column(
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(height: 0.5, color: glass.border),
              ),
            if (cards)
              const Padding(
                padding: EdgeInsets.all(16),
                child: _CardContent(hero: false),
              )
            else
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: _TileContent(),
              ),
          ],
        ],
      ),
    );
  }
}
