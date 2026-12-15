import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/colors.dart';

/// The board's signature: text set in split-flap cells. Each character sits
/// on its own black flap. When a page opens, every cell spins its drum
/// (digits through digits, letters through letters) and lands on its
/// character in a left-to-right cascade, like a concourse board resetting;
/// when a value changes later, the changed cells flip once. While a flap
/// moves its hinge line shows across the middle; once it settles the hinge
/// eases away so the character reads cleanly. Reduce Motion skips all of
/// it. Flaps are black in both appearances — a board in daylight still has
/// black flaps.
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

  /// Ink for the characters (letter white by default; amber for a lamp).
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

  /// One flap falling: the old character folds to the hinge, the new one
  /// falls open from it.
  late final AnimationController _flip;

  /// The hinge line across the middle. Visible while the flap is moving,
  /// faded out once it settles so the character reads cleanly.
  late final AnimationController _hinge;

  @override
  void initState() {
    super.initState();
    // Eager, for the same reason as FlapDrop's controller.
    _flip = AnimationController(vsync: this, value: 1);
    _hinge = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
      value: 0,
    );
  }

  late String _from = widget.char;
  late String _to = widget.char;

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
    return Container(
      width: size * 0.86,
      height: size * 1.36,
      // A 1 px steel edge so every flap (blank ones too) reads as a flap on
      // the flap-black board, not as a void.
      decoration: BoxDecoration(
        color: VortexColors.flap,
        borderRadius: BorderRadius.circular(size < 14 ? 2 : 3),
        border: Border.all(color: VortexColors.hairlineDark),
      ),
      child: AnimatedBuilder(
        animation: Listenable.merge([_flip, _hinge]),
        builder: (context, _) {
          final t = Curves.easeIn.transform(_flip.value);
          // First half: the old flap folds to the hinge; second half: the
          // new one falls open from it.
          final showingNew = t >= 0.5;
          final scaleY = showingNew ? (t - 0.5) * 2 : 1 - t * 2;
          return Stack(
            alignment: Alignment.center,
            children: [
              Transform(
                alignment: Alignment.center,
                transform: Matrix4.diagonal3Values(1, scaleY.clamp(0, 1), 1),
                child: Text(
                  _playing ? (showingNew ? _to : _from) : widget.char,
                  style: style,
                ),
              ),
              if (_hinge.value > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  child: Opacity(
                    opacity: _hinge.value,
                    child: Container(height: 1, color: VortexColors.flapSplit),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// The amber lamp: a small lit dot that marks "on field / live" on a row.
class Lamp extends StatelessWidget {
  final double size;
  final Color color;

  const Lamp({super.key, this.size = 8, this.color = VortexColors.live});

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}
