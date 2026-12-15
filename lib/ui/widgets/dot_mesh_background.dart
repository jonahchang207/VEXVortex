import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;

import '../theme/colors.dart';

/// Full-screen backdrop: running water. A depth wash (shallow at the top,
/// deep at the bottom) under four translucent current ribbons that drift
/// continuously and slide at different rates as the content scrolls — the
/// scroll-parallax is what makes the page feel like it floats on the stream
/// rather than being printed on it.
///
/// Every screen wraps itself in this widget, so the scroll listener lives
/// here: any descendant scrollable feeds the parallax with no per-screen
/// wiring. Honors Reduce Motion (currents freeze; parallax, being
/// scroll-driven, stays). Class name and `child` API kept so no call site
/// changes shape.
class DotMeshBackground extends StatefulWidget {
  final Widget child;

  const DotMeshBackground({super.key, required this.child});

  @override
  State<DotMeshBackground> createState() => _DotMeshBackgroundState();
}

class _DotMeshBackgroundState extends State<DotMeshBackground>
    with SingleTickerProviderStateMixin {
  // One full seamless loop of the slowest current. Long on purpose: water
  // should read as ambient drift, not as an animation asking for attention.
  static const _loop = Duration(seconds: 36);

  // Every backdrop reads the SAME clock, so the river behind a page that is
  // flowing in is in phase with the river behind the page it covers — no
  // jump in the currents mid-transition (each backdrop used to start its own
  // loop at zero).
  static final Stopwatch _clock = Stopwatch()..start();

  late final Ticker _ticker = createTicker((_) => _tick());
  final ValueNotifier<double> _flow = ValueNotifier(0);
  final ValueNotifier<double> _scroll = ValueNotifier(0);

  void _tick() {
    _flow.value =
        (_clock.elapsedMicroseconds % _loop.inMicroseconds) /
        _loop.inMicroseconds;
  }

  /// Inside another backdrop — see [build].
  bool _nested = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _nested = context.getInheritedWidgetOfExactType<_RiverScope>() != null;
    // The ticker comes from SingleTickerProviderStateMixin, which mutes it
    // while an ancestor TickerMode is disabled (an offstage tab, a covered
    // route), so a hidden backdrop doesn't tick; only Reduce Motion and
    // nesting are handled here.
    final still = MediaQuery.of(context).disableAnimations;
    if (still || _nested) {
      if (_ticker.isActive) _ticker.stop();
    } else if (!_ticker.isActive) {
      _tick();
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _flow.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    // Only vertical, outermost scrollables steer the parallax — a nested
    // horizontal rail (season chips, signature events) shouldn't yank the
    // river sideways-scroll values.
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      _scroll.value = n.metrics.pixels;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Nested inside another backdrop (a detail screen shown in a desktop
    // master–detail pane, or framed beside the rail): the outer river is
    // already running behind it — and already listening for its scrolls —
    // so this one just gets out of the way.
    if (_nested) return widget.child;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final glass = GlassPalette.of(context);
    final base = isDark
        ? VortexColors.backgroundDark
        : VortexColors.backgroundLight;

    return _RiverScope(
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  // Shallows: a lift toward light at the top of the page…
                  Color.alphaBlend(
                    (isDark ? glass.dotMesh : VortexColors.white).withValues(
                      alpha: isDark ? 0.04 : 0.5,
                    ),
                    base,
                  ),
                  base,
                  // …settling into deeper water at the bottom.
                  Color.alphaBlend(
                    glass.dotMesh.withValues(alpha: isDark ? 0.03 : 0.07),
                    base,
                  ),
                ],
                stops: const [0.0, 0.4, 1.0],
              ),
            ),
          ),
          // The currents tick on their own layer, apart from the (static)
          // gradient beneath and the app above, so a frame of water repaints
          // only the water.
          RepaintBoundary(
            child: CustomPaint(
              painter: _CurrentsPainter(
                color: glass.dotMesh,
                isDark: isDark,
                flow: _flow,
                scroll: _scroll,
              ),
            ),
          ),
          // The app above must not be invalidated by the currents either.
          RepaintBoundary(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: widget.child,
            ),
          ),
        ],
      ),
    );
  }
}

/// Marks a subtree that already has the river painted behind it.
class _RiverScope extends InheritedWidget {
  const _RiverScope({required super.child});

  @override
  bool updateShouldNotify(_RiverScope oldWidget) => false;
}

/// One current ribbon: a translucent band whose edges are two out-of-phase
/// sine curves, so it swells and narrows as it flows.
class _Ribbon {
  final double baseY; // resting position, fraction of height
  final double amp; // wave amplitude, px
  final double thickness; // band height, px
  final double wavelength; // fraction of width per cycle
  final int cycles; // phase cycles per 36s loop — integer, so the loop wraps
  final double depth; // parallax factor: px of drift per px of scroll
  final double alpha;

  const _Ribbon(
    this.baseY,
    this.amp,
    this.thickness,
    this.wavelength,
    this.cycles,
    this.depth,
    this.alpha,
  );
}

class _CurrentsPainter extends CustomPainter {
  final Color color;
  final bool isDark;
  final ValueListenable<double> flow;
  final ValueNotifier<double> scroll;

  _CurrentsPainter({
    required this.color,
    required this.isDark,
    required this.flow,
    required this.scroll,
  }) : _fills = [
         for (final r in _ribbons)
           Paint()..color = color.withValues(alpha: r.alpha),
       ],
       _crestPaint = Paint()
         ..style = PaintingStyle.stroke
         ..strokeWidth = 1
         ..color = color.withValues(alpha: isDark ? 0.10 : 0.07),
       super(repaint: Listenable.merge([flow, scroll]));

  // Built once per painter, not once per frame; the paths are reset and
  // refilled by each ribbon (paint() is never re-entered).
  final List<Paint> _fills;
  final Paint _crestPaint;
  final Path _band = Path();
  final Path _crest = Path();

  // Nearer currents (higher depth) drift faster with scroll and sit lower —
  // the classic parallax depth cue.
  static const _ribbons = [
    _Ribbon(0.16, 10, 90, 1.5, 1, 0.05, 0.045),
    _Ribbon(0.40, 14, 120, 1.15, 2, 0.10, 0.055),
    _Ribbon(0.66, 18, 150, 0.9, 3, 0.17, 0.065),
    _Ribbon(0.92, 22, 170, 0.75, 4, 0.26, 0.08),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = flow.value;
    final s = scroll.value;

    for (final (index, r) in _ribbons.indexed) {
      // Wrap through a band taller than the screen so a ribbon parallaxed
      // off the top re-enters from the bottom without popping mid-screen.
      // Dart's % is euclidean (never negative for a positive divisor), so
      // this wraps cleanly however far the parallax has run.
      final span = size.height + 2 * r.thickness;
      final y =
          (r.baseY * size.height + r.thickness - s * r.depth) % span -
          r.thickness;

      final phase = 2 * pi * ((t * r.cycles) % 1);
      final k = 2 * pi / (r.wavelength * size.width);

      double top(double x) =>
          y +
          r.amp * sin(k * x + phase) +
          0.4 * r.amp * sin(2.6 * k * x - 1.7 * phase);
      double bottom(double x) =>
          y +
          r.thickness +
          r.amp * sin(k * x + phase + 1.9) +
          0.4 * r.amp * sin(2.2 * k * x + 1.1 * phase);

      const steps = 28;
      final dx = size.width / steps;
      final band = _band
        ..reset()
        ..moveTo(0, top(0));
      for (var i = 1; i <= steps; i++) {
        band.lineTo(i * dx, top(i * dx));
      }
      for (var i = steps; i >= 0; i--) {
        band.lineTo(i * dx, bottom(i * dx));
      }
      band.close();
      canvas.drawPath(band, _fills[index]);

      // Crest glint along the leading edge — moonlight on the night river,
      // a shade line in daylight.
      final crest = _crest
        ..reset()
        ..moveTo(0, top(0));
      for (var i = 1; i <= steps; i++) {
        crest.lineTo(i * dx, top(i * dx));
      }
      canvas.drawPath(crest, _crestPaint);
    }
  }

  @override
  bool shouldRepaint(_CurrentsPainter old) =>
      old.color != color || old.isDark != isDark;
}
