import 'package:flutter/material.dart';

import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'flap.dart';
import 'top_search.dart';

/// Desktop header — the top of the board: the wordmark on split flaps, the
/// four destinations as tabs (the open one lit amber with a lamp-line under
/// it), live search and the connection lamp on the right.
class DesktopTopBar extends StatelessWidget {
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;

  /// False on the Search tab, which has its own full-width field.
  final bool showSearch;

  const DesktopTopBar({
    super.key,
    required this.selected,
    required this.onSelect,
    this.showSearch = true,
  });

  static const double height = 56;

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: dark ? VortexColors.backgroundDark : glass.fill,
        border: Border(bottom: BorderSide(color: glass.border)),
      ),
      child: Row(
        children: [
          Semantics(
            header: true,
            label: 'VEX Vortex',
            child: const ExcludeSemantics(
              child: FlapText('VEX VORTEX', size: 18, introOnce: true),
            ),
          ),
          const SizedBox(width: 32),
          for (final tab in AppTab.values)
            _TopTab(
              label: tab.label.toUpperCase(),
              selected: tab == selected,
              onTap: () => onSelect(tab),
            ),
          const Spacer(),
          if (showSearch) ...[
            // Too narrow to hold a field beside the tabs: an icon to the
            // Search tab instead.
            if (MediaQuery.sizeOf(context).width >= 1000)
              const TopSearchField()
            else
              IconButton(
                tooltip: 'Search (/)',
                onPressed: () => onSelect(AppTab.search),
                icon: const Icon(Icons.search),
              ),
            const SizedBox(width: 16),
          ],
          const Tooltip(
            message: 'Connection status',
            child: ConnectionDot(),
          ),
        ],
      ),
    );
  }
}

class _TopTab extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TopTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_TopTab> createState() => _TopTabState();
}

class _TopTabState extends State<_TopTab> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final primary = theme.colorScheme.primary;
    final color = widget.selected
        ? primary
        : (_hover || _focus)
            ? glass.textPrimary
            : glass.textSecondary;
    return Semantics(
      button: true,
      selected: widget.selected,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onTap();
            return null;
          }),
        },
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: DesktopTopBar.height,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: widget.selected ? primary : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Text(
              widget.label,
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: color, letterSpacing: 1.8),
            ),
          ),
        ),
      ),
    );
  }
}
