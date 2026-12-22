import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/colors.dart';
import '../theme/machined.dart';

/// The board's signature: text set in split-flap cells. Each character is
/// printed across two black leaves hung on a hinge. When a page opens, every
/// cell spins its drum (digits through digits, letters through letters) and
/// lands on its character in a left-to-right cascade, like a concourse board
/// resetting; when a value changes later, the changed cells flip once. While
/// a flap moves its hinge line shows across the middle; once it settles the
/// line eases back to a faint split so the character reads cleanly. Reduce
/// Motion skips all of it. Flaps are black in both appearances: a board in
/// daylight still has black flaps.
///
/// Use it for the few values that are the board's actual "destinations":
/// match codes, ranks, dates, countdowns, the wordmark. Running text never
/// flaps.
class FlapText extends StatelessWidget {
  final String text;

  /// Cap height-ish size of the characters; cells scale with it.
  final double size;

  /// Pad to at least this many cells (right-aligned), so a column of ranks
  /// or codes lines up like a board column.
  final int minCells;

  /// Ink for the characters (letter white by default; green for a lamp).
  final Color? ink;

  /// Blank flaps go before the text (a right-aligned number column, like
  /// ranks) or after it (a left-aligned code column, like Q1 / Q11).
  final bool padLeft;

  /// Spin up only the first time this text is shown in the session (the
  /// wordmark: it resets once when the app opens, not on every page).
  final bool introOnce;

  /// Whether the cells spin up at all when first shown. Off for values that
  /// appear as a side effect of a frequent gesture (a map pin uncovered by
  /// zooming), where a board resetting on every pinch would be noise.
  final bool intro;

  const FlapText(
    this.text, {
    super.key,
    this.size = 16,
    this.minCells = 0,
    this.ink,
    this.padLeft = true,
    this.introOnce = false,
    this.intro = true,
  });

  static final _introduced = <String>{};

  @override
  Widget build(BuildContext context) {
    final chars = text.toUpperCase().split('');
    final pad = (minCells - chars.length).clamp(0, 12);
    final intro = this.intro && (!introOnce || _introduced.add(text));
    final blanks = List.filled(pad, ' ');
    final cells = padLeft ? [...blanks, ...chars] : [...chars, ...blanks];
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, c) in cells.indexed) ...[
            if (i > 0) SizedBox(width: size * 0.12),
            _FlapCell(char: c, size: size, index: i, ink: ink, intro: intro),
          ],
        ],
      ),
    );
  }
}

/// Flaps in this subtree arrive already settled: for content that comes in
/// with a container that has its own entrance, or that is swapped often
/// enough that a spin every time would be noise. Later value changes still
/// flip.
class QuietFlaps extends InheritedWidget {
  const QuietFlaps({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<QuietFlaps>() != null;

  @override
  bool updateShouldNotify(QuietFlaps oldWidget) => false;
}

class _FlapCell extends StatefulWidget {
  final String char;
  final double size;
  final int index;
  final Color? ink;
  final bool intro;

  const _FlapCell({
    required this.char,
    required this.size,
    required this.index,
    this.ink,
    this.intro = true,
  });

  @override
  State<_FlapCell> createState() => _FlapCellState();
}

class _FlapCellState extends State<_FlapCell> with TickerProviderStateMixin {
  // The drums a real flap unit turns through. A cell walks its own drum up
  // to the target, so digits roll through digits and letters through
  // letters.
  static const _digits = '0123456789';
  static const _letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';

  /// One leaf falling about the hinge: the old character's top half on its
  /// front, the new one's bottom half on its back.
  late final AnimationController _flip;

  /// The strong hinge line across the middle. Visible while the flap is
  /// moving, faded out once it settles so only the faint split remains.
  late final AnimationController _hinge;

  @override
  void initState() {
    super.initState();
    // Eager, for the same reason as FlapDrop's controller.
    _flip = AnimationController(vsync: this, value: 1);
    // Taken now, not lazily: first read after a change, they would already
    // hold the new character and the old one would never be seen to fall.
    _from = _to = widget.char;
    _hinge = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
      value: 0,
    );
  }

  late String _from;
  late String _to;

  /// Bumped whenever a new run starts, so an older run stops where it is.
  int _run = 0;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // On open, spin the drum up to the character — like the board in a
    // concourse resetting. Not under Reduce Motion, not for blank flaps,
    // and not for cells that only appear because a list was scrolled (the
    // page already opened; the board shouldn't keep clattering).
    final reduce = MediaQuery.of(context).disableAnimations;
    final scrolled = (() {
      final pos = Scrollable.maybeOf(context)?.position;
      return pos != null && pos.hasPixels && pos.pixels > 0;
    })();
    if (!widget.intro ||
        reduce ||
        scrolled ||
        QuietFlaps.of(context) ||
        widget.char.trim().isEmpty) {
      return;
    }
    final sequence = _intro(widget.char, widget.index);
    _from = ' ';
    _to = ' ';
    _flip.value = 1;
    _hinge.value = 1;
    _play(
      sequence,
      perFlip: const Duration(milliseconds: 70),
      delay: Duration(milliseconds: 60 + 55 * widget.index),
    );
  }

  /// The characters a cell shows on its way to [target]: a few steps back
  /// along its drum, ending on the target. The step count varies by
  /// position so the cells don't land in lockstep.
  static List<String> _intro(String target, int index) {
    final drum = _digits.contains(target)
        ? _digits
        : _letters.contains(target)
            ? _letters
            : null;
    if (drum == null) return [target];
    final steps = 3 + (index * 7 + target.codeUnitAt(0)) % 5; // 3..7
    final at = drum.indexOf(target);
    return [
      for (var k = steps; k >= 1; k--)
        drum[(at - k) % drum.length], // Dart's % wraps negatives
      target,
    ];
  }

  @override
  void didUpdateWidget(_FlapCell old) {
    super.didUpdateWidget(old);
    if (old.char == widget.char) return;
    if (MediaQuery.of(context).disableAnimations) {
      _run++;
      setState(() {
        _playing = false;
        _from = _to = widget.char;
        _flip.value = 1;
        _hinge.value = 0;
      });
      return;
    }
    // A live change: one flap, cascading a beat behind the cell to its left.
    _play(
      [widget.char],
      perFlip: const Duration(milliseconds: 220),
      delay: Duration(milliseconds: 45 * widget.index),
    );
  }

  /// True while a run is flipping this cell. When false the cell always
  /// shows its real character, whatever happened to the last run.
  bool _playing = false;
  Timer? _watchdog;

  Future<void> _play(
    List<String> sequence, {
    required Duration perFlip,
    required Duration delay,
  }) async {
    final run = ++_run;
    _playing = true;
    // The hinge shows while the flap moves.
    _hinge.animateTo(1, duration: const Duration(milliseconds: 120));
    // Watchdog: a run that hasn't landed well past its own length (a muted
    // ticker, a cancelled flip) is finished by force, so no cell can be
    // left frozen on a drum step.
    final budget = delay + perFlip * (sequence.length * 2 + 4);
    _watchdog?.cancel();
    _watchdog = Timer(budget, () {
      if (mounted && run == _run && _playing) _land(run);
    });
    await Future<void>.delayed(delay);
    for (final c in sequence) {
      if (!mounted || run != _run) return;
      _from = _to;
      _to = c;
      _flip.duration = perFlip;
      try {
        await _flip.forward(from: 0).orCancel;
      } on TickerCanceled {
        break;
      }
    }
    if (mounted && run == _run) _land(run);
  }

  /// Settle on the real character; the hinge eases away so it reads cleanly.
  void _land(int run) {
    if (!mounted || run != _run) return;
    _watchdog?.cancel();
    setState(() {
      _playing = false;
      _from = _to = widget.char;
      _flip.value = 1;
    });
    _hinge.animateTo(0, curve: Curves.easeOutCubic);
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _flip.dispose();
    _hinge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final style = TextStyle(
      fontFamily: 'BarlowCondensed',
      fontWeight: FontWeight.w700,
      fontSize: size,
      height: 1,
      // Explicit: outside a Material, Flutter's fallback style would
      // underline the flap characters.
      decoration: TextDecoration.none,
      color: widget.ink ?? VortexColors.flapInk,
    );
    // One layout for the whole character and for every clipped half of it,
    // so the halves line up to the pixel.
    Widget face(String char) => Padding(
          padding: const EdgeInsets.all(1),
          child: Center(child: Text(char, style: style)),
        );
    return SizedBox(
      width: size * 0.86,
      height: size * 1.36,
      child: CustomPaint(
        painter: _CellPainter(size),
        foregroundPainter: _HingePainter(size),
        child: AnimatedBuilder(
          animation: Listenable.merge([_flip, _hinge]),
          builder: (context, _) {
            final v = _flip.value;
            final moving = _playing && v > 0 && v < 1;
            final still =
                !_playing ? widget.char : (v <= 0 ? _from : _to);
            if (!moving && _hinge.value == 0) return face(still);
            return Stack(
              fit: StackFit.expand,
              children: [
                if (moving)
                  ..._falling(face, Curves.easeIn.transform(v) * math.pi)
                else
                  face(still),
                if (_hinge.value > 0)
                  Align(
                    child: Opacity(
                      opacity: _hinge.value,
                      child: const SizedBox(
                        width: double.infinity,
                        height: 1,
                        child: ColoredBox(color: VortexColors.flapSplit),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// The cell mid-flip, the leaf [angle] radians (0..pi) into its fall:
  /// behind it the new top half is already showing and the old bottom half
  /// waits to be covered.
  List<Widget> _falling(Widget Function(String) face, double angle) {
    final size = widget.size;
    final front = angle < math.pi / 2;
    // The leaf's turn away from flat against the half it is over.
    final tilt = front ? angle : math.pi - angle;
    Widget half(bool upper, Widget child) =>
        ClipRect(clipper: _HalfClipper(upper), child: child);
    return [
      half(true, face(_to)),
      half(false, face(_from)),
      CustomPaint(painter: _CastShadowPainter(size, angle)),
      Transform(
        alignment: Alignment.center,
        // Perspective is relative to the cell's height, so every size opens
        // toward the viewer by the same proportion.
        transform: Matrix4.identity()
          ..setEntry(3, 2, 0.2 / (size * 1.36))
          ..rotateX(front ? tilt : -tilt),
        child: half(
          front,
          CustomPaint(
            painter: _LeafPainter(size, upper: front),
            foregroundPainter: _LeafLightPainter(size, upper: front, tilt: tilt),
            child: face(front ? _from : _to),
          ),
        ),
      ),
    ];
  }
}

/// Where the parts of a cell sit. [font] is the FlapText size.
class _Leaves {
  final Size box;
  final double font;

  const _Leaves(this.box, this.font);

  double get mid => box.height / 2;

  /// Half the hairline gap the two leaves leave at the hinge.
  double get halfGap => font < 18 ? 0.4 : 0.5;

  /// Room under the lower leaf for the edge of the next one in the stack.
  double get lip => font < 12 ? 1.5 : 2;

  Radius get corner => Radius.circular(font < 14 ? 2 : 3);

  Rect get upper => Rect.fromLTRB(0, 0, box.width, mid - halfGap);
  Rect get lower =>
      Rect.fromLTRB(0, mid + halfGap, box.width, box.height - lip);

  RRect leaf(bool top) => top
      ? RRect.fromRectAndCorners(upper, topLeft: corner, topRight: corner)
      : RRect.fromRectAndCorners(lower,
          bottomLeft: corner, bottomRight: corner);

  /// One leaf at rest: a near-black face and a one-pixel rim that carries
  /// the light. The face only drifts a few percent, so ink stays crisp.
  void paintLeaf(Canvas canvas, bool top) {
    final shape = leaf(top);
    final r = shape.outerRect;
    const flap = VortexColors.flap;
    const rim = VortexColors.hairlineDark;
    canvas.drawRRect(
      shape,
      Paint()
        ..shader = ui.Gradient.linear(r.topCenter, r.bottomCenter, [
          BoardLight.lift(flap, top ? 0.06 : 0.075),
          flap,
          BoardLight.fall(flap, top ? 0.4 : 0.3),
        ], [
          0,
          top ? 0.45 : 0.55,
          1,
        ]),
    );
    // Light lives on the top and bottom edges, a pixel or two deep whatever
    // the leaf's size. The sides stay dim: a rim lit all round reads as a
    // button, not as a card.
    final band = (1.5 / r.height).clamp(0.0, 0.25);
    final side = BoardLight.fall(rim, 0.55);
    canvas.drawRRect(
      shape.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = ui.Gradient.linear(
          r.topCenter,
          r.bottomCenter,
          top
              // Lit along the top, lost in the hinge's shadow at the foot.
              ? [BoardLight.lift(rim, 0.07), side, BoardLight.fall(rim, 0.75)]
              // A little light under the hinge, more on the free bottom edge.
              : [BoardLight.fall(rim, 0.3), side, rim],
          top ? [band, band * 2.5, 1] : [0, 1 - band * 2.5, 1 - band],
        ),
    );
  }
}

/// The cell at rest: the next flap's edge, then the two leaves over it.
class _CellPainter extends CustomPainter {
  final double font;

  const _CellPainter(this.font);

  @override
  void paint(Canvas canvas, Size size) {
    final g = _Leaves(size, font);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTRB(0.75, g.mid, size.width - 0.75, size.height), g.corner),
      Paint()..color = BoardLight.lift(VortexColors.hairlineDark, 0.06),
    );
    // The shadow between that edge and the leaf above, and the hinge gap.
    canvas
      ..drawRect(
        Rect.fromLTRB(0.75, g.mid, size.width - 0.75, size.height - 1),
        Paint()..color = VortexColors.black,
      )
      ..drawRect(
        Rect.fromLTRB(0, g.upper.bottom, size.width, g.lower.top),
        Paint()..color = VortexColors.black,
      );
    g
      ..paintLeaf(canvas, true)
      ..paintLeaf(canvas, false);
  }

  @override
  bool shouldRepaint(_CellPainter old) => old.font != font;
}

/// Over the character: the faint split between the leaves, and on larger
/// cells the two pins the leaves hang on.
class _HingePainter extends CustomPainter {
  final double font;

  const _HingePainter(this.font);

  @override
  void paint(Canvas canvas, Size size) {
    final g = _Leaves(size, font);
    canvas.drawRect(
      Rect.fromLTRB(0, g.upper.bottom, size.width, g.lower.top),
      // Much stronger than this and a small glyph reads as broken.
      Paint()..color = VortexColors.black.withValues(alpha: 0.35),
    );
    if (font < 14) return;
    final w = font * 0.06;
    final h = font * 0.15;
    for (final x in [0.0, size.width - w]) {
      final pin = Rect.fromLTWH(x, g.mid - h / 2, w, h);
      canvas
        ..drawRect(pin.inflate(0.5), Paint()..color = VortexColors.black)
        ..drawRect(
          pin,
          Paint()
            ..shader = ui.Gradient.linear(pin.topCenter, pin.bottomCenter, [
              BoardLight.lift(VortexColors.hairlineDark, 0.1),
              BoardLight.fall(VortexColors.hairlineDark, 0.5),
            ]),
        );
    }
  }

  @override
  bool shouldRepaint(_HingePainter old) => old.font != font;
}

class _HalfClipper extends CustomClipper<Rect> {
  final bool upper;

  const _HalfClipper(this.upper);

  @override
  Rect getClip(Size size) => upper
      ? Rect.fromLTWH(0, 0, size.width, size.height / 2)
      : Rect.fromLTRB(0, size.height / 2, size.width, size.height);

  @override
  bool shouldReclip(_HalfClipper old) => old.upper != upper;
}

/// The body of the leaf in flight, the same one that lies there at rest.
class _LeafPainter extends CustomPainter {
  final double font;
  final bool upper;

  const _LeafPainter(this.font, {required this.upper});

  @override
  void paint(Canvas canvas, Size size) =>
      _Leaves(size, font).paintLeaf(canvas, upper);

  @override
  bool shouldRepaint(_LeafPainter old) =>
      old.font != font || old.upper != upper;
}

/// Light on the moving leaf, over its ink too. Falling from the top it tips
/// up into the light, then goes dark as it turns edge-on; underneath, it
/// comes out of shadow as it lands.
class _LeafLightPainter extends CustomPainter {
  final double font;
  final bool upper;

  /// Radians away from flat, 0..pi/2.
  final double tilt;

  const _LeafLightPainter(this.font,
      {required this.upper, required this.tilt});

  @override
  void paint(Canvas canvas, Size size) {
    final g = _Leaves(size, font);
    final shape = g.leaf(upper);
    final turn = math.sin(tilt);
    final dark = upper ? 0.7 * turn * turn * turn : 0.65 * turn;
    canvas.drawRRect(
        shape, Paint()..color = VortexColors.black.withValues(alpha: dark));
    if (upper) {
      canvas.drawRRect(
        shape,
        Paint()
          ..color = VortexColors.white
              .withValues(alpha: 0.09 * math.sin(tilt * 2).clamp(0, 1)),
      );
    }
    // The leaf's free edge, which is what the eye follows on black.
    final y = upper ? shape.top + 0.5 : shape.bottom - 0.5;
    canvas.drawLine(
      Offset(1, y),
      Offset(size.width - 1, y),
      Paint()
        ..strokeWidth = 1
        ..color = VortexColors.white.withValues(alpha: 0.3 * turn),
    );
  }

  @override
  bool shouldRepaint(_LeafLightPainter old) =>
      old.font != font || old.upper != upper || old.tilt != tilt;
}

/// The falling leaf's soft shadow on the lower leaf. It reaches further down
/// as the leaf swings out, and thins away as the leaf lands on it.
class _CastShadowPainter extends CustomPainter {
  final double font;

  /// How far the leaf has fallen, 0..pi.
  final double angle;

  const _CastShadowPainter(this.font, this.angle);

  @override
  void paint(Canvas canvas, Size size) {
    final g = _Leaves(size, font);
    final r = g.lower;
    // Out: grows from the hinge. Down: runs just ahead of the leaf's edge.
    final reach = angle < math.pi / 2
        ? math.sin(angle)
        : (-math.cos(angle) + 0.5 * math.sin(angle)).clamp(0.0, 1.0);
    if (reach <= 0) return;
    final strength = BoardLight.contact.a * math.sin(angle);
    final dark = BoardLight.contact.withValues(alpha: strength);
    canvas.drawRRect(
      g.leaf(false),
      Paint()
        ..shader = ui.Gradient.linear(
          r.topCenter,
          Offset(r.center.dx, r.top + r.height * (reach + 0.2)),
          [dark, dark, dark.withValues(alpha: 0)],
          const [0, 0.55, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_CastShadowPainter old) =>
      old.font != font || old.angle != angle;
}

/// The green lamp: a small glass LED in a dark bezel that marks "on field /
/// live" on a row. Takes [size] square; its halo spills a little outside.
class Lamp extends StatelessWidget {
  final double size;
  final Color color;

  const Lamp({super.key, this.size = 8, this.color = VortexColors.live});

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: CustomPaint(painter: _LampPainter(color)),
      );
}

class _LampPainter extends CustomPainter {
  final Color color;

  const _LampPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final d = size.shortestSide;
    final r = d / 2;
    final c = size.center(Offset.zero);

    // Halo, from the bezel outward.
    final halo = d * 0.9;
    canvas.drawCircle(
      c,
      halo,
      Paint()
        ..shader = ui.Gradient.radial(c, halo, [
          color.withValues(alpha: 0.22),
          color.withValues(alpha: 0),
        ], [
          r / halo,
          1,
        ]),
    );

    // Bezel: half a pixel outside the box so the glass keeps its size at
    // 8px. Its lower lip catches the light, like any cut into the board.
    final bezel = Rect.fromCircle(center: c, radius: r + 0.5);
    canvas
      ..drawCircle(c, r + 0.5, Paint()..color = VortexColors.flap)
      ..drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = ui.Gradient.linear(bezel.topCenter, bezel.bottomCenter, [
            BoardLight.shade,
            const Color(0x00000000),
            BoardLight.highlight,
          ], const [
            0,
            0.45,
            1,
          ]),
      );

    // Glass, lit from above and slightly left. The true colour holds most of
    // the dome so it reads as the same green at a glance.
    final glass = r - 0.5;
    canvas.drawCircle(
      c,
      glass,
      Paint()
        ..shader = ui.Gradient.radial(
          c.translate(-glass * 0.35, -glass * 0.4),
          glass * 1.7,
          [BoardLight.lift(color, 0.4), color, BoardLight.fall(color, 0.4)],
          const [0, 0.45, 1],
        ),
    );
    canvas.drawCircle(
      c.translate(-glass * 0.34, -glass * 0.4),
      math.max(0.7, d * 0.1),
      Paint()..color = VortexColors.white.withValues(alpha: 0.75),
    );
  }

  @override
  bool shouldRepaint(_LampPainter old) => old.color != color;
}
