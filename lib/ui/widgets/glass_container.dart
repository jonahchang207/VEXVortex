import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/colors.dart';
import 'board_motion.dart';

/// Keys that activate a focused stone / chip / nav stone. Passed explicitly
/// to every `FocusableActionDetector` because Flutter's *web* default
/// shortcut map doesn't bind Enter to [ActivateIntent] (verified in the
/// browser: Tab reached a card and drew its focus ring, Enter did nothing).
const Map<ShortcutActivator, Intent> kActivateShortcuts = {
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

/// Shape language: the departure board. Square-shouldered steel panels
/// (6), plates and badges (4), chips and flap cells (3). The names are
/// historical — call sites across the app still say pebble/droplet/chip.
class VortexShapes {
  /// Panel / row silhouette.
  static const BorderRadius pebble = BorderRadius.all(Radius.circular(6));

  /// Plate silhouette (badges, small tiles, buttons).
  static const BorderRadius droplet = BorderRadius.all(Radius.circular(4));

  /// Chip / flap-cell silhouette.
  static const BorderRadius chip = BorderRadius.all(Radius.circular(3));
}

/// The VEX Vortex panel: a steel-framed board panel. Solid and opaque (the
/// water lives in the backdrop), one hairline frame, no sheen. Emphasized
/// panels sit a half-step lighter. Tappable panels light their frame on
/// hover and dip on press — boards don't bounce.
class GlassContainer extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;

  /// Maps onto the two shape steps: values <= 12 resolve to the droplet
  /// (chips, badges, small tiles), everything else to the pebble (content
  /// cards, rows, sections).
  final double bevel;

  /// Accepted so existing call sites keep compiling; ignored — the solid
  /// card design has no blur anywhere.
  final double blur;
  final bool emphasized;
  final Color? tint;
  final VoidCallback? onTap;

  const GlassContainer({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.bevel = 14,
    this.blur = 24,
    this.emphasized = false,
    this.tint,
    this.onTap,
  });

  @override
  State<GlassContainer> createState() => _GlassContainerState();
}

class _GlassContainerState extends State<GlassContainer> {
  bool _pressed = false;

  /// Pointer hovering (desktop): the stone lifts a touch and its hairline
  /// brightens toward river teal. Never true on touch.
  bool _hovered = false;

  /// Reached by keyboard (Tab): a 2 px river-teal ring traces the pebble.
  /// Only shown in keyboard highlight mode, never after a tap.
  bool _focused = false;

  static const _hoverDuration = Duration(milliseconds: 120);

  @override
  Widget build(BuildContext context) {
    if (RowGroupScope.of(context)) return _buildFlat(context);
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final radius =
        widget.bevel <= 12 ? VortexShapes.droplet : VortexShapes.pebble;
    final hovered = _hovered && widget.onTap != null;

    // Both appearances carry a cool hairline: stone-on-water needs a defined
    // edge — a shadow alone leaves the card looking like a smudge in the
    // currents behind it.
    const hairline = 1.0;
    final shape = RoundedRectangleBorder(
      borderRadius: radius,
      side: _focused
          ? BorderSide(color: primary, width: 2)
          : hovered
              ? BorderSide(
                  color: Color.lerp(glass.border, primary, 0.65)!,
                  width: 1,
                )
              : BorderSide(color: glass.border, width: hairline),
    );

    final fill = widget.tint != null
        ? Color.alphaBlend(widget.tint!.withValues(alpha: 0.12), glass.fill)
        : (widget.emphasized ? glass.fillStrong : glass.fill);

    final Widget inner =
        Padding(padding: widget.padding, child: widget.child);

    Widget result = AnimatedContainer(
      duration: _hoverDuration,
      curve: Curves.easeOut,
      margin: widget.margin,
      decoration: ShapeDecoration(
        color: fill,
        shape: shape,
        shadows: isDark
            ? null
            : [
                BoxShadow(
                  color: glass.shadow,
                  blurRadius: 6,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: inner,
    );

    if (widget.onTap != null) {
      final onTap = widget.onTap!;
      result = FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        shortcuts: kActivateShortcuts,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              onTap();
              return null;
            },
          ),
        },
        child: result,
      );
      result = GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        behavior: HitTestBehavior.opaque,
        child: AnimatedOpacity(
          opacity: _pressed ? 0.78 : 1,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          child: result,
        ),
      );
    }

    return result;
  }

  /// A row inside a [GroupedRow] panel: no stone of its own — the panel is
  /// the surface. Hover and focus draw an inset rounded highlight (inset so
  /// it never meets the panel's curved corners); a highlighted row (tint)
  /// keeps a soft wash; press is an opacity dip, not a spring.
  Widget _buildFlat(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final hovered = _hovered && widget.onTap != null;
    // A highlighted row (your own team on a board) keeps a 6% wash — the
    // board's own-row tint in DESIGN.md, and the pair contrast_test checks.
    final base = widget.tint != null
        ? widget.tint!.withValues(alpha: 0.06)
        : widget.emphasized
            ? primary.withValues(alpha: 0.06)
            : primary.withValues(alpha: 0);
    final wash = hovered || _focused
        ? Color.alphaBlend(primary.withValues(alpha: 0.08), base)
        : base;
    Widget result = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: AnimatedContainer(
        duration: _hoverDuration,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: wash,
          borderRadius: VortexShapes.droplet,
          border: _focused ? Border.all(color: primary, width: 1.5) : null,
        ),
        child: Padding(padding: widget.padding, child: widget.child),
      ),
    );
    if (widget.onTap == null) return result;
    final onTap = widget.onTap!;
    result = FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      shortcuts: kActivateShortcuts,
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: result,
    );
    return GestureDetector(
      onTap: onTap,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      behavior: HitTestBehavior.opaque,
      child: AnimatedOpacity(
        opacity: _pressed ? 0.7 : 1,
        duration: const Duration(milliseconds: 120),
        child: result,
      ),
    );
  }
}

/// Marks a subtree as one row of a [GroupedRow] panel; a [GlassContainer]
/// inside it renders flat (see `_buildFlat`) and drops its margin.
class RowGroupScope extends InheritedWidget {
  const RowGroupScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RowGroupScope>() != null;

  @override
  bool updateShouldNotify(RowGroupScope oldWidget) => false;
}

/// Wraps [itemBuilder] so every row of a list becomes one slice of a single
/// pebble panel: a list reads as one stone with lines on it, not a stack of
/// separate cards. Keeps lists lazy (each row paints only its own slice).
IndexedWidgetBuilder grouped(int count, IndexedWidgetBuilder itemBuilder) =>
    (context, i) => GroupedRow(
          index: i,
          count: count,
          child: itemBuilder(context, i),
        );

/// A short, non-lazy list as one grouped panel (see [grouped]): every
/// child becomes a row of the same board.
class GroupedColumn extends StatelessWidget {
  final List<Widget> children;

  const GroupedColumn({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, c) in children.indexed)
          GroupedRow(index: i, count: children.length, child: c),
      ],
    );
  }
}

/// One slice of a grouped panel: the first row carries the pebble's top
/// corners and edge, the last its bottom, every row the side edges, and rows
/// after the first a hairline divider inset from the sides.
class GroupedRow extends StatelessWidget {
  final int index;
  final int count;
  final Widget child;

  const GroupedRow({
    super.key,
    required this.index,
    required this.count,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final first = index == 0, last = index == count - 1;
    return CustomPaint(
      painter: _GroupSlicePainter(
        fill: glass.fill,
        edge: glass.border,
        edgeWidth: isDark ? 1.0 : 0.5,
        first: first,
        last: last,
      ),
      child: Padding(
        padding: EdgeInsets.only(top: first ? 4 : 0, bottom: last ? 4 : 0),
        // The panel slice stays put; the row on it falls open, so a board
        // resets top to bottom when its page opens.
        child: RowGroupScope(child: FlapDrop(index: index, child: child)),
      ),
    );
  }
}

class _GroupSlicePainter extends CustomPainter {
  final Color fill;
  final Color edge;
  final double edgeWidth;
  final bool first;
  final bool last;

  const _GroupSlicePainter({
    required this.fill,
    required this.edge,
    required this.edgeWidth,
    required this.first,
    required this.last,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const p = VortexShapes.pebble;
    final rrect = RRect.fromRectAndCorners(
      Offset.zero & size,
      topLeft: first ? p.topLeft : Radius.zero,
      topRight: first ? p.topRight : Radius.zero,
      bottomLeft: last ? p.bottomLeft : Radius.zero,
      bottomRight: last ? p.bottomRight : Radius.zero,
    );
    canvas.drawRRect(rrect, Paint()..color = fill);
    // Outline, minus the edges shared with the neighbouring slices.
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(
      -2,
      first ? -2 : edgeWidth,
      size.width + 2,
      last ? size.height + 2 : size.height - edgeWidth,
    ));
    canvas.drawRRect(
      rrect.deflate(edgeWidth / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = edgeWidth
        ..color = edge,
    );
    canvas.restore();
    if (!first) {
      canvas.drawLine(
        const Offset(16, 0),
        Offset(size.width - 16, 0),
        Paint()
          ..strokeWidth = 0.5
          ..color = edge,
      );
    }
  }

  @override
  bool shouldRepaint(_GroupSlicePainter old) =>
      old.fill != fill ||
      old.edge != edge ||
      old.edgeWidth != edgeWidth ||
      old.first != first ||
      old.last != last;
}

/// Droplet status chip: a tinted fill at 15% of [color], one corner pulled
/// tight, text/foreground drawn via `VortexColors.onTint` (a darkened/
/// lightened, text-grade derivative of [color] — the raw fill colour is not
/// contrast-safe as text on its own wash), no border. With no [color], the
/// fill falls back to a neutral wash of `glass.textSecondary`.
class GlassChip extends StatelessWidget {
  final Widget child;
  final Color? color;
  final EdgeInsetsGeometry padding;

  const GlassChip({
    super.key,
    required this.child,
    this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final tint = color;
    Widget content = Padding(padding: padding, child: child);
    if (tint != null) {
      final onTint = VortexColors.onTint(context, tint);
      content = IconTheme.merge(
        data: IconThemeData(color: onTint),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: onTint, fontWeight: FontWeight.w700),
          child: content,
        ),
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        // Untinted fallback: a neutral wash of textSecondary (same treatment
        // as EmptyState's icon circle) — glass.fillStrong is near-white in
        // light mode and reads as invisible against the card surface.
        color: tint?.withValues(alpha: 0.15) ??
            glass.textSecondary.withValues(alpha: 0.3),
        shape:
            const RoundedRectangleBorder(borderRadius: VortexShapes.chip),
      ),
      child: content,
    );
  }
}
