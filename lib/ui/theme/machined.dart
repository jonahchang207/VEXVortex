import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

/// How the board is made.
///
/// The departure board is a physical thing: bead-blasted graphite panels with
/// a chamfered edge, keys with a side wall you can press down, slots milled
/// into the metal, flaps hung on pins. Everything here is lit by ONE light,
/// above and slightly left ([BoardLight]), so every edge agrees: top edges
/// catch it, bottom edges fall away, recesses do the opposite.
///
/// The rule that keeps it clean: depth lives in the edges. A face stays within
/// a couple of percent of its flat fill, so text contrast is what
/// `test/contrast_test.dart` says it is and nothing looks glossy.
abstract final class BoardLight {
  /// The lit chamfer along a raised top edge (or a recess's bottom lip).
  static const highlight = Color(0x24FFFFFF);

  /// The same chamfer where it turns away from the light.
  static const highlightFaint = Color(0x0AFFFFFF);

  /// The edge that falls into shadow.
  static const shade = Color(0x73000000);

  /// Contact shadow: tight, directly under the part.
  static const contact = Color(0x80000000);

  /// Ambient shadow: wide and soft, how far the part stands off the board.
  static const ambient = Color(0x4D000000);

  /// How far a face's fill drifts from flat, top (toward white) and bottom
  /// (toward black). Small on purpose; see the class comment.
  static const double faceLift = 0.022;
  static const double faceFall = 0.10;

  static Color lift(Color c, [double t = faceLift]) =>
      Color.lerp(c, const Color(0xFFFFFFFF), t)!;
  static Color fall(Color c, [double t = faceFall]) =>
      Color.lerp(c, const Color(0xFF000000), t)!;

  /// Top-to-bottom shading of a raised face.
  static ui.Shader face(Rect r, Color fill) => ui.Gradient.linear(
        r.topCenter,
        r.bottomCenter,
        [lift(fill), fill, fall(fill)],
        const [0, 0.45, 1],
      );

  /// Top-to-bottom shading of a milled slot: darkest under its top lip.
  static ui.Shader slot(Rect r, Color fill) => ui.Gradient.linear(
        r.topCenter,
        r.bottomCenter,
        [fall(fill, 0.38), fall(fill, 0.16)],
      );
}

/// Bead-blasted grain: a tiling 128 px speckle, a few percent strong, drawn
/// over panel faces so graphite reads as metal rather than as a flat colour.
/// Loaded once in `main`; until then (and in tests) faces are simply plain.
abstract final class BoardGrain {
  static ui.Image? _image;
  static const _asset = 'assets/solids/grain.png';

  /// Logical size of one tile; the bitmap is 2x.
  static const double _tile = 128;

  static Future<void> load() async {
    try {
      final data = await rootBundle.load(_asset);
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
      _image = (await codec.getNextFrame()).image;
    } catch (_) {
      // Texture is a nicety: never let it hold up the app.
    }
  }

  static void paint(Canvas canvas, RRect face, {double opacity = 1}) {
    final image = _image;
    if (image == null || opacity <= 0) return;
    final s = _tile / image.width;
    canvas.drawRRect(
      face,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, opacity)
        ..shader = ImageShader(
          image,
          TileMode.repeated,
          TileMode.repeated,
          Matrix4.diagonal3Values(s, s, 1).storage,
          filterQuality: FilterQuality.low,
        ),
    );
  }
}

/// Raised: stands off the board (panels, plates, keys). Recessed: milled into
/// it (input fields, gauge slots, switch tracks).
enum Machining { raised, recessed }

/// The one surface every plate, panel, key and slot is cut from. Lerps, so it
/// works in an [AnimatedContainer] (hover warms [edge]; a press raises [sink]).
class MachinedDecoration extends Decoration {
  final Color fill;

  /// The frame line. Its top is lit and its bottom shaded on top of this.
  final Color edge;
  final double edgeWidth;
  final BorderRadius radius;
  final Machining machining;

  /// Height of the visible side wall under a raised face, in px: the part's
  /// thickness. The face is drawn [wall] px short of the box's bottom.
  final double wall;

  /// How far the face has been pushed down, 0..[wall] px. The face (and, via
  /// [padding], whatever sits on it) travels; the box never changes size.
  final double sink;

  /// 0..1: strength of the cast shadow (0 for parts seated in a panel).
  final double shadow;

  /// 0..1: strength of the bead-blasted grain on the face.
  final double grain;

  const MachinedDecoration({
    required this.fill,
    required this.edge,
    this.edgeWidth = 1,
    this.radius = const BorderRadius.all(Radius.circular(6)),
    this.machining = Machining.raised,
    this.wall = 0,
    this.sink = 0,
    this.shadow = 0,
    this.grain = 0,
  });

  @override
  EdgeInsetsGeometry get padding => EdgeInsets.fromLTRB(
      edgeWidth, edgeWidth + sink, edgeWidth, edgeWidth + wall - sink);

  @override
  bool get isComplex => true;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect(radius.toRRect(rect));

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) =>
      radius.toRRect(Offset.zero & size).contains(position);

  static MachinedDecoration _lerp(
          MachinedDecoration a, MachinedDecoration b, double t) =>
      MachinedDecoration(
        fill: Color.lerp(a.fill, b.fill, t)!,
        edge: Color.lerp(a.edge, b.edge, t)!,
        edgeWidth: ui.lerpDouble(a.edgeWidth, b.edgeWidth, t)!,
        radius: BorderRadius.lerp(a.radius, b.radius, t)!,
        machining: t < 0.5 ? a.machining : b.machining,
        wall: ui.lerpDouble(a.wall, b.wall, t)!,
        sink: ui.lerpDouble(a.sink, b.sink, t)!,
        shadow: ui.lerpDouble(a.shadow, b.shadow, t)!,
        grain: ui.lerpDouble(a.grain, b.grain, t)!,
      );

  @override
  Decoration? lerpFrom(Decoration? a, double t) =>
      a is MachinedDecoration ? _lerp(a, this, t) : super.lerpFrom(a, t);

  @override
  Decoration? lerpTo(Decoration? b, double t) =>
      b is MachinedDecoration ? _lerp(this, b, t) : super.lerpTo(b, t);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _MachinedPainter(this);

  @override
  bool operator ==(Object other) =>
      other is MachinedDecoration &&
      other.fill == fill &&
      other.edge == edge &&
      other.edgeWidth == edgeWidth &&
      other.radius == radius &&
      other.machining == machining &&
      other.wall == wall &&
      other.sink == sink &&
      other.shadow == shadow &&
      other.grain == grain;

  @override
  int get hashCode => Object.hash(
      fill, edge, edgeWidth, radius, machining, wall, sink, shadow, grain);
}

class _MachinedPainter extends BoxPainter {
  final MachinedDecoration d;

  _MachinedPainter(this.d);

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    paintMachined(canvas, offset & size, d);
  }
}

/// Paints [d] into [box]. For painters that aren't a [Decoration].
void paintMachined(Canvas canvas, Rect box, MachinedDecoration d) {
  if (d.machining == Machining.recessed) {
    _paintRecess(canvas, box, d);
    return;
  }
  final top = box.top + d.sink;
  final whole =
      d.radius.toRRect(Rect.fromLTRB(box.left, top, box.right, box.bottom));
  final faceRect = Rect.fromLTRB(
      box.left, top, box.right, box.bottom - d.wall + d.sink);
  final face = d.radius.toRRect(faceRect);

  if (d.shadow > 0) {
    // Ambient first (wide, soft, further down), then the tight contact line.
    canvas
      ..drawRRect(
        whole.shift(const Offset(0, 8)),
        Paint()
          ..color = BoardLight.ambient
              .withValues(alpha: BoardLight.ambient.a * d.shadow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      )
      ..drawRRect(
        whole.shift(const Offset(0, 1.5)),
        Paint()
          ..color = BoardLight.contact
              .withValues(alpha: BoardLight.contact.a * d.shadow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
      );
  }

  if (d.wall > 0) {
    // The side wall: the same metal, turned away from the light.
    canvas.drawRRect(whole, Paint()..color = BoardLight.fall(d.fill, 0.55));
  }

  canvas.drawRRect(face, Paint()..shader = BoardLight.face(faceRect, d.fill));
  BoardGrain.paint(canvas, face, opacity: d.grain);
  _paintRaisedEdge(canvas, face, d.edge, d.edgeWidth);
}

void _paintRaisedEdge(Canvas canvas, RRect face, Color edge, double width) {
  if (width <= 0) return;
  final r = face.outerRect;
  // The frame line itself.
  canvas.drawRRect(
    face.deflate(width / 2),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = edge,
  );
  // The chamfer just inside it: lit along the top, fading down the sides.
  if (r.height < 6) return;
  canvas.drawRRect(
    face.deflate(width + 0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = ui.Gradient.linear(
        r.topCenter,
        r.bottomCenter,
        const [
          BoardLight.highlight,
          BoardLight.highlightFaint,
          Color(0x00FFFFFF),
          Color(0x33000000),
        ],
        [0, (10 / r.height).clamp(0.05, 0.5), 0.75, 1],
      ),
  );
}

void _paintRecess(Canvas canvas, Rect box, MachinedDecoration d) {
  final slot = d.radius.toRRect(box);
  // The lit lip: light catches the far (bottom) edge of the cut.
  canvas.drawRRect(
    slot.shift(const Offset(0, 1)),
    Paint()..color = BoardLight.highlight.withValues(alpha: 0.07),
  );
  canvas.drawRRect(slot, Paint()..shader = BoardLight.slot(box, d.fill));
  // The top lip's shadow falling into the cut.
  canvas
    ..save()
    ..clipRRect(slot)
    ..drawRRect(
      slot.inflate(1.5).shift(const Offset(0, 0.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = BoardLight.shade
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    )
    ..restore();
  if (d.edgeWidth > 0) {
    canvas.drawRRect(
      slot.deflate(d.edgeWidth / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = d.edgeWidth
        ..color = d.edge,
    );
  }
}

/// An engraved line across a panel: a dark cut with a lit lower lip. The
/// divider between two rows of a board.
void paintEngraved(Canvas canvas, Offset from, Offset to, Color cut) {
  canvas
    ..drawLine(
      from,
      to,
      Paint()
        ..strokeWidth = 1
        ..color = Color.lerp(cut, const Color(0xFF000000), 0.55)!,
    )
    ..drawLine(
      from.translate(0, 1),
      to.translate(0, 1),
      Paint()
        ..strokeWidth = 1
        ..color = const Color(0x0DFFFFFF),
    );
}
