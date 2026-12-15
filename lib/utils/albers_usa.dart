import 'dart:math' as math;

/// A point in map space: the 975×610 viewport the bundled US outline
/// (`assets/map/us_states.json`) is drawn in.
typedef MapPoint = ({double x, double y});

/// Albers USA — the composite conic equal-area projection everyone draws US
/// maps with: the lower 48, plus Alaska (shrunk to 35%) and Hawaii moved
/// into insets under the southwest, plus a Puerto Rico inset bottom-right
/// (VEX has a lot of PR teams; plain Albers USA drops the island).
///
/// A straight port of d3-geo's `geoAlbersUsa().scale(1300).translate([487.5,
/// 305])` and d3-composite-projections' PR inset, so `test/albers_usa_test`
/// can pin it to d3's own output. Pure Dart (no `dart:ui`) on purpose:
/// `tool/build_us_map.dart` projects the state outlines with this exact
/// function, so the land and the pins can never disagree about where a
/// city is.
abstract final class AlbersUsa {
  static const double width = 975;
  static const double height = 610;

  static const double _k = 1300;
  static const double _x = 487.5;
  static const double _y = 305;

  static final _lower48 = _ConicEqualArea(
    rotate: 96,
    center: (-0.6, 38.7),
    parallels: (29.5, 45.5),
    scale: _k,
    translate: (_x, _y),
  );
  static final _alaska = _ConicEqualArea(
    rotate: 154,
    center: (-2, 58.5),
    parallels: (55, 65),
    scale: _k * 0.35,
    translate: (_x - 0.307 * _k, _y + 0.201 * _k),
  );
  static final _hawaii = _ConicEqualArea(
    rotate: 157,
    center: (-3, 19.9),
    parallels: (8, 18),
    scale: _k,
    translate: (_x - 0.205 * _k, _y + 0.212 * _k),
  );
  static final _puertoRico = _ConicEqualArea(
    rotate: 66,
    center: (0, 18),
    parallels: (8, 18),
    scale: _k,
    translate: (_x + 0.350 * _k, _y + 0.224 * _k),
  );

  // Each projection only owns the slice of the viewport its inset occupies
  // (d3's clip extents). A point is tried against each in turn, and the
  // first whose extent contains it wins — so London projects to nothing
  // instead of to some confident spot in Kansas.
  static final _regions = <(_ConicEqualArea, _Extent)>[
    (
      _lower48,
      _Extent(
        _x - 0.455 * _k,
        _y - 0.238 * _k,
        _x + 0.455 * _k,
        _y + 0.238 * _k,
      ),
    ),
    (
      _alaska,
      _Extent(
        _x - 0.425 * _k,
        _y + 0.120 * _k,
        _x - 0.214 * _k,
        _y + 0.234 * _k,
      ),
    ),
    (
      _hawaii,
      _Extent(
        _x - 0.214 * _k,
        _y + 0.166 * _k,
        _x - 0.115 * _k,
        _y + 0.234 * _k,
      ),
    ),
    (_puertoRico, _Extent.around(_puertoRico, (-68.3, 19), (-63.9, 17))),
  ];

  /// Map-space position of [lat]/[lon], or null when the point falls
  /// outside every region (overseas events, bad coordinates).
  static MapPoint? project(double lat, double lon) {
    for (final (projection, extent) in _regions) {
      final p = projection.forward(lon, lat);
      if (extent.contains(p)) return p;
    }
    return null;
  }

  /// Projects with the projection that owns a given state, by FIPS code,
  /// without the extent check. Used by the map builder: a state's outline
  /// belongs to one inset in its entirety, even the Aleutian tail that
  /// strays past Alaska's clip box.
  static MapPoint projectForState(String fips, double lat, double lon) =>
      switch (fips) {
        '02' => _alaska,
        '15' => _hawaii,
        '72' || '78' => _puertoRico,
        _ => _lower48,
      }.forward(lon, lat);
}

class _Extent {
  final double x0, y0, x1, y1;

  const _Extent(this.x0, this.y0, this.x1, this.y1);

  factory _Extent.around(
    _ConicEqualArea p,
    (double, double) lonLatA,
    (double, double) lonLatB,
  ) {
    final a = p.forward(lonLatA.$1, lonLatA.$2);
    final b = p.forward(lonLatB.$1, lonLatB.$2);
    return _Extent(
      math.min(a.x, b.x),
      math.min(a.y, b.y),
      math.max(a.x, b.x),
      math.max(a.y, b.y),
    );
  }

  bool contains(MapPoint p) => p.x >= x0 && p.x < x1 && p.y >= y0 && p.y < y1;
}

/// d3's `geoConicEqualArea` with `.rotate([rotate, 0])`, `.center(center)`,
/// `.parallels(parallels)`, `.scale(scale)`, `.translate(translate)`.
class _ConicEqualArea {
  final double _rotate;
  final double _n, _c, _r0;
  final double _k;
  final double _dx, _dy;

  factory _ConicEqualArea({
    required double rotate,
    required (double, double) center,
    required (double, double) parallels,
    required double scale,
    required (double, double) translate,
  }) {
    final sy0 = math.sin(_rad(parallels.$1));
    final n = (sy0 + math.sin(_rad(parallels.$2))) / 2;
    final c = 1 + sy0 * (2 * n - sy0);
    final r0 = math.sqrt(c) / n;
    // d3 applies the centre in already-rotated coordinates, so it goes
    // through the raw projection directly, not through the rotation.
    final (cx, cy) = _raw(_rad(center.$1), _rad(center.$2), n, c, r0);
    return _ConicEqualArea._(
      _rad(rotate),
      n,
      c,
      r0,
      scale,
      translate.$1 - scale * cx,
      translate.$2 + scale * cy,
    );
  }

  _ConicEqualArea._(
    this._rotate,
    this._n,
    this._c,
    this._r0,
    this._k,
    this._dx,
    this._dy,
  );

  MapPoint forward(double lon, double lat) {
    var lambda = _rad(lon) + _rotate;
    if (lambda.abs() > math.pi) {
      lambda -= (lambda / (2 * math.pi)).round() * 2 * math.pi;
    }
    final (x, y) = _raw(lambda, _rad(lat), _n, _c, _r0);
    return (x: _dx + _k * x, y: _dy - _k * y);
  }

  static (double, double) _raw(
    double lambda,
    double phi,
    double n,
    double c,
    double r0,
  ) {
    final r = math.sqrt(c - 2 * n * math.sin(phi)) / n;
    final a = lambda * n;
    return (r * math.sin(a), r0 - r * math.cos(a));
  }

  static double _rad(double deg) => deg * math.pi / 180;
}
