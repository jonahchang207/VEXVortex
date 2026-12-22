/// The board's controls, cut from the same metal as its panels
/// (`theme/machined.dart`): keys you press down, toggles in milled slots,
/// gauges as filled grooves.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/colors.dart';
import '../theme/machined.dart';
import 'glass_container.dart';

const _clear = Color(0x00000000);

// ───────────────────────────── keys ─────────────────────────────

/// The look of a button: a key with a side [wall] that travels down when
/// pressed. [fill], [edge] and [ink] are its face, frame line and label.
/// [enamel] keys lighten on hover, plain metal ones warm their edge instead.
///
/// A call site's own `backgroundColor` repaints the face.
ButtonStyle machinedKey({
  required Color fill,
  required Color edge,
  required Color ink,
  Color? disabledInk,
  double wall = 3,
  double shadow = .6,
  bool enamel = false,
}) {
  const none = WidgetStatePropertyAll(_clear);
  return ButtonStyle(
    backgroundColor: none,
    overlayColor: none,
    shadowColor: none,
    surfaceTintColor: none,
    elevation: const WidgetStatePropertyAll(0),
    side: const WidgetStatePropertyAll(BorderSide.none),
    shape: const WidgetStatePropertyAll(_KeyShape()),
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled)
          ? (disabledInk ?? ink).withValues(alpha: .38)
          : ink,
    ),
    backgroundBuilder: (context, states, child) {
      // The builder runs in the button's own context, which is the only way
      // to see a colour passed by the call site.
      final button = context.widget;
      final own = button is ButtonStyleButton
          ? button.style?.backgroundColor?.resolve(states)
          : null;
      return _Key(
        states: states,
        fill: own != null && own.a > 0 ? own : fill,
        edge: edge,
        wall: wall,
        shadow: shadow,
        enamel: enamel,
        child: child!,
      );
    },
  );
}

/// A plate-radius silhouette whose clip runs well outside the box.
/// OutlinedButton clips to its shape once it has a backgroundBuilder, which
/// would cut off the key's cast shadow and focus ring.
class _KeyShape extends OutlinedBorder {
  const _KeyShape({super.side});

  static const double _spill = 32;

  Path _path(Rect rect) =>
      Path()..addRRect(VortexShapes.droplet.toRRect(rect.inflate(_spill)));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  OutlinedBorder copyWith({BorderSide? side}) =>
      _KeyShape(side: side ?? this.side);

  @override
  ShapeBorder scale(double t) => this;

  @override
  bool operator ==(Object other) => other is _KeyShape && other.side == side;

  @override
  int get hashCode => side.hashCode;
}

class _Key extends StatefulWidget {
  final Set<WidgetState> states;
  final Color fill;
  final Color edge;
  final double wall;
  final double shadow;
  final bool enamel;
  final Widget child;

  const _Key({
    required this.states,
    required this.fill,
    required this.edge,
    required this.wall,
    required this.shadow,
    required this.enamel,
    required this.child,
  });

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  /// Where a finger went down. In a scroll view the button's own pressed
  /// state arrives together with the release on a quick tap, so the key
  /// would never be seen to move.
  Offset? _down;

  void _release() {
    if (_down != null) setState(() => _down = null);
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final off = widget.states.contains(WidgetState.disabled);
    final pressed =
        !off && (_down != null || widget.states.contains(WidgetState.pressed));
    final hovered = !off && widget.states.contains(WidgetState.hovered);
    final ring =
        !off &&
        widget.states.contains(WidgetState.focused) &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final wall = off ? 0.0 : widget.wall;
    final travel = math.max(0.0, wall - 1);

    return Listener(
      onPointerDown: off
          ? null
          : (e) {
              if (e.buttons == kPrimaryButton) {
                setState(() => _down = e.position);
              }
            },
      // A finger that starts scrolling is not pressing the key.
      onPointerMove: (e) {
        if (_down != null && (e.position - _down!).distance > kTouchSlop) {
          _release();
        }
      },
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedRectangleBorder(
            borderRadius: VortexShapes.droplet,
            side: ring
                ? BorderSide(
                    color: primary,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : BorderSide.none,
          ),
        ),
        child: TweenAnimationBuilder<Offset>(
          // dx = hover, dy = press.
          tween: Tween(end: Offset(hovered ? 1 : 0, pressed ? 1 : 0)),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Duration(milliseconds: pressed ? 70 : 140),
          curve: Curves.easeOut,
          builder: (context, v, child) {
            var fill = off ? glass.fill : widget.fill;
            var edge = off ? glass.border : widget.edge;
            if (!off) {
              if (widget.enamel) {
                fill = BoardLight.lift(fill, .06 * v.dx);
                edge = BoardLight.lift(edge, .06 * v.dx);
              } else {
                edge = Color.lerp(edge, primary, .65 * v.dx)!;
              }
            }
            final sink = travel * v.dy;
            return DecoratedBox(
              decoration: MachinedDecoration(
                fill: fill,
                edge: edge,
                radius: VortexShapes.droplet,
                wall: wall,
                sink: sink,
                shadow: off ? 0 : widget.shadow * (1 - .7 * v.dy),
                grain: widget.enamel ? 0 : 1,
              ),
              // Centre the label on the face, then ride it down. Whole
              // pixels at rest keep the text sharp.
              child: Transform.translate(
                offset: Offset(0, sink - (wall ~/ 2)),
                child: child,
              ),
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}

// ─────────────────────── switch and checkbox ───────────────────────

/// Keyboard focus and Space/Enter for a control. [builder] is told whether
/// to draw the focus ring.
class _Activatable extends StatefulWidget {
  final VoidCallback? onActivate;
  final Widget Function(bool focused) builder;

  const _Activatable({required this.onActivate, required this.builder});

  @override
  State<_Activatable> createState() => _ActivatableState();
}

class _ActivatableState extends State<_Activatable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final activate = widget.onActivate;
    return FocusableActionDetector(
      enabled: activate != null,
      mouseCursor: activate == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      shortcuts: kActivateShortcuts,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            activate?.call();
            return null;
          },
        ),
      },
      child: widget.builder(_focused),
    );
  }
}

/// [child] with a 2 px red ring held 2 px off it: flush, it would vanish into
/// a switch that is already red.
Widget _ringed(BuildContext context, bool focused, Widget child) => Stack(
  clipBehavior: Clip.none,
  children: [
    child,
    if (focused)
      Positioned(
        left: -4,
        top: -4,
        right: -4,
        bottom: -4,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: VortexShapes.pebble,
              border: Border.all(
                color: Theme.of(context).colorScheme.primary,
                width: 2,
              ),
            ),
          ),
        ),
      ),
  ],
);

/// A toggle in a milled slot: slide it right and the slot's floor is red.
/// Tap, Space/Enter, drag or flick.
class MachinedSwitch extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  const MachinedSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  @override
  State<MachinedSwitch> createState() => _MachinedSwitchState();
}

class _MachinedSwitchState extends State<MachinedSwitch>
    with SingleTickerProviderStateMixin {
  static const _width = 46.0, _height = 26.0, _toggle = 22.0, _inset = 3.0;
  static const _travel = _width - _toggle - 2 * _inset;

  /// 0 = off, 1 = on; also where the finger has dragged the toggle to.
  late final AnimationController _position = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );

  // Kept here because a drag can be cancelled while the switch is being
  // removed, when looking up MediaQuery is no longer allowed.
  bool _instant = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _instant = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void didUpdateWidget(MachinedSwitch old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _settle();
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  /// Slides to where [MachinedSwitch.value] says, from wherever it is now.
  void _settle() {
    final target = widget.value ? 1.0 : 0.0;
    if (_instant) {
      _position.value = target;
    } else {
      _position.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    }
  }

  void _dragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final next = velocity.abs() > 300 ? velocity > 0 : _position.value > 0.5;
    if (next != widget.value) widget.onChanged?.call(next);
    // If the value changes, didUpdateWidget turns this round before a frame.
    _settle();
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final VoidCallback? flip = enabled
        ? () => widget.onChanged!(!widget.value)
        : null;
    final metal = glass.textSecondary;

    final slot = AnimatedBuilder(
      animation: _position,
      builder: (context, _) {
        final t = _position.value;
        return SizedBox(
          width: _width,
          height: _height,
          child: DecoratedBox(
            decoration: MachinedDecoration(
              fill: Color.lerp(scheme.surface, scheme.primary, t)!,
              edge: Color.lerp(glass.border, scheme.primary, t)!,
              radius: VortexShapes.droplet,
              machining: Machining.recessed,
            ),
            // The toggle's shadow stays inside the cut.
            child: ClipRRect(
              borderRadius: VortexShapes.droplet,
              child: Stack(
                children: [
                  Positioned(
                    left: _inset + _travel * t,
                    top: _inset,
                    width: _toggle,
                    height: _height - 2 * _inset,
                    child: DecoratedBox(
                      decoration: MachinedDecoration(
                        fill: metal,
                        edge: BoardLight.fall(metal, .18),
                        radius: VortexShapes.chip,
                        wall: 2,
                        shadow: .7,
                      ),
                      child: const CustomPaint(painter: _Knurl()),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    return Semantics(
      container: true,
      toggled: widget.value,
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      onTap: flip,
      child: _Activatable(
        onActivate: flip,
        builder: (focused) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          dragStartBehavior: DragStartBehavior.down,
          onTap: flip,
          onHorizontalDragUpdate: enabled
              ? (d) => _position.value += d.primaryDelta! / _travel
              : null,
          onHorizontalDragEnd: enabled ? _dragEnd : null,
          onHorizontalDragCancel: enabled ? _settle : null,
          child: SizedBox(
            width: _width,
            height: 44,
            child: Center(
              child: Opacity(
                opacity: enabled ? 1 : .38,
                child: _ringed(context, focused, slot),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Three grip lines cut into the toggle: dark groove, lit far side.
class _Knurl extends CustomPainter {
  const _Knurl();

  @override
  void paint(Canvas canvas, Size size) {
    // The face stops 2 px short of the box: that is the toggle's wall.
    final face = size.height - 2;
    final x = (size.width / 2).floorToDouble();
    final dark = Paint()..color = BoardLight.shade;
    final light = Paint()..color = const Color(0x40FFFFFF);
    for (final dx in const [-4.0, 0.0, 4.0]) {
      canvas
        ..drawRect(Rect.fromLTWH(x + dx - 1, 5, 1, face - 10), dark)
        ..drawRect(Rect.fromLTWH(x + dx, 5, 1, face - 10), light);
    }
  }

  @override
  bool shouldRepaint(_Knurl old) => false;
}

/// An inset square; checked, a red key with a tick stands in it.
class MachinedCheckbox extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  const MachinedCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final enabled = onChanged != null;
    final VoidCallback? flip = enabled ? () => onChanged!(!value) : null;

    final box = SizedBox.square(
      dimension: 22,
      child: DecoratedBox(
        decoration: MachinedDecoration(
          fill: Theme.of(context).colorScheme.surface,
          edge: glass.textSecondary,
          radius: VortexShapes.chip,
          machining: Machining.recessed,
        ),
        // The key's shadow stays inside the inset.
        child: ClipRRect(
          borderRadius: VortexShapes.chip,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: AnimatedOpacity(
              opacity: value ? 1 : 0,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 100),
              curve: Curves.easeOut,
              child: DecoratedBox(
                decoration: MachinedDecoration(
                  fill: VortexColors.vexRed,
                  edge: BoardLight.fall(VortexColors.vexRed, .2),
                  radius: VortexShapes.chip,
                  wall: 2,
                  shadow: .5,
                ),
                child: const Align(
                  alignment: Alignment(0, -.6),
                  child: Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: VortexColors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return Semantics(
      container: true,
      checked: value,
      enabled: enabled,
      label: semanticLabel,
      onTap: flip,
      child: _Activatable(
        onActivate: flip,
        builder: (focused) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: flip,
          child: SizedBox(
            width: 40,
            height: 44,
            child: Center(
              child: Opacity(
                opacity: enabled ? 1 : .38,
                child: _ringed(context, focused, box),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A settings row around a control: the whole row taps, and a screen reader
/// hears the title and the state as one thing. Keyboard focus stays on the
/// control so its ring shows where it is.
Widget _row({
  required VoidCallback? onTap,
  required Widget title,
  Widget? subtitle,
  Widget? leading,
  Widget? trailing,
  EdgeInsetsGeometry? contentPadding,
  bool dense = false,
}) => MergeSemantics(
  child: MouseRegion(
    cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: onTap,
      child: ListTile(
        enabled: onTap != null,
        title: title,
        subtitle: subtitle,
        leading: leading,
        trailing: trailing,
        contentPadding: contentPadding,
        dense: dense,
      ),
    ),
  ),
);

/// [MachinedSwitch] as a settings row.
class MachinedSwitchTile extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;

  const MachinedSwitchTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.contentPadding,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) => _row(
    onTap: onChanged == null ? null : () => onChanged!(!value),
    title: title,
    subtitle: subtitle,
    contentPadding: contentPadding,
    dense: dense,
    trailing: MachinedSwitch(value: value, onChanged: onChanged),
  );
}

/// [MachinedCheckbox] as a settings row, the box leading.
class MachinedCheckboxTile extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;

  const MachinedCheckboxTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.contentPadding,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) => _row(
    onTap: onChanged == null ? null : () => onChanged!(!value),
    title: title,
    contentPadding: contentPadding,
    dense: dense,
    leading: MachinedCheckbox(value: value, onChanged: onChanged),
  );
}

// ───────────────────────────── gauge ─────────────────────────────

/// A progress bar: a groove milled into the panel with a rounded bar of
/// [fill] in it. Takes all the width it is given. Painted with 1 px lines,
/// no blur, so a long list of them stays cheap.
class Gauge extends StatelessWidget {
  final double value;
  final double height;
  final Color fill;

  const Gauge({
    super.key,
    required this.value,
    required this.height,
    required this.fill,
  });

  @override
  Widget build(BuildContext context) {
    final v = value.isNaN ? 0.0 : value.clamp(0.0, 1.0);
    // The same semantics a LinearProgressIndicator reports.
    return Semantics(
      role: ui.SemanticsRole.progressBar,
      minValue: '0',
      maxValue: '100',
      value: '${(v * 100).round()}',
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: CustomPaint(
          painter: _GaugePainter(
            v,
            fill,
            Theme.of(context).colorScheme.surface,
          ),
        ),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  final double value;
  final Color fill;
  final Color groove;

  const _GaugePainter(this.value, this.fill, this.groove);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final box = Offset.zero & size;
    final radius = math.min(VortexShapes.chip.topLeft.x, size.height / 2);
    final slot = RRect.fromRectAndRadius(box, Radius.circular(radius));
    canvas
      // The lit lip under the cut.
      ..drawRRect(
        slot.shift(const Offset(0, 1)),
        Paint()..color = BoardLight.highlightFaint,
      )
      ..drawRRect(slot, Paint()..shader = BoardLight.slot(box, groove))
      ..save()
      ..clipRRect(slot)
      // The top lip's shadow.
      ..drawRect(
        Rect.fromLTWH(0, 0, size.width, 1),
        Paint()..color = BoardLight.shade,
      )
      ..restore();

    final room = size.width - 2;
    final tall = size.height - 2;
    if (value <= 0 || room <= 0 || tall <= 0) return;
    // Never thinner than a nub, or a small value looks like none.
    final width = math.min(room, math.max(size.height, room * value));
    final rect = Rect.fromLTWH(1, 1, width, tall);
    final bar = RRect.fromRectAndRadius(
      rect,
      Radius.circular(math.min(math.max(1, radius - 1), tall / 2)),
    );
    canvas
      ..drawRRect(
        bar,
        Paint()
          ..shader = ui.Gradient.linear(
            rect.topCenter,
            rect.bottomCenter,
            [BoardLight.lift(fill, .2), fill, BoardLight.fall(fill, .28)],
            const [0, .45, 1],
          ),
      )
      ..save()
      ..clipRRect(bar);
    if (tall >= 4) {
      canvas
        ..drawRect(
          Rect.fromLTWH(1, 1, width, 1),
          Paint()..color = const Color(0x59FFFFFF),
        )
        ..drawRect(
          Rect.fromLTWH(1, tall, width, 1),
          Paint()..color = const Color(0x40000000),
        );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.value != value || old.fill != fill || old.groove != groove;
}

// ───────────────────────────── chips ─────────────────────────────

/// A small selectable plate (sort, interval): standing proud until chosen,
/// then pushed in and framed red, so the state reads from depth as well as
/// colour. Looks only: wrap it in a `TapTarget`. Its size never changes.
class ChipKey extends StatelessWidget {
  final bool selected;
  final Widget child;

  /// Inside the 1 px frame; 2 px of wall is added underneath.
  final EdgeInsetsGeometry padding;

  const ChipKey({
    super.key,
    required this.selected,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
  });

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Duration(milliseconds: selected ? 70 : 140),
      curve: Curves.easeOut,
      padding: padding,
      // The decoration's own padding carries the label down with the face.
      // Sunk by its whole wall, the face keeps its height but sits 2 px
      // lower, darker, with no shadow.
      decoration: MachinedDecoration(
        fill: selected
            ? BoardLight.fall(glass.fillStrong, .4)
            : glass.fillStrong,
        edge: selected ? Theme.of(context).colorScheme.primary : glass.border,
        radius: VortexShapes.chip,
        wall: 2,
        sink: selected ? 2 : 0,
        shadow: selected ? 0 : .4,
        grain: 1,
      ),
      child: child,
    );
  }
}
