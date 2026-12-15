import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/event.dart';
import '../../models/team.dart';
import '../../providers/search_provider.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'glass_container.dart';
import 'vortex_glyphs.dart';

/// Focus node of the top bar's search field, so `/` can jump into it from
/// any desktop page.
final topSearchFocus = FocusNode(debugLabel: 'top-search');

/// The desktop top bar's search: a real field, not a link. Typing runs the
/// same search the Search tab runs (one shared provider) and drops a panel
/// of the best matches under the field — teams first, then events in time
/// order. ↑/↓ move through them, Enter opens the highlighted one (or every
/// result on the Search tab when nothing is highlighted), Esc closes.
class TopSearchField extends ConsumerStatefulWidget {
  const TopSearchField({super.key});

  @override
  ConsumerState<TopSearchField> createState() => _TopSearchFieldState();
}

class _TopSearchFieldState extends ConsumerState<TopSearchField> {
  static const _teamLimit = 4;
  static const _eventLimit = 5;
  static const _panelWidth = 440.0;

  final _controller = TextEditingController();
  final _link = LayerLink();
  final _portal = OverlayPortalController();
  final _tapGroup = Object();

  /// Highlighted row: -1 = none, then teams, then events.
  int _highlight = -1;
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    topSearchFocus.addListener(_onFocus);
    // On the field's own node: it sees ↑/↓ before the text-editing
    // shortcuts above it do.
    topSearchFocus.onKeyEvent = _onKey;
  }

  @override
  void dispose() {
    topSearchFocus.removeListener(_onFocus);
    topSearchFocus.onKeyEvent = null;
    _controller.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!mounted) return;
    if (topSearchFocus.hasFocus && _controller.text.trim().isNotEmpty) {
      _portal.show();
    } else if (!topSearchFocus.hasFocus) {
      // Esc (the app-wide handler unfocuses first), Tab away, or a click
      // elsewhere: the panel goes with the focus.
      _portal.hide();
      _highlight = -1;
    }
    setState(() {});
  }

  void _onChanged(String q) {
    ref.read(searchProvider.notifier).onQueryChanged(q);
    setState(() => _highlight = -1);
    if (q.trim().isEmpty) {
      _portal.hide();
    } else {
      _portal.show();
    }
  }

  void _close({bool clear = false}) {
    _portal.hide();
    if (clear) {
      _controller.clear();
      ref.read(searchProvider.notifier).onQueryChanged('');
    }
    topSearchFocus.unfocus();
    setState(() => _highlight = -1);
  }

  (List<Team>, List<VexEvent>) _shown(SearchResults r) => (
        r.teams.take(_teamLimit).toList(),
        [...r.currentEvents, ...r.pastEvents].take(_eventLimit).toList(),
      );

  void _openTeam(Team t) {
    _close(clear: true);
    AppNav.openTeam(context, team: t);
  }

  void _openEvent(VexEvent e) {
    _close(clear: true);
    AppNav.openEvent(context, event: e);
  }

  void _openAll() {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    _close();
    GoRouter.of(context)
        .go(ShellRouteState(AppTab.search, query: q).location);
  }

  void _submit() {
    final (teams, events) = _shown(ref.read(searchProvider));
    final i = _highlight;
    if (i >= 0 && i < teams.length) return _openTeam(teams[i]);
    final e = i - teams.length;
    if (i >= 0 && e < events.length) return _openEvent(events[e]);
    _openAll();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final (teams, events) = _shown(ref.read(searchProvider));
    final count = teams.length + events.length;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown && count > 0) {
      setState(() => _highlight = (_highlight + 1) % count);
      _portal.show();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && count > 0) {
      setState(() => _highlight =
          _highlight <= 0 ? count - 1 : _highlight - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _close(clear: _controller.text.isNotEmpty && !_portal.isShowing);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final focused = topSearchFocus.hasFocus;
    final primary = theme.colorScheme.primary;
    final hasText = _controller.text.isNotEmpty;

    final field = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        width: focused ? 340 : 260,
        height: 38,
        padding: const EdgeInsets.only(left: 12, right: 8),
        decoration: BoxDecoration(
          color: glass.fill.withValues(alpha: focused || _hover ? 1 : 0.8),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: focused
                ? primary
                : _hover
                    ? primary.withValues(alpha: 0.5)
                    : glass.border,
            width: focused ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            VortexGlyph(VortexGlyphKind.search,
                size: 17,
                color: focused ? primary : glass.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                  controller: _controller,
                  focusNode: topSearchFocus,
                  onChanged: _onChanged,
                  onSubmitted: (_) {
                    _submit();
                  },
                  // Clicks on the results panel must not blur the field
                  // first; the TapRegion around both closes on a real
                  // outside click.
                  onTapOutside: (_) {},
                  textInputAction: TextInputAction.search,
                  style: theme.textTheme.bodyMedium,
                  cursorColor: primary,
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    contentPadding: EdgeInsets.zero,
                    hintText: 'Search teams & events',
                    hintStyle: theme.textTheme.bodyMedium
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ),
            ),
            // The clear glyph is drawn here; its 44 px hit area is laid
            // over the field's end below, so the field keeps its 38 px look.
            if (hasText)
              SizedBox(
                width: 28,
                child: Icon(Icons.close_rounded,
                    size: 16, color: glass.textSecondary),
              )
            else if (!focused)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: VortexShapes.chip,
                  border: Border.all(color: glass.border),
                ),
                child: Text('/',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: glass.textSecondary)),
              ),
          ],
        ),
      ),
    );

    // 44 px tall (the 38 px field centred, 3 px of air above and below —
    // the top bar centres it, so nothing moves) so the clear button's hit
    // area can be a full 44 x 44 thumb target over the field's end.
    final target = SizedBox(
      height: _hitHeight,
      child: Stack(
        alignment: Alignment.center,
        children: [
          field,
          if (hasText)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: _hitHeight,
              child: TapTarget(
                onTap: _clear,
                tooltip: 'Clear',
                semanticLabel: 'Clear search',
                shape: VortexShapes.droplet,
                child: const SizedBox.expand(),
              ),
            ),
        ],
      ),
    );

    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) {
        if (_portal.isShowing || topSearchFocus.hasFocus) _close();
      },
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (context) => Positioned(
            width: _panelWidth,
            child: CompositedTransformFollower(
              link: _link,
              targetAnchor: Alignment.bottomRight,
              followerAnchor: Alignment.topRight,
              // 8 px under the visible field (the target has 3 px of air).
              offset: const Offset(0, 8 - (_hitHeight - 38) / 2),
              child: TapRegion(
                groupId: _tapGroup,
                child: _ResultsPanel(
                  highlight: _highlight,
                  shown: _shown,
                  onTeam: _openTeam,
                  onEvent: _openEvent,
                  onAll: _openAll,
                  onHover: (i) => setState(() => _highlight = i),
                ),
              ),
            ),
          ),
          child: target,
        ),
      ),
    );
  }

  static const double _hitHeight = 44;

  void _clear() {
    _controller.clear();
    _onChanged('');
    topSearchFocus.requestFocus();
  }
}

class _ResultsPanel extends ConsumerWidget {
  final int highlight;
  final (List<Team>, List<VexEvent>) Function(SearchResults) shown;
  final ValueChanged<Team> onTeam;
  final ValueChanged<VexEvent> onEvent;
  final VoidCallback onAll;
  final ValueChanged<int> onHover;

  const _ResultsPanel({
    required this.highlight,
    required this.shown,
    required this.onTeam,
    required this.onEvent,
    required this.onAll,
    required this.onHover,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final results = ref.watch(searchProvider);
    final (teams, events) = shown(results);
    final empty = teams.isEmpty && events.isEmpty;

    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Text(text,
              style: theme.textTheme.labelMedium?.copyWith(
                  color: glass.textSecondary, fontWeight: FontWeight.w600)),
        );

    final children = <Widget>[
      if (empty && results.isLoading)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: glass.textSecondary),
              ),
              const SizedBox(width: 10),
              Text('Searching…',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: glass.textSecondary)),
            ],
          ),
        )
      else if (empty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'No teams or events match “${results.query}”. Try a team '
            'number (1698V), an event SKU or part of an event name.',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: glass.textSecondary),
          ),
        ),
      if (teams.isNotEmpty) label('Teams'),
      for (final (i, t) in teams.indexed)
        _ResultRow(
          active: highlight == i,
          onHover: () => onHover(i),
          onTap: () => onTeam(t),
          leading: _NumberTag(t.number),
          title: (t.teamName ?? '').isEmpty ? t.number : t.teamName!,
          subtitle: [
            if ((t.organization ?? '').isNotEmpty) t.organization!,
            if (t.location.display.isNotEmpty) t.location.display,
          ].join(' · '),
        ),
      if (events.isNotEmpty) label('Events'),
      for (final (j, e) in events.indexed)
        _ResultRow(
          active: highlight == teams.length + j,
          onHover: () => onHover(teams.length + j),
          onTap: () => onEvent(e),
          leading: Icon(Icons.event_rounded,
              size: 18, color: glass.textSecondary),
          title: e.name,
          subtitle: [
            e.dateLabel,
            if (e.location.display.isNotEmpty) e.location.display,
          ].join(' · '),
          trailing: e.isToday
              ? 'Live'
              : e.isPast
                  ? 'Past'
                  : null,
        ),
      if (!empty || !results.isLoading) ...[
        Divider(height: 1, color: glass.border),
        InkWell(
          onTap: onAll,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                // An action, not a lamp: letter-white ink, not red or green.
                Expanded(
                  child: Text(
                    'All results for “${results.query}”',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                        color: glass.textPrimary,
                        fontWeight: FontWeight.w600),
                  ),
                ),
                Text('Enter',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: glass.textSecondary)),
              ],
            ),
          ),
        ),
      ],
    ];

    return Material(
      // The overlay panel: steel frame in the dark, raised enamel by day
      // (palette values only — no literals outside colors.dart).
      color: dark ? glass.fill : glass.fillStrong,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: glass.border),
      ),
      clipBehavior: Clip.antiAlias,
      shadowColor: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: VortexColors.black.withValues(alpha: dark ? 0.45 : 0.16),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 520),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  final bool active;
  final VoidCallback onHover;
  final VoidCallback onTap;
  final Widget leading;
  final String title;
  final String subtitle;
  final String? trailing;

  const _ResultRow({
    required this.active,
    required this.onHover,
    required this.onTap,
    required this.leading,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final primary = theme.colorScheme.primary;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: active ? primary.withValues(alpha: 0.12) : null,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              // Team numbers need the width; an event's icon doesn't.
              SizedBox(
                  width: leading is Icon ? 24 : 56,
                  child: Center(child: leading)),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    if (subtitle.isNotEmpty)
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: glass.textSecondary)),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                Text(trailing!,
                    style: theme.textTheme.labelSmall?.copyWith(
                        color: trailing == 'Live'
                            ? VortexColors.onTint(context, VortexColors.live)
                            : glass.textSecondary,
                        fontWeight: FontWeight.w600)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _NumberTag extends StatelessWidget {
  final String number;
  const _NumberTag(this.number);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: glass.textSecondary.withValues(alpha: 0.18),
        borderRadius: VortexShapes.chip,
      ),
      child: FittedBox(
        child: Text(number,
            style: theme.textTheme.labelSmall
                ?.copyWith(fontWeight: FontWeight.w700)),
      ),
    );
  }
}
