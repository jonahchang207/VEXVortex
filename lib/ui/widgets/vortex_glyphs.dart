import 'dart:math' as math;

import 'package:flutter/material.dart';

/// VEX Vortex's own icon set: drawn, not borrowed from a font, so the
/// navigation reads as one family — a single 1.9-unit stroke on a 24-unit
/// grid, round caps and joins, every glyph optically centred.
enum VortexGlyphKind {
  home,
  search,
  ranks,
  settings,
  bolt,
  trophy,
  team,
}

class VortexGlyph extends StatelessWidget {
  final VortexGlyphKind kind;
  final double size;
  final Color color;

  /// Filled variant (the active navigation destination): the same outline
  /// with its body washed in [color] at low opacity, so state never depends
  /// on colour alone.
  final bool filled;

  const VortexGlyph(
    this.kind, {
    super.key,
    this.size = 24,
    required this.color,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _GlyphPainter(kind, color, filled),
        ),
      );
}

class _GlyphPainter extends CustomPainter {
  final VortexGlyphKind kind;
  final Color color;
  final bool filled;

  const _GlyphPainter(this.kind, this.color, this.filled);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.save();
    canvas.scale(s);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final wash = Paint()..color = color.withValues(alpha: filled ? 0.28 : 0);
    final solid = Paint()..color = color;

    switch (kind) {
      case VortexGlyphKind.home:
        // A gabled house whose doorway is a ripple.
        final body = Path()
          ..moveTo(4.2, 10.4)
          ..lineTo(12, 4)
          ..lineTo(19.8, 10.4)
          ..lineTo(19.8, 18.4)
          ..quadraticBezierTo(19.8, 20, 18.2, 20)
          ..lineTo(5.8, 20)
          ..quadraticBezierTo(4.2, 20, 4.2, 18.4)
          ..close();
        canvas.drawPath(body, wash);
        canvas.drawPath(body, stroke);
        final ripple = Path()..moveTo(8.6, 15.6);
        ripple.cubicTo(9.8, 14.2, 11, 14.2, 12, 15.6);
        ripple.cubicTo(13, 17, 14.2, 17, 15.4, 15.6);
        canvas.drawPath(ripple, stroke);

      case VortexGlyphKind.search:
        // A lens with a glint, and a short, weighted handle.
        canvas.drawCircle(const Offset(10.6, 10.6), 6.2, wash);
        canvas.drawCircle(const Offset(10.6, 10.6), 6.2, stroke);
        canvas.drawArc(Rect.fromCircle(center: const Offset(10.6, 10.6), radius: 3.6),
            math.pi * 1.05, math.pi * 0.45, false, stroke..strokeWidth = 1.5);
        stroke.strokeWidth = 2.4;
        canvas.drawLine(const Offset(15.3, 15.3), const Offset(19.6, 19.6), stroke);

      case VortexGlyphKind.ranks:
        // A podium: second, first, third.
        RRect bar(double x, double top) => RRect.fromRectAndCorners(
              Rect.fromLTRB(x, top, x + 5, 20),
              topLeft: const Radius.circular(1.6),
              topRight: const Radius.circular(1.6),
            );
        for (final b in [bar(3.6, 11.5), bar(9.5, 6.5), bar(15.4, 14)]) {
          canvas.drawRRect(b, wash);
          canvas.drawRRect(b, stroke);
        }
        // The winner's star.
        canvas.drawCircle(const Offset(12, 3.6), 1.15, solid);

      case VortexGlyphKind.settings:
        // Three sliders — tuning, not machinery.
        for (final (y, knob) in [(6.0, 15.5), (12.0, 8.0), (18.0, 13.5)]) {
          canvas.drawLine(Offset(4, y), Offset(knob - 2.6, y), stroke);
          canvas.drawLine(Offset(knob + 2.6, y), Offset(20, y), stroke);
          canvas.drawCircle(Offset(knob, y), 2.3, wash);
          canvas.drawCircle(Offset(knob, y), 2.3, stroke);
        }

      case VortexGlyphKind.bolt:
        final bolt = Path()
          ..moveTo(13.4, 3.2)
          ..lineTo(5.6, 13.4)
          ..lineTo(11.4, 13.4)
          ..lineTo(10.4, 20.8)
          ..lineTo(18.4, 10.4)
          ..lineTo(12.6, 10.4)
          ..close();
        canvas.drawPath(bolt, wash..color = color.withValues(alpha: 0.3));
        canvas.drawPath(bolt, stroke);

      case VortexGlyphKind.trophy:
        final cup = Path()
          ..moveTo(7, 4.5)
          ..lineTo(17, 4.5)
          ..lineTo(17, 9.5)
          ..cubicTo(17, 12.6, 14.8, 14.6, 12, 14.6)
          ..cubicTo(9.2, 14.6, 7, 12.6, 7, 9.5)
          ..close();
        canvas.drawPath(cup, wash);
        canvas.drawPath(cup, stroke);
        final handles = Path()
          ..moveTo(7, 6.4)
          ..cubicTo(3.6, 6.4, 3.6, 11, 7.4, 11)
          ..moveTo(17, 6.4)
          ..cubicTo(20.4, 6.4, 20.4, 11, 16.6, 11);
        canvas.drawPath(handles, stroke);
        canvas.drawLine(const Offset(12, 14.6), const Offset(12, 18), stroke);
        canvas.drawLine(const Offset(8.4, 19.6), const Offset(15.6, 19.6), stroke);

      case VortexGlyphKind.team:
        canvas.drawCircle(const Offset(12, 8.4), 3.6, wash);
        canvas.drawCircle(const Offset(12, 8.4), 3.6, stroke);
        final shoulders = Path()
          ..moveTo(5, 19.6)
          ..cubicTo(5.6, 15.6, 8.4, 13.8, 12, 13.8)
          ..cubicTo(15.6, 13.8, 18.4, 15.6, 19, 19.6);
        canvas.drawPath(shoulders, stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.kind != kind || old.color != color || old.filled != filled;
}
