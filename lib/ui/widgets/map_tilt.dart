import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The map's camera pitch: a flat plane laid back about a horizontal axis
/// through [pivot] and seen in perspective, so what is further north is
/// further away.
///
/// "Flat" is the plane before tilting, where the pan/zoom camera lives;
/// "screen" is where a point of it ends up. Anything standing on the plane is
/// drawn upright at [toScreen] of its foot, scaled by [scaleAt].
class MapTilt extends ChangeNotifier {
  /// Fully laid back.
  static const pitch = 44 * math.pi / 180;

  Offset _pivot = Offset.zero;
  double _distance = 1200;
  double _amount = 1;

  /// 0 is flat (seen from straight above), 1 is fully laid back.
  double get amount => _amount;
  set amount(double v) {
    if (v == _amount) return;
    _amount = v;
    notifyListeners();
  }

  /// Fixes the axis and how far off the eye is. Called from layout, before
  /// anything paints, so it doesn't notify.
  void place({required Offset pivot, required double distance}) {
    _pivot = pivot;
    _distance = distance;
  }

  double get _angle => pitch * _amount;

  double _depth(double dy, double sin) =>
      math.max(0.05, 1 - dy * sin / _distance);

  Matrix4 get matrix {
    // Written out rather than built from rotateX: the plane has no depth of
    // its own, so z passes through untouched and only x, y and w matter.
    final m = Matrix4.identity()
      ..setEntry(1, 1, math.cos(_angle))
      ..setEntry(3, 1, -math.sin(_angle) / _distance);
    return Matrix4.translationValues(_pivot.dx, _pivot.dy, 0)
      ..multiply(m)
      ..multiply(Matrix4.translationValues(-_pivot.dx, -_pivot.dy, 0));
  }

  /// How large something standing at [flat] looks: 1 on the axis, less
  /// further away.
  double scaleAt(Offset flat) =>
      1 / _depth(flat.dy - _pivot.dy, math.sin(_angle));

  Offset toScreen(Offset flat) {
    final d = flat - _pivot;
    final k = scaleAt(flat);
    return _pivot + Offset(d.dx * k, d.dy * math.cos(_angle) * k);
  }

  Offset toFlat(Offset screen) => _toFlat(screen, _angle);

  Offset _toFlat(Offset screen, double angle) {
    final d = screen - _pivot;
    final sin = math.sin(angle);
    // Never past the horizon, wherever the pointer goes.
    final y = d.dy / math.max(0.05, math.cos(angle) + d.dy * sin / _distance);
    return _pivot + Offset(d.dx * _depth(y, sin), y);
  }

  /// The flat area that shows through [screen]: wider at the far edge than
  /// the near one, so this is its bounding box.
  Rect flatBounds(Rect screen) {
    final tl = toFlat(screen.topLeft), br = toFlat(screen.bottomRight);
    final tr = toFlat(screen.topRight), bl = toFlat(screen.bottomLeft);
    return Rect.fromLTRB(
      math.min(tl.dx, bl.dx),
      tl.dy,
      math.max(tr.dx, br.dx),
      br.dy,
    );
  }

  /// The largest flat rectangle of [content]'s shape that stays inside
  /// [screen], centred there, once the map is fully laid back. Framing uses
  /// this even while the map is still laying back, so a flight ends where it
  /// should.
  Rect fit(Size content, Rect screen) {
    final far = _toFlat(screen.topCenter, pitch).dy;
    final near = _toFlat(screen.bottomCenter, pitch).dy;
    final mid = screen.center;
    final x = mid.dx;
    double project(double y) {
      final dy = y - _pivot.dy;
      return _pivot.dy + dy * math.cos(pitch) / _depth(dy, math.sin(pitch));
    }

    // Top edge that centres a height of [h] on screen.
    double topFor(double h) {
      var lo = far - h, hi = near;
      for (var i = 0; i < 40; i++) {
        final top = (lo + hi) / 2;
        (project(top) + project(top + h)) / 2 < mid.dy ? lo = top : hi = top;
      }
      return (lo + hi) / 2;
    }

    // Grow it until an edge touches. Its near edge is its widest.
    var lo = 0.0, hi = (near - far) / content.height;
    for (var i = 0; i < 40; i++) {
      final k = (lo + hi) / 2;
      final h = content.height * k;
      final top = topFor(h);
      final widest =
          content.width * k / _depth(top + h - _pivot.dy, math.sin(pitch));
      final fits =
          project(top + h) - project(top) <= screen.height &&
          widest / 2 +
                  (x - _pivot.dx).abs() * (widest / (content.width * k) - 1) <=
              screen.width / 2;
      fits ? lo = k : hi = k;
    }
    final size = content * lo;
    return Rect.fromLTWH(
      x - size.width / 2,
      topFor(size.height),
      size.width,
      size.height,
    );
  }
}

/// Lays [child] back by [tilt]. Pointers are handed to the child in its own
/// flat coordinates, so a drag keeps the land under the finger; and the
/// child takes pointers everywhere the plane shows, not only inside its box.
class TiltedPlane extends SingleChildRenderObjectWidget {
  final MapTilt tilt;

  const TiltedPlane({super.key, required this.tilt, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTiltedPlane(tilt);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderTiltedPlane).tilt = tilt;
}

class _RenderTiltedPlane extends RenderProxyBox {
  _RenderTiltedPlane(this._tilt);

  MapTilt _tilt;
  set tilt(MapTilt v) {
    if (v == _tilt) return;
    if (attached) {
      _tilt.removeListener(_changed);
      v.addListener(_changed);
    }
    _tilt = v;
    _changed();
  }

  void _changed() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _tilt.addListener(_changed);
  }

  @override
  void detach() {
    _tilt.removeListener(_changed);
    super.detach();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    return result.addWithPaintTransform(
      transform: _tilt.matrix,
      position: position,
      hitTest: (result, flat) => child!.hitTest(
        result,
        position: Offset(
          ui.clampDouble(flat.dx, 0, size.width - 0.01),
          ui.clampDouble(flat.dy, 0, size.height - 0.01),
        ),
      ),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_tilt.matrix);

  @override
  void paint(PaintingContext context, Offset offset) {
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _tilt.matrix,
      super.paint,
      oldLayer: layer as TransformLayer?,
    );
  }
}
