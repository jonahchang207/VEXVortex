import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The board's motion grammar, in one place. Everything moves like a
/// concourse board resetting:
///
///  * pages drop into place from just above as they fade in;
///  * rows and cards fall open on their top hinge, cascading top to bottom
///    ([FlapDrop]);
///  * headline numbers roll up digit by digit like a flap drum
///    ([BoardStat]); the split-flap cells themselves live in flap.dart.
///
/// Entrances play when a page opens — never for content that only appears
/// because a list was scrolled — and Reduce Motion turns all of it off.
abstract final class BoardMotion {
  static const page = Duration(milliseconds: 280);
  static const pageOut = Duration(milliseconds: 200);
  static const row = Duration(milliseconds: 340);
  static const stagger = Duration(milliseconds: 35);
  static const maxStaggerSteps = 12;
  static const Curve ease = Curves.easeOutCubic;

  /// How far a page drops in from (fraction of its height).
  static const double pageDrop = 0.012;

  /// Whether an entrance should play here: motion allowed, and the content
  /// is being built because a page opened rather than because a list was
  /// scrolled to it.
  static bool shouldEnter(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return false;
    final pos = Scrollable.maybeOf(context)?.position;
    return !(pos != null && pos.hasPixels && pos.pixels > 0);
  }
}

/// A row or card falling open on its top hinge, the way a flap drops: it
/// starts folded up toward the viewer and swings down into place while it
/// fades in. [index] staggers a list into a top-to-bottom cascade.
///
/// Nested drops don't double up: inside another [FlapDrop] this one is a
/// plain pass-through, so a card inside a grouped row moves once.
class FlapDrop extends StatefulWidget {
  final int index;
  final Widget child;

  const FlapDrop({super.key, required this.index, required this.child});

  @override
  State<FlapDrop> createState() => _FlapDropState();
}

class _FlapDropState extends State<FlapDrop>
    with SingleTickerProviderStateMixin {
  // Created eagerly: a nested drop never touches it, and a lazy controller
  // first read in dispose() would look up its ticker on a dead element.
  late final AnimationController _c;
  bool _decided = false;
  bool _nested = false;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: BoardMotion.row, value: 1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    _nested = context.findAncestorWidgetOfExactType<_DropScope>() != null;
    if (_nested || !BoardMotion.shouldEnter(context)) return;
    _c.value = 0;
    final step = widget.index.clamp(0, BoardMotion.maxStaggerSteps);
    Future<void>.delayed(BoardMotion.stagger * step, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_nested) return widget.child;
    return _DropScope(
      child: AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (context, child) {
          final t = BoardMotion.ease.transform(_c.value);
          // Folded 70° toward the viewer about the top edge, swinging down.
          // The same two wrappers at rest (opacity 1, no rotation): dropping
          // them when the swing ends would remount the row and restart every
          // flap inside it.
          final angle = (1 - t) * 70 * math.pi / 180;
          return Opacity(
            opacity: t.clamp(0, 1),
            child: Transform(
              alignment: Alignment.topCenter,
              transform: t >= 1
                  ? Matrix4.identity()
                  : (Matrix4.identity()
                    ..setEntry(3, 2, 0.0012)
                    ..rotateX(angle)),
              child: child,
            ),
          );
        },
      ),
    );
  }
}

/// For content inside a container that has its own entrance (a panel
/// sliding in, a card crossfading): its rows arrive with it instead of
/// cascading as well — one entrance per container.
class NoFlapDrop extends StatelessWidget {
  final Widget child;

  const NoFlapDrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) => _DropScope(child: child);
}

class _DropScope extends InheritedWidget {
  const _DropScope({required super.child});

  @override
  bool updateShouldNotify(_DropScope oldWidget) => false;
}

/// A headline number that rolls into place like a flap drum when its page
/// opens: each digit runs up through the digits before it and lands, left
/// to right. Non-digits (%, ., /, letters) are set at once. Later value
/// changes simply show the new value. No cells — this is for stats in
/// running panels, where full flaps would be too heavy.
class BoardStat extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final TextAlign textAlign;

  const BoardStat(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
  });

  @override
  State<BoardStat> createState() => _BoardStatState();
}

class _BoardStatState extends State<BoardStat>
    with SingleTickerProviderStateMixin {
  // Each digit rolls through this many steps; the whole roll is short.
  static const _steps = 6;
  late final AnimationController _c;
  bool _decided = false;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
      value: 1,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    if (!BoardMotion.shouldEnter(context)) return;
    _c.value = 0;
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return Semantics(
      label: widget.text,
      excludeSemantics: true,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          if (_c.value >= 1) {
            return Text(widget.text, style: style, textAlign: widget.textAlign);
          }
          final chars = widget.text.split('');
          final digits = chars.where((c) => _isDigit(c)).length;
          var d = 0;
          final out = StringBuffer();
          for (final c in chars) {
            if (!_isDigit(c)) {
              out.write(c);
              continue;
            }
            // Each digit's own window of the roll, cascading left to right.
            final startAt = digits <= 1 ? 0.0 : 0.45 * d / (digits - 1);
            final local =
                ((_c.value - startAt) / (1 - startAt)).clamp(0.0, 1.0);
            final stepsLeft = (_steps * (1 - Curves.easeOut.transform(local)))
                .round();
            final target = int.parse(c);
            out.write('${(target - stepsLeft) % 10}');
            d++;
          }
          return Text(out.toString(),
              style: style.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()]),
              textAlign: widget.textAlign);
        },
      ),
    );
  }

  static bool _isDigit(String c) {
    final u = c.codeUnitAt(0);
    return u >= 0x30 && u <= 0x39;
  }
}
