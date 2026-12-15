import 'package:flutter/material.dart';

import '../theme/colors.dart';

/// The board's section tabs, one style everywhere (event, team, ranks,
/// Tournament Mode): caps labels in a row, the open one in full ink over a
/// 2 px red rule, the rest in aluminium, a hairline under the row. No fills:
/// a tinted plate muddies under red, and an underline reads as "you are
/// here" without competing with the content below.
///
/// [spread] shares the width evenly between a few tabs (a phone's two- or
/// three-way switch); otherwise tabs sit left-aligned and the row scrolls
/// when they outgrow it.
class BoardTabBar extends StatelessWidget implements PreferredSizeWidget {
  final TabController controller;
  final List<String> labels;
  final bool spread;

  const BoardTabBar({
    super.key,
    required this.controller,
    required this.labels,
    this.spread = false,
  });

  static const double height = 46;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final label = theme.textTheme.labelLarge?.copyWith(
      letterSpacing: 1.4,
      fontWeight: FontWeight.w700,
    );
    return TabBar(
      controller: controller,
      isScrollable: !spread,
      tabAlignment: spread ? TabAlignment.fill : TabAlignment.start,
      indicator: UnderlineTabIndicator(
        borderSide: BorderSide(color: theme.colorScheme.primary, width: 2),
      ),
      indicatorSize: TabBarIndicatorSize.tab,
      dividerColor: glass.border,
      dividerHeight: 1,
      labelColor: glass.textPrimary,
      unselectedLabelColor: glass.textSecondary,
      labelStyle: label,
      unselectedLabelStyle: label,
      labelPadding: const EdgeInsets.symmetric(horizontal: 16),
      // Hover lifts the label to full ink (TabBar's own label colour on
      // hover); no ink splash — a board doesn't ripple.
      splashFactory: NoSplash.splashFactory,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      tabs: [
        for (final l in labels) Tab(text: l.toUpperCase(), height: height),
      ],
    );
  }
}
