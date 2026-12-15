import 'package:flutter/material.dart';

/// The three layouts of the one widget tree. Every desktop adaptation asks
/// this — no screen carries its own magic widths.
///
///  * [compact]  < 700 px — the phone app, exactly: single column, floating
///    stepping-stone nav at the bottom.
///  * [medium]   700–1099 px — navigation rail on the left, content column
///    capped at [Breakpoints.mediumContentMax] and centred.
///  * [expanded] ≥ 1100 px — rail + content capped at
///    [Breakpoints.expandedContentMax], with multi-column arrangements.
enum LayoutSize {
  compact,
  medium,
  expanded;

  bool get hasRail => this != compact;
  bool get isExpanded => this == expanded;
}

abstract final class Breakpoints {
  static const double medium = 700;
  static const double expanded = 1100;

  /// Content caps for when the window width isn't known; [contentMax]
  /// uses nearly the whole window otherwise.
  static const double mediumContentMax = 860;
  static const double expandedContentMax = 1280;

  /// Master column of a master–detail split (Search, Ranks).
  static const double masterWidth = 420;

  /// Width the navigation rail occupies (stones + their label + gutter).
  static const double railWidth = 92;

  /// Rows wider than this switch to their columnar desktop variant
  /// (rankings, skills standings, team lists).
  static const double wideRow = 640;

  static LayoutSize of(double width) {
    if (width >= expanded) return LayoutSize.expanded;
    if (width >= medium) return LayoutSize.medium;
    return LayoutSize.compact;
  }

  /// Content cap for a layout, or null for the uncapped phone layout.
  /// Desktop windows get a fluid cap — 96 % of the window, up to
  /// [ultraContentMax] — so the screen is used instead of framing a column
  /// in empty river; pages split wide space into columns themselves.
  static double? contentMax(LayoutSize size, [double? windowWidth]) =>
      switch (size) {
        LayoutSize.compact => null,
        // A mid-size window is narrow already: give pages nearly all of it.
        LayoutSize.medium => windowWidth == null
            ? mediumContentMax
            : (windowWidth * 0.96).clamp(mediumContentMax, expanded),
        LayoutSize.expanded => windowWidth == null
            ? expandedContentMax
            : (windowWidth * 0.96).clamp(expandedContentMax, ultraContentMax),
      };

  static const double ultraContentMax = 1920;

  /// Desktop text/density scale: 1.0 up to a 1440 px window, growing gently
  /// to 1.12 at 2200 px+, so type keeps a comfortable reading size on big
  /// monitors instead of shrinking relative to the content it labels.
  static double desktopScale(double width) =>
      width < 1440 ? 1.0 : (1 + (width - 1440) / 760 * 0.12).clamp(1.0, 1.12);
}

/// Bottom padding for the end of a scrolling page. Pages run to the window's
/// bottom edge and the navigation floats over them (the desktop dock, the
/// phone's stepping stones, the home indicator); MediaQuery's bottom padding
/// says how tall that chrome is, so the last item can still scroll clear of
/// it while everything above it flows underneath. Requires the page's
/// SafeArea to leave the bottom alone (`bottom: false`).
double scrollEndPadding(BuildContext context, [double gap = 24]) =>
    MediaQuery.paddingOf(context).bottom + gap;

extension LayoutSizeContext on BuildContext {
  /// The layout for the whole window (not the local constraints).
  LayoutSize get layoutSize => Breakpoints.of(MediaQuery.sizeOf(this).width);
}

/// Centres [child] and caps its width for the current layout. A no-op on the
/// phone layout, so wrapping a screen in it never changes mobile.
class ContentCap extends StatelessWidget {
  final Widget child;

  /// Override the cap (e.g. a master–detail pane picks its own).
  final double? maxWidth;

  const ContentCap({super.key, required this.child, this.maxWidth});

  @override
  Widget build(BuildContext context) {
    final max = maxWidth ??
        Breakpoints.contentMax(
            context.layoutSize, MediaQuery.sizeOf(context).width);
    if (max == null) return child;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: max),
        child: child,
      ),
    );
  }
}

/// Lays [children] out in rows of [columns], each cell sharing the width —
/// the two-column grids on desktop (season events, match tiles). Each row is
/// as tall as its tallest cell and every cell stretches to it, so card edges
/// line up (ragged neighbours read as a rendering bug). Falls back to a plain
/// column when [columns] is 1.
class ColumnGrid extends StatelessWidget {
  final List<Widget> children;
  final int columns;
  final double spacing;

  const ColumnGrid({
    super.key,
    required this.children,
    this.columns = 2,
    this.spacing = 12,
  });

  @override
  Widget build(BuildContext context) {
    if (columns <= 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i += columns)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < columns; j++) ...[
                  if (j > 0) SizedBox(width: spacing),
                  Expanded(
                    child: i + j < children.length
                        ? children[i + j]
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
