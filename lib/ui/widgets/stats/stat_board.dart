import 'package:flutter/material.dart';

import '../../../services/event_stats.dart';
import '../../layout/breakpoints.dart';
import '../../theme/colors.dart';
import '../common.dart';
import '../glass_container.dart';
import '../machined_controls.dart';

/// A sortable stat board: one grouped panel of team rows with numeric
/// columns. Wide (desktop) boards show as many columns as fit — chosen by
/// priority, kept in display order — under a pinned, sortable column header;
/// a phone shows the one or two most useful numbers on each row's right and
/// a row of sort chips above the board.
///
/// Sorting re-orders instantly: it is a high-frequency action, so nothing
/// animates. Rows are keyed by team, and the lazy list maps each key to its
/// new index, so a row's element (and its flaps) moves with its team instead
/// of being rebuilt — no entrance replays and no flap flips on a re-sort.
class StatBoard<R, S> extends StatelessWidget {
  /// Rows, already in display order.
  final List<R> rows;

  /// Numeric columns in display order (with their fit priorities).
  final List<BoardColumn<S>> columns;
  final S sort;
  final bool reversed;

  /// Tapping the active sort flips its direction; another column takes over.
  final ValueChanged<S> onSort;

  /// The sort behind the leading (#) column header.
  final S leadingSort;

  /// Phone sort chips, in order.
  final List<S> phoneSorts;

  /// Numbers on a phone row's right, given the active sort (1–2).
  final List<S> Function(S active) phoneExtras;

  final int Function(R) teamIdOf;
  final Widget Function(R) leading;
  final Widget Function(R) identity;

  /// A one-line stat line under the identity on a phone.
  final String? Function(R)? phoneLine;
  final String Function(R, S) format;
  final bool Function(R)? highlighted;
  final void Function(R)? onTap;

  /// Shown above the board (captions, notes); scrolls with it.
  final List<Widget> top;

  /// Shown under the board (footnotes).
  final List<Widget> bottom;

  const StatBoard({
    super.key,
    required this.rows,
    required this.columns,
    required this.sort,
    required this.reversed,
    required this.onSort,
    required this.leadingSort,
    required this.phoneSorts,
    required this.phoneExtras,
    required this.teamIdOf,
    required this.leading,
    required this.identity,
    required this.format,
    this.phoneLine,
    this.highlighted,
    this.onTap,
    this.top = const [],
    this.bottom = const [],
  });

  /// Room the leading badge + identity always keep on a wide row.
  static const double _leadingW = 64, _identityMinW = 160;

  /// Inner row width for a list [width] wide: 16 px list padding each side,
  /// the grouped row's 4 px inset, the row's 12 px padding.
  static double rowWidthIn(double width) => width - 32 - 8 - 24;

  /// Whether a board [width] wide gets columns.
  static bool wideIn(double width) =>
      rowWidthIn(width) >= Breakpoints.wideRow;

  /// The columns a board [width] wide shows.
  static List<BoardColumn<S>> shownIn<S>(
          List<BoardColumn<S>> columns, double width) =>
      fitColumns(columns, rowWidthIn(width),
          fixed: _leadingW + _identityMinW);

  @override
  Widget build(BuildContext context) {
    return _OpenedScope(
        builder: (opened) => LayoutBuilder(builder: (context, box) {
      final wide = wideIn(box.maxWidth);
      final shown =
          wide ? shownIn(columns, box.maxWidth) : <BoardColumn<S>>[];
      final index = <int, int>{
        for (final (i, r) in rows.indexed) teamIdOf(r): i,
      };
      return CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverList.list(children: [
              ...top,
              if (!wide) _SortChipRow<S>(
                sorts: phoneSorts,
                active: sort,
                reversed: reversed,
                labelOf: _labelOf,
                onSort: onSort,
              ),
            ]),
          ),
          if (wide)
            SliverPersistentHeader(
              pinned: true,
              delegate: _PinnedHeader(
                height: 48,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _header(context, shown),
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, wide ? 4 : 0, 16, 0),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final r = rows[i];
                  // A row first built after the board opened (a re-sort
                  // brought it up) arrives without an entrance or a flap
                  // spin.
                  return _QuietOnArrival(
                    key: ValueKey<int>(teamIdOf(r)),
                    quiet: opened(),
                    child: GroupedRow(
                      index: i,
                      count: rows.length,
                      child: _row(context, r, wide, shown),
                    ),
                  );
                },
                childCount: rows.length,
                findChildIndexCallback: (key) =>
                    key is ValueKey<int> ? index[key.value] : null,
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, scrollEndPadding(context)),
            sliver: SliverList.list(children: bottom),
          ),
        ],
      );
    }));
  }

  String _labelOf(S s) =>
      columns.where((c) => c.id == s).firstOrNull?.label ??
      (s == leadingSort ? '#' : '$s');

  Widget _header(BuildContext context, List<BoardColumn<S>> shown) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: GlassPalette.of(context).fill,
        shape: RoundedRectangleBorder(
          borderRadius: VortexShapes.droplet,
          side: BorderSide(color: GlassPalette.of(context).border),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            SizedBox(
              width: _leadingW,
              child: BoardHeaderCell(
                label: '#',
                active: sort == leadingSort,
                reversed: reversed,
                onTap: () => onSort(leadingSort),
              ),
            ),
            Expanded(
              child: Text('TEAM',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      letterSpacing: 1.6,
                      color: GlassPalette.of(context).textSecondary)),
            ),
            for (final c in shown)
              SizedBox(
                width: c.width,
                child: BoardHeaderCell(
                  label: c.label,
                  alignEnd: true,
                  active: sort == c.id,
                  reversed: reversed,
                  onTap: () => onSort(c.id),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(
      BuildContext context, R r, bool wide, List<BoardColumn<S>> shown) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final mine = highlighted?.call(r) ?? false;
    final cell = theme.textTheme.titleSmall
        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    Widget value(S s, {TextAlign align = TextAlign.end}) {
      final text = format(r, s);
      final empty = text == '—';
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.clip,
        textAlign: align,
        style: cell?.copyWith(
          color: empty ? glass.textSecondary : glass.textPrimary,
          fontWeight: s == sort ? FontWeight.w800 : FontWeight.w600,
        ),
      );
    }

    final Widget content;
    if (wide) {
      content = Row(
        children: [
          SizedBox(
              width: _leadingW,
              child: Align(
                  alignment: Alignment.centerLeft, child: leading(r))),
          Expanded(child: identity(r)),
          for (final c in shown) SizedBox(width: c.width, child: value(c.id)),
        ],
      );
    } else {
      final line = phoneLine?.call(r);
      content = Row(
        children: [
          leading(r),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                identity(r),
                if (line != null) ...[
                  const SizedBox(height: 2),
                  Text(line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: glass.textSecondary)),
                ],
              ],
            ),
          ),
          for (final s in phoneExtras(sort)) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 50,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  value(s),
                  Text(_labelOf(s),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: s == sort
                              ? VortexColors.onTint(
                                  context, theme.colorScheme.primary)
                              : glass.textSecondary)),
                ],
              ),
            ),
          ],
        ],
      );
    }
    return GlassContainer(
      onTap: onTap == null ? null : () => onTap!(r),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      bevel: 10,
      // Your own team keeps the board's faint red wash.
      emphasized: mine,
      child: content,
    );
  }
}

/// One sortable column header: tracked steel caps; the active sort lights
/// red (it is the current selection) with an arrow for its direction. The
/// hit area is the header's full 44 px height.
class BoardHeaderCell extends StatelessWidget {
  final String label;
  final bool alignEnd;
  final bool active;
  final bool reversed;
  final VoidCallback? onTap;

  const BoardHeaderCell({
    super.key,
    required this.label,
    this.alignEnd = false,
    this.active = false,
    this.reversed = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final color = active
        ? VortexColors.onTint(context, theme.colorScheme.primary)
        : glass.textSecondary;
    final text = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              letterSpacing: 1.4,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
        if (active)
          Icon(
            reversed
                ? Icons.arrow_drop_up_rounded
                : Icons.arrow_drop_down_rounded,
            size: 16,
            color: color,
          ),
      ],
    );
    final cell = SizedBox(
      height: 44,
      child: Align(
        alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
        child: text,
      ),
    );
    if (onTap == null) return cell;
    return TapTarget(
      onTap: onTap,
      tooltip: 'Sort by $label',
      semanticLabel: 'Sort by $label',
      selected: active,
      child: cell,
    );
  }
}

/// Phone sort control: a scrolling row of chips; the active one is pushed in
/// (the current selection) and shows its direction. Each chip takes a 44 px tall
/// hit area around its 30 px plate.
class _SortChipRow<S> extends StatelessWidget {
  final List<S> sorts;
  final S active;
  final bool reversed;
  final String Function(S) labelOf;
  final ValueChanged<S> onSort;

  const _SortChipRow({
    required this.sorts,
    required this.active,
    required this.reversed,
    required this.labelOf,
    required this.onSort,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text('SORT',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: glass.textSecondary)),
            ),
          ),
          for (final s in sorts)
            // Centred so the chip keeps its own height; the padding around
            // it is touch area, not plate.
            Center(
              child: TapTarget(
              onTap: () => onSort(s),
              semanticLabel: 'Sort by ${labelOf(s)}',
              selected: s == active,
              hitPadding: const EdgeInsets.fromLTRB(0, 7, 8, 7),
              child: ChipKey(
                selected: s == active,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(labelOf(s),
                        style: theme.textTheme.labelMedium?.copyWith(
                            color: s == active ? null : glass.textSecondary)),
                    if (s == active)
                      Icon(
                        reversed
                            ? Icons.arrow_drop_up_rounded
                            : Icons.arrow_drop_down_rounded,
                        size: 16,
                        color: VortexColors.onTint(
                            context, theme.colorScheme.primary),
                      ),
                  ],
                ),
              ),
            ),
            ),
        ],
      ),
    );
  }
}

/// Tells its builder, lazily, whether the board has finished opening (its
/// first frame is done). Read at row-build time, so rows a lazy list builds
/// later see the current answer.
class _OpenedScope extends StatefulWidget {
  final Widget Function(bool Function() opened) builder;
  const _OpenedScope({required this.builder});

  @override
  State<_OpenedScope> createState() => _OpenedScopeState();
}

class _OpenedScopeState extends State<_OpenedScope> {
  bool _opened = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _opened = true);
  }

  @override
  Widget build(BuildContext context) => widget.builder(() => _opened);
}

/// For one frame after it is created with [quiet], its subtree sees Reduce
/// Motion — so the row's flap-drop entrance and its flaps' opening spin
/// (both decided once, when first built) stay still — then normal motion
/// returns, so later live value changes still flip. The MediaQuery is always
/// there (only its data changes), so the subtree is never remounted.
class _QuietOnArrival extends StatefulWidget {
  final bool quiet;
  final Widget child;

  const _QuietOnArrival({super.key, required this.quiet, required this.child});

  @override
  State<_QuietOnArrival> createState() => _QuietOnArrivalState();
}

class _QuietOnArrivalState extends State<_QuietOnArrival> {
  late bool _quiet = widget.quiet;

  @override
  void initState() {
    super.initState();
    if (_quiet) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _quiet = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    return MediaQuery(
      data: base.copyWith(disableAnimations: _quiet || base.disableAnimations),
      child: widget.child,
    );
  }
}

class _PinnedHeader extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  const _PinnedHeader({required this.height, required this.child});

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
          BuildContext context, double shrinkOffset, bool overlapsContent) =>
      // The panel behind the header is the page: rows scroll under an
      // opaque header strip, never through it.
      SizedBox(height: height, child: child);

  @override
  bool shouldRebuild(_PinnedHeader old) =>
      old.child != child || old.height != height;
}
