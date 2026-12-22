import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/event.dart';
import '../../models/id_info.dart';
import '../../utils/albers_usa.dart';
import '../theme/colors.dart';
import '../theme/machined.dart';
import 'common.dart';
import 'flap.dart';
import 'map_tilt.dart';

// Things arriving: a strong ease-out, so the first frames already move.
const _easeOut = Cubic(0.23, 1, 0.32, 1);
// Camera flights are on-screen movement: ease-in-out, a notch softer than
// the UI-strength curve so a short flight doesn't hang at the start.
const _cameraCurve = Cubic(0.65, 0, 0.35, 1);

// ── The land ────────────────────────────────────────────────────────────────

/// One state (or DC / Puerto Rico) as drawn on the map.
class UsState {
  /// Census FIPS code, e.g. "23" for Maine.
  final String id;
  final String name;

  /// The state's outline in map space.
  final Path path;
  final Rect bounds;

  /// Its outline's segments, for its side walls when it's raised.
  final Float32List edges;

  UsState(this.id, this.name, this.path, this.edges)
    : bounds = path.getBounds();

  bool contains(MapPoint p) {
    final o = Offset(p.x, p.y);
    return bounds.contains(o) && path.contains(o);
  }
}

/// The US outline from `assets/map/us_states.json` (built by
/// `tool/build_us_map.dart`), as ready-to-draw paths in map space.
class UsMapShape {
  final Path land;
  final Path borders;
  final Path coast;
  final List<UsState> states;

  /// The coast's segments, for the plate's side walls.
  final Float32List coastEdges;
  final Map<String, UsState> _byName;

  UsMapShape._(
    this.land,
    this.borders,
    this.coast,
    this.states,
    this.coastEdges,
  ) : _byName = {for (final s in states) s.name.toLowerCase(): s};

  static const asset = 'assets/map/us_states.json';

  factory UsMapShape.fromJson(Map<String, dynamic> json) {
    final unit = (json['unit'] as num).toDouble();
    void trace(Path path, List line, {bool close = false}) {
      if (line.length < 4) return;
      double at(int i) => (line[i] as num).toDouble() * unit;
      path.moveTo(at(0), at(1));
      for (var i = 2; i + 1 < line.length; i += 2) {
        path.lineTo(at(i), at(i + 1));
      }
      if (close) path.close();
    }

    // Segments as x1, y1, x2, y2, furthest north first: painted in that
    // order, a nearer wall covers a further one.
    Float32List edgesOf(Iterable<List> lines, {bool close = false}) {
      final out = <(double, double, double, double)>[];
      for (final line in lines) {
        if (line.length < 4) continue;
        double at(int i) => (line[i] as num).toDouble() * unit;
        for (var i = 0; i + 3 < line.length; i += 2) {
          out.add((at(i), at(i + 1), at(i + 2), at(i + 3)));
        }
        if (close) {
          final n = line.length - line.length % 2;
          out.add((at(n - 2), at(n - 1), at(0), at(1)));
        }
      }
      out.sort((a, b) => (a.$2 + a.$4).compareTo(b.$2 + b.$4));
      final flat = Float32List(out.length * 4);
      for (final (i, e) in out.indexed) {
        flat.setAll(i * 4, [e.$1, e.$2, e.$3, e.$4]);
      }
      return flat;
    }

    final land = Path()..fillType = PathFillType.evenOdd;
    final states = <UsState>[];
    for (final state in (json['states'] as List).cast<Map>()) {
      final outline = Path()..fillType = PathFillType.evenOdd;
      for (final ring in state['rings'] as List) {
        trace(land, ring as List, close: true);
        trace(outline, ring, close: true);
      }
      states.add(
        UsState(
          state['id'] as String,
          state['name'] as String,
          outline,
          edgesOf((state['rings'] as List).cast<List>(), close: true),
        ),
      );
    }
    final borders = Path();
    for (final line in json['borders'] as List) {
      trace(borders, line as List);
    }
    final coast = Path();
    for (final line in json['coast'] as List) {
      trace(coast, line as List);
    }
    return UsMapShape._(
      land,
      borders,
      coast,
      states,
      edgesOf((json['coast'] as List).cast<List>()),
    );
  }

  static Future<UsMapShape> load(AssetBundle bundle) async =>
      UsMapShape.fromJson(
        jsonDecode(await bundle.loadString(asset)) as Map<String, dynamic>,
      );

  /// The state called [name] ("Maine", any case), if it's on the map.
  UsState? stateNamed(String? name) =>
      name == null ? null : _byName[name.trim().toLowerCase()];

  UsState? stateAt(MapPoint p) {
    for (final s in states) {
      if (s.contains(p)) return s;
    }
    return null;
  }

  /// The state [location] is in: by its region name when it's a US
  /// address, else by where its coordinates land (RobotEvents leaves the
  /// region blank on a few events).
  UsState? stateOfLocation(Location location) {
    final country = location.country;
    final us =
        country == null ||
        country == 'United States' ||
        country == location.region;
    if (us) {
      if (stateNamed(location.region) case final s?) return s;
    }
    if (MapPin.placeLocation(location) case final at?) return stateAt(at);
    return null;
  }

  /// [events] by the state they're held in (FIPS id → events). Events
  /// abroad and virtual ones are left out.
  Map<String, List<VexEvent>> groupByState(Iterable<VexEvent> events) {
    final out = <String, List<VexEvent>>{};
    for (final e in events) {
      final s = stateOfLocation(e.location);
      if (s != null) (out[s.id] ??= []).add(e);
    }
    return out;
  }
}

final usMapShapeProvider = FutureProvider<UsMapShape>(
  (ref) => UsMapShape.load(rootBundle),
);

// ── Pins ────────────────────────────────────────────────────────────────────

/// Ascending emphasis: a quieter pin never hides a louder one. The first
/// three are other people's events (map layers: a state's competitions,
/// Signature, live elsewhere); the rest are your season.
enum PinKind { local, signature, liveElsewhere, past, upcoming, next, live }

extension PinKindX on PinKind {
  /// Your own competitions carry a date tag; layers are bare marks.
  bool get mine => index >= PinKind.past.index;

  /// Lit: something is being played there right now.
  bool get lit => this == PinKind.live || this == PinKind.liveElsewhere;
}

class MapPin {
  final VexEvent event;
  final MapPoint at;
  final PinKind kind;

  const MapPin(this.event, this.at, this.kind);

  static MapPoint? placeLocation(Location location) {
    final lat = location.coordinates?.lat;
    final lon = location.coordinates?.lon;
    // RobotEvents leaves virtual/remote events at 0,0.
    if (lat == null || lon == null || (lat == 0 && lon == 0)) return null;
    return AlbersUsa.project(lat, lon);
  }

  static MapPoint? _place(VexEvent e) => placeLocation(e.location);

  /// Your season: one pin per event that lands on the map. Events abroad,
  /// virtual ones and ones without coordinates simply aren't pinned — they
  /// are still in the lists.
  static List<MapPin> season(Iterable<VexEvent> events, {VexEvent? next}) => [
    for (final e in events)
      if (_place(e) case final at?)
        MapPin(
          e,
          at,
          e.isToday
              ? PinKind.live
              : e.id == next?.id
              ? PinKind.next
              : e.isPast
              ? PinKind.past
              : PinKind.upcoming,
        ),
  ];

  /// A layer of other events, all of one [kind].
  static List<MapPin> layer(Iterable<VexEvent> events, PinKind kind) => [
    for (final e in events)
      if (_place(e) case final at?) MapPin(e, at, kind),
  ];

  /// Other teams' competitions: Signature and World events as steel
  /// plates, everything else as a small round stop.
  static List<MapPin> others(Iterable<VexEvent> events) => [
    for (final e in events)
      if (_place(e) case final at?)
        MapPin(
          e,
          at,
          e.level == 'Signature' || e.level == 'World'
              ? PinKind.signature
              : PinKind.local,
        ),
  ];

  /// One pin per event across layers, the loudest kind winning (your own
  /// live event beats the same event in the nationwide live layer).
  static List<MapPin> merge(Iterable<List<MapPin>> layers) {
    final byId = <int, MapPin>{};
    for (final layer in layers) {
      for (final p in layer) {
        final had = byId[p.event.id];
        if (had == null || p.kind.index > had.kind.index) byId[p.event.id] = p;
      }
    }
    return byId.values.toList();
  }
}

/// Louder kinds first; upcoming soonest-first, past most-recent-first.
int comparePinPriority(MapPin a, MapPin b) {
  final byKind = b.kind.index.compareTo(a.kind.index);
  if (byKind != 0) return byKind;
  final at = a.event.start, bt = b.event.start;
  if (at == null || bt == null) return a.event.id.compareTo(b.event.id);
  return a.kind == PinKind.past ? bt.compareTo(at) : at.compareTo(bt);
}

class PinCluster {
  final MapPin lead;
  final List<MapPin> members;

  PinCluster(this.lead) : members = [lead];

  int get count => members.length;
}

/// Greedy clustering in map space. Pins are taken loudest first and each
/// joins the first cluster whose lead is within [radius], else leads its
/// own. A cluster sits exactly on its lead, so when zooming splits it the
/// lead stays put and only the others appear. The selected pin always
/// leads — it never vanishes into a neighbour's count.
List<PinCluster> clusterPins(
  List<MapPin> pins,
  double radius, {
  int? selectedId,
}) {
  final ordered = [...pins]
    ..sort((a, b) {
      if (a.event.id == selectedId) return -1;
      if (b.event.id == selectedId) return 1;
      return comparePinPriority(a, b);
    });
  final r2 = radius * radius;
  final clusters = <PinCluster>[];
  for (final pin in ordered) {
    final home = clusters.where((c) {
      final dx = c.lead.at.x - pin.at.x, dy = c.lead.at.y - pin.at.y;
      return dx * dx + dy * dy <= r2;
    }).firstOrNull;
    if (home == null) {
      clusters.add(PinCluster(pin));
    } else {
      home.members.add(pin);
    }
  }
  return clusters;
}

/// What a pin tap hands back to the page.
class MapSelection {
  final VexEvent event;
  final PinKind kind;

  /// Events too close to [event] to ever separate on the map (same venue,
  /// or a few miles apart) — listed under it instead.
  final List<VexEvent> nearby;

  const MapSelection(this.event, this.kind, [this.nearby = const []]);
}

/// Where the camera is: on the season's pins, on the whole country, or
/// wherever the user dragged it.
enum MapFraming { season, nation, free }

/// Lets the page move the camera (the framing plate) and follow it.
class UsMapController {
  final framing = ValueNotifier(MapFraming.nation);
  _UsMapState? _map;

  void frameSeason() => _map?._frameSeason();
  void frameNation() => _map?._frameNation();

  /// Pans/zooms to show [event]'s pin, if it is on the map.
  void reveal(int eventId) => _map?._reveal(eventId, zoomIn: true);

  void dispose() => framing.dispose();
}

// ── The map ─────────────────────────────────────────────────────────────────

/// The Home map: the US as a thick machined plate laid back in the
/// running-water backdrop and seen in perspective, with the season's
/// competitions standing on it as waypoints: yours are signs on posts (the
/// day on flaps), events live right now are lamps. Pinch, pan and double-tap
/// zoom; waypoints stay upright, keep their size at any zoom and fold into a
/// counted one when they'd overlap.
class UsMap extends ConsumerStatefulWidget {
  final List<MapPin> pins;
  final int? selectedId;
  final ValueChanged<MapSelection?> onSelect;

  /// Screen space covered by overlays (header, panels, sheet). The whole-US
  /// view and every camera move keep pins in what's left.
  final EdgeInsets overlayPadding;

  /// The pins framed by "my season" (defaults to all pins). Lets the page
  /// frame the user's own events while layers like Live sprawl nationwide.
  final List<MapPin>? seasonPins;
  final UsMapController? controller;

  /// Tapping land picks the state under the finger; tapping water hands
  /// back null. Without it, states don't light up or take taps.
  final ValueChanged<UsState?>? onStateTap;

  /// The picked state: outlined red, and the camera frames it.
  final String? selectedStateId;

  /// A line under the state's name in the hover label ("8 events").
  final String? Function(UsState state)? stateCaption;

  const UsMap({
    super.key,
    required this.pins,
    required this.onSelect,
    this.selectedId,
    this.overlayPadding = EdgeInsets.zero,
    this.seasonPins,
    this.controller,
    this.onStateTap,
    this.selectedStateId,
    this.stateCaption,
  });

  @override
  ConsumerState<UsMap> createState() => _UsMapState();
}

class _UsMapState extends ConsumerState<UsMap> with TickerProviderStateMixin {
  static const _maxScale = 14.0;
  // Pins closer than this on screen fold into one.
  static const _clusterPx = 42.0;

  final _camera = TransformationController();

  // The camera works on a flat map; the tilt lays that map back. [_lay] plays
  // it once, the first time the land shows in this run of the app.
  final _tilt = MapTilt();
  late final AnimationController _lay;
  static bool _laid = false;

  @visibleForTesting
  MapTilt get tilt => _tilt;

  late final AnimationController _flight = AnimationController(vsync: this)
    ..addListener(_onFlightTick);

  // Flight endpoints. Scale interpolates geometrically (a 1→8× zoom feels
  // even, not back-loaded) while the map point under [_focus] slides
  // linearly — so a double-tap zoom keeps the tapped spot under the finger.
  double _s0 = 1, _s1 = 1;
  Offset _c0 = Offset.zero, _c1 = Offset.zero, _focus = Offset.zero;

  // Map space → the viewer's child space: the whole-US fit.
  Size _viewport = Size.zero;
  double _base = 1;
  Offset _origin = Offset.zero;
  double _margin = 0;

  List<PinCluster> _clusters = const [];
  String _clusterKey = '';

  // First-load choreography: each pin's appearance time on the clock.
  final _dropDelays = <int, Duration>{};
  Stopwatch? _dropClock;
  bool _userMoved = false;

  // Double-tap zoom, by hand: a DoubleTapGestureRecognizer would hold every
  // tap — pins' included — for 300 ms to rule out a second one. Only taps
  // on open land wait now (is it a pick or the start of a zoom?).
  Timer? _landTap;
  Offset? _landTapAt;

  // The state under the mouse, and where the mouse is, for the highlight
  // and its label. Notifiers, so moving the mouse repaints the land and
  // moves the label without rebuilding the map.
  UsMapShape? _shape;
  final _hoverState = ValueNotifier<UsState?>(null);
  final _hoverAt = ValueNotifier<Offset?>(null);
  final _overPin = ValueNotifier(false);
  Offset? _pointer;

  // The land, rasterised once and reused while the camera moves.
  final _plate = _PlateCache();

  // States standing off the plate (hovered, picked, or still sinking back),
  // by id. Each keeps its own height so a new pick never snaps the old one.
  final _lifts = <String, _Lift>{};
  final _liftTick = ValueNotifier(0);

  /// How high, in screen px, the state [id] stands off the plate now.
  @visibleForTesting
  double liftOf(String id) => _lifts[id]?.height.value ?? 0;

  @visibleForTesting
  Object get plate => _plate;

  // The camera is on the picked state: when the overlays resize (the
  // phone sheet fitting the state's board), frame it again.
  bool _stateFramed = false;

  // What "my season" last framed. Season pins can land after the first
  // flight (a state's competitions load after the live layer); until the
  // user takes the camera, a different set is framed again.
  Rect? _framedBounds;

  List<MapPin> get _seasonPins => widget.seasonPins ?? widget.pins;

  @override
  void initState() {
    super.initState();
    widget.controller?._map = this;
    _camera.addListener(_onCamera);
    _lay = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: _laid ? 1 : 0,
    )..addListener(() => _tilt.amount = _cameraCurve.transform(_lay.value));
    _tilt.amount = _lay.value;
    _hoverState.addListener(_retargetLifts);
    // A map that opens on a picked state opens with it already raised.
    if (widget.selectedStateId case final id?) {
      _lifts[id] = _newLift()
        ..target = _Lift.picked
        ..height.value = _Lift.picked;
    }
  }

  @override
  void didUpdateWidget(UsMap old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._map == this) old.controller?._map = null;
      widget.controller?._map = this;
    }
    if (old.pins != widget.pins || old.selectedId != widget.selectedId) {
      _recluster(notify: false);
    }
    final selected = widget.selectedId;
    if (selected != null && selected != old.selectedId) {
      // After this frame: the overlays may be resizing for the new focus.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(selected);
      });
    }
    if (_dropClock != null &&
        !_userMoved &&
        widget.selectedStateId == null &&
        !identical(old.seasonPins, widget.seasonPins) &&
        _seasonPins.isNotEmpty &&
        _boundsOf(_seasonPins) != _framedBounds) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_userMoved) _frameSeason();
      });
    }
    final state = widget.selectedStateId;
    if (state != old.selectedStateId) _retargetLifts();
    if (state == null) {
      _stateFramed = false;
    } else if (state != old.selectedStateId ||
        (_stateFramed && old.overlayPadding != widget.overlayPadding)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.selectedStateId == state) _frameState(state);
      });
    }
  }

  @override
  void dispose() {
    if (widget.controller?._map == this) widget.controller?._map = null;
    _camera
      ..removeListener(_onCamera)
      ..dispose();
    _flight.dispose();
    _lay.dispose();
    _tilt.dispose();
    _landTap?.cancel();
    for (final lift in _lifts.values) {
      lift.height.dispose();
    }
    _liftTick.dispose();
    _plate.dispose();
    _hoverState.dispose();
    _hoverAt.dispose();
    _overPin.dispose();
    super.dispose();
  }

  bool get _still => MediaQuery.of(context).disableAnimations;

  /// Mid-layout (the viewer's LayoutBuilder), listeners can't rebuild yet:
  /// defer to after the frame.
  bool get _inLayout =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  void _setFraming(MapFraming f) {
    final framing = widget.controller?.framing;
    if (framing == null || framing.value == f) return;
    if (_inLayout) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) framing.value = f;
      });
    } else {
      framing.value = f;
    }
  }

  // ── Relief ────────────────────────────────────────────────────────────────

  _Lift _newLift() => _Lift(
    AnimationController(vsync: this, upperBound: _Lift.picked)
      ..addListener(() => _liftTick.value++),
  );

  /// Sends every raised state toward where it belongs now, from wherever it
  /// is, so a pointer or a pick that moves on mid-rise never jumps.
  void _retargetLifts() {
    final picked = widget.selectedStateId;
    final hovered = _hoverState.value?.id;
    _lifts.removeWhere((_, l) {
      final flat =
          l.target == 0 && l.height.value == 0 && !l.height.isAnimating;
      if (flat) l.height.dispose();
      return flat;
    });
    for (final id in [?picked, ?hovered]) {
      _lifts[id] ??= _newLift();
    }
    for (final MapEntry(key: id, value: lift) in _lifts.entries) {
      final to = id == picked
          ? _Lift.picked
          : id == hovered
          ? _Lift.hovered
          : 0.0;
      if (to == lift.target) continue;
      final rising = to > lift.target;
      final wasPicked = lift.target == _Lift.picked;
      lift.target = to;
      // A state let go of keeps its red while it sinks.
      if (to != 0) lift.red = to == _Lift.picked;
      if (_still) {
        lift.height.value = to;
      } else {
        lift.height.animateTo(
          to,
          duration: Duration(
            milliseconds: rising
                ? (to == _Lift.picked ? 220 : 140)
                : (wasPicked ? 160 : 100),
          ),
          curve: _easeOut,
        );
      }
    }
    _liftTick.value++;
  }

  // ── Geometry ──────────────────────────────────────────────────────────────

  double get _scale => _camera.value.getMaxScaleOnAxis();

  Offset get _translation {
    final t = _camera.value.getTranslation();
    return Offset(t.x, t.y);
  }

  double get _pxPerUnit => _base * _scale;

  Offset _child(MapPoint p) =>
      Offset(_origin.dx + p.x * _base, _origin.dy + p.y * _base);

  Offset _screen(MapPoint p) =>
      _tilt.toScreen(MatrixUtils.transformPoint(_camera.value, _child(p)));

  /// The map point under a point of the flat plane.
  MapPoint? _unproject(Offset flat) {
    final inverse = Matrix4.tryInvert(_camera.value);
    if (inverse == null || _base == 0) return null;
    final c = MatrixUtils.transformPoint(inverse, flat);
    return (x: (c.dx - _origin.dx) / _base, y: (c.dy - _origin.dy) / _base);
  }

  UsState? _stateAtFlat(Offset flat) {
    final p = _unproject(flat);
    return p == null ? null : _shape?.stateAt(p);
  }

  /// What the overlays leave visible, with headroom for the waypoints, which
  /// stand above the point they mark.
  Rect get _visible {
    final p = widget.overlayPadding;
    return Rect.fromLTRB(
      p.left + 16,
      p.top + _headroom,
      math.max(p.left + 17, _viewport.width - p.right - 16),
      math.max(p.top + _headroom + 1, _viewport.height - p.bottom - 12),
    );
  }

  static const _headroom = 68.0;

  static Matrix4 _matrix(double s, Offset t) =>
      Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(t.dx, t.dy, 0);

  /// Keeps a programmatic target inside the viewer's pan boundary, so the
  /// next drag doesn't snap the camera back.
  Matrix4 _clamp(double s, Offset t) {
    final w = _viewport.width, h = _viewport.height;
    return _matrix(
      s,
      Offset(
        t.dx.clamp(w - (w + _margin) * s, _margin * s),
        t.dy.clamp(h - (h + _margin) * s, _margin * s),
      ),
    );
  }

  void _layout(Size size) {
    final moved = !_viewport.isEmpty;
    _viewport = size;
    final p = widget.overlayPadding;
    final open = Rect.fromLTWH(
      p.left + 12,
      p.top + 36,
      math.max(1.0, size.width - p.left - p.right - 24),
      math.max(1.0, size.height - p.top - p.bottom - 56),
    );
    _tilt.place(pivot: open.center, distance: size.height * 1.5);
    final land = _tilt.fit(const Size(AlbersUsa.width, AlbersUsa.height), open);
    _base = math.max(0.05, land.width / AlbersUsa.width);
    _origin = land.topLeft;
    _margin = size.longestSide * 0.35;
    if (moved) {
      _flight.stop();
      _camera.value = Matrix4.identity();
      _setFraming(MapFraming.nation);
    }
    _recluster(notify: false);
  }

  Rect _boundsOf(Iterable<MapPin> pins) {
    var l = double.infinity, t = double.infinity;
    var r = -double.infinity, b = -double.infinity;
    for (final p in pins) {
      l = math.min(l, p.at.x);
      t = math.min(t, p.at.y);
      r = math.max(r, p.at.x);
      b = math.max(b, p.at.y);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Camera that frames [mapRect] in the visible area. A lone pin or a
  /// tight cluster is widened to [minSpan] map units (~450 miles at 150)
  /// so it lands in a region, not on a street.
  Matrix4 _fit(Rect mapRect, {double minSpan = 150, bool orNation = true}) {
    final r = Rect.fromCenter(
      center: mapRect.center,
      width: math.max(mapRect.width, minSpan) * 1.2,
      height: math.max(mapRect.height, minSpan * 0.62) * 1.2,
    );
    final child = Rect.fromPoints(
      _child((x: r.left, y: r.top)),
      _child((x: r.right, y: r.bottom)),
    );
    final v = _tilt.fit(child.size, _visible);
    final s = (v.width / child.width).clamp(1.0, _maxScale);
    // Not much closer than the whole country: show the whole country, centred,
    // rather than one with a coast cut off. Never for a picked state, which
    // has to come out from behind the phone's sheet.
    if (orNation && s < 1.3) return Matrix4.identity();
    return _clamp(s, v.center - child.center * s);
  }

  // ── Camera ────────────────────────────────────────────────────────────────

  void _flyTo(
    Matrix4 target, {
    Duration duration = const Duration(milliseconds: 460),
    Offset? focus,
  }) {
    _flight.stop();
    if (_still || _viewport.isEmpty) {
      _camera.value = target;
      return;
    }
    _focus = focus ?? _tilt.toFlat(_visible.center);
    _s0 = _scale;
    _s1 = target.getMaxScaleOnAxis();
    final t1 = target.getTranslation();
    _c0 = (_focus - _translation) / _s0;
    _c1 = (_focus - Offset(t1.x, t1.y)) / _s1;
    _flight
      ..duration = duration
      ..forward(from: 0);
  }

  void _onFlightTick() {
    final t = _cameraCurve.transform(_flight.value);
    final s = _s0 * math.pow(_s1 / _s0, t).toDouble();
    final c = Offset.lerp(_c0, _c1, t)!;
    _camera.value = _matrix(s, _focus - c * s);
  }

  void _frameSeason({Duration duration = const Duration(milliseconds: 460)}) {
    _stateFramed = false;
    final pins = _seasonPins.isNotEmpty ? _seasonPins : widget.pins;
    if (pins.isEmpty) return _frameNation();
    _framedBounds = _boundsOf(pins);
    _flyTo(_fit(_framedBounds!), duration: duration);
    _setFraming(MapFraming.season);
  }

  void _frameNation() {
    _stateFramed = false;
    _flyTo(Matrix4.identity());
    _setFraming(MapFraming.nation);
  }

  void _onInteractionStart(ScaleStartDetails _) {
    // The finger owns the camera from here: drop any flight in progress.
    _flight.stop();
    _userMoved = true;
    _stateFramed = false;
    _setFraming(MapFraming.free);
  }

  void _zoomAt(Offset p) {
    final s0 = _scale;
    final s1 = math.min(s0 * 2.2, _maxScale);
    if (s1 <= s0 * 1.01) return;
    final k = s1 / s0;
    _userMoved = true;
    _stateFramed = false;
    _setFraming(MapFraming.free);
    _flyTo(
      _clamp(s1, (_translation - p) * k + p),
      duration: const Duration(milliseconds: 300),
      focus: p,
    );
  }

  /// Brings a pin into view. Selection only pans (the user chose the zoom);
  /// [zoomIn] — a list row asking "where is this?" — also zooms to a
  /// regional view if the map is showing the whole country.
  void _reveal(int id, {bool zoomIn = false}) {
    final pin = widget.pins.where((p) => p.event.id == id).firstOrNull;
    if (pin == null || _viewport.isEmpty) return;
    if (zoomIn && _scale < 2) {
      _userMoved = true;
      _flyTo(_fit(Rect.fromLTWH(pin.at.x, pin.at.y, 0, 0), minSpan: 90));
      _setFraming(MapFraming.free);
      return;
    }
    final p = _screen(pin.at);
    final v = _visible.deflate(8);
    if (v.contains(p)) return;
    _stateFramed = false;
    _flyTo(
      _clamp(_scale, _translation + (_tilt.toFlat(v.center) - _tilt.toFlat(p))),
      duration: const Duration(milliseconds: 420),
    );
    _setFraming(MapFraming.free);
  }

  /// Flies to fit a state in what the overlays leave visible. Small states
  /// are widened to a region, so Rhode Island isn't a wall of land.
  void _frameState(String id) {
    final state = _shape?.states.where((s) => s.id == id).firstOrNull;
    if (state == null || _viewport.isEmpty) return;
    _userMoved = true;
    _flyTo(
      _fit(state.bounds, minSpan: 40, orNation: false),
      duration: const Duration(milliseconds: 520),
    );
    _stateFramed = true;
    _setFraming(MapFraming.free);
  }

  /// A tap on land or water: a second tap close by soon after zooms in;
  /// otherwise the tap lets go of the selected pin and picks the state
  /// under it (water: none).
  void _onLandTap(TapUpDetails d) {
    final p = d.localPosition;
    final first = _landTapAt;
    if (_landTap?.isActive == true &&
        first != null &&
        (p - first).distance < 32) {
      _landTap!.cancel();
      _landTap = null;
      _zoomAt(p);
      return;
    }
    _landTap?.cancel();
    _landTapAt = p;
    final state = _stateAtFlat(p);
    _landTap = Timer(kDoubleTapTimeout, () {
      if (!mounted) return;
      widget.onSelect(null);
      widget.onStateTap?.call(state);
    });
  }

  // ── Hover ─────────────────────────────────────────────────────────────────

  void _onHover(PointerHoverEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return;
    _pointer = e.localPosition;
    _updateHover();
  }

  void _onExit(PointerExitEvent _) {
    _pointer = null;
    _hoverAt.value = null;
    _hoverState.value = null;
  }

  void _updateHover() {
    final p = _pointer;
    if (p == null || widget.onStateTap == null) return;
    final state = _stateAtFlat(_tilt.toFlat(p));
    _hoverAt.value = p;
    if (state?.id != _hoverState.value?.id) _hoverState.value = state;
  }

  // ── Pins ──────────────────────────────────────────────────────────────────

  void _onCamera() {
    _plate.cameraMoved();
    _recluster(notify: !_inLayout);
    // A flight moves the land under a still mouse.
    if (_pointer != null && !_inLayout) _updateHover();
  }

  void _recluster({required bool notify}) {
    if (_viewport.isEmpty) return;
    // Live points cluster only among themselves: one never folds into a
    // tag's count, so everything being played right now stays visible.
    final radius = _clusterPx / _pxPerUnit;
    final lit = [
      for (final p in widget.pins)
        if (p.kind == PinKind.liveElsewhere) p,
    ];
    final rest = [
      for (final p in widget.pins)
        if (p.kind != PinKind.liveElsewhere) p,
    ];
    final clusters =
        [
          ...clusterPins(rest, radius, selectedId: widget.selectedId),
          ...clusterPins(lit, radius, selectedId: widget.selectedId),
        ]..sort((a, b) {
          // Paint order: quiet pins underneath, the loudest and the
          // selected one on top.
          if (a.lead.event.id == widget.selectedId) return 1;
          if (b.lead.event.id == widget.selectedId) return -1;
          return a.lead.kind.index.compareTo(b.lead.kind.index);
        });
    final key = [
      for (final c in clusters)
        '${c.lead.event.id}:${c.lead.kind.index}:${c.count}',
    ].join(',');
    if (key == _clusterKey) return;
    _clusterKey = key;
    if (notify) {
      setState(() => _clusters = clusters);
    } else {
      _clusters = clusters;
    }
  }

  void _layBack() {
    _laid = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _still ? _lay.value = 1 : _lay.forward();
    });
  }

  /// First time pins arrive: fly from the whole country to the season, and
  /// let the tags flip in as the camera settles — the lead (your live or
  /// next event) first, then upcoming by date with shrinking gaps; past
  /// tags and the other layers come in together, last, because they are
  /// context rather than news.
  void _startDrop() {
    var base = 0;
    if (!_userMoved) {
      final pins = _seasonPins.isNotEmpty ? _seasonPins : widget.pins;
      _framedBounds = _boundsOf(pins);
      final target = _fit(_framedBounds!);
      if (target.getMaxScaleOnAxis() > 1) {
        base = 320; // overlap the back half of the flight
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_userMoved) {
            _frameSeason(duration: const Duration(milliseconds: 700));
          }
        });
      } else {
        _setFraming(MapFraming.season);
      }
    }
    const gaps = [70, 55, 45, 35, 30, 25];
    var support = base, i = 0;
    for (final pin in [...widget.pins]..sort(comparePinPriority)) {
      final ms = switch (pin.kind) {
        PinKind.live || PinKind.next => base,
        PinKind.upcoming => support += gaps[math.min(i++, gaps.length - 1)],
        PinKind.past ||
        PinKind.liveElsewhere ||
        PinKind.signature ||
        PinKind.local => base + 180,
      };
      _dropDelays[pin.event.id] = Duration(
        milliseconds: math.min(ms, base + 280),
      );
    }
    _dropClock = Stopwatch()..start();
  }

  /// How a pin that's just been created appears. Only matters the first
  /// time its marker builds; markers that persist keep their state.
  (_Entrance, Duration) _entranceFor(MapPin lead) {
    if (_still) return (_Entrance.quiet, Duration.zero);
    final scheduled = _dropDelays[lead.event.id];
    final clock = _dropClock;
    if (scheduled != null &&
        clock != null &&
        clock.elapsed < scheduled + const Duration(milliseconds: 200)) {
      final wait = scheduled - clock.elapsed;
      return (_Entrance.board, wait.isNegative ? Duration.zero : wait);
    }
    // Uncovered by a zoom, or arrived with a refresh: fade in, no flap
    // spin — zooming is too frequent for the board to clatter each time.
    return (_Entrance.quiet, Duration.zero);
  }

  void _onClusterTap(PinCluster cluster) {
    if (cluster.count == 1) {
      widget.onSelect(MapSelection(cluster.lead.event, cluster.lead.kind));
      return;
    }
    // Would zooming in ever pull these apart? If even full zoom leaves them
    // overlapping (same venue), select the lead and list the rest.
    final lead = cluster.lead.at;
    final spread = cluster.members.fold<double>(0, (m, p) {
      final dx = p.at.x - lead.x, dy = p.at.y - lead.y;
      return math.max(m, math.sqrt(dx * dx + dy * dy));
    });
    if (spread * _base * _maxScale <= _clusterPx * 1.2) {
      widget.onSelect(
        MapSelection(cluster.lead.event, cluster.lead.kind, [
          for (final p in cluster.members.skip(1)) p.event,
        ]),
      );
      return;
    }
    _userMoved = true;
    _setFraming(MapFraming.free);
    _flyTo(_fit(_boundsOf(cluster.members), minSpan: 24));
  }

  @override
  Widget build(BuildContext context) {
    final shape = ref.watch(usMapShapeProvider).valueOrNull;
    _shape = shape;
    final glass = GlassPalette.of(context);
    final states = widget.onStateTap != null;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _viewport) _layout(size);
        if (shape != null && !_laid) _layBack();
        if (_dropClock == null && widget.pins.isNotEmpty) _startDrop();

        // Clipped to its own box: zoomed-in land must not spill over the
        // app's top bar, which sits above the page rather than over it.
        final map = ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              TiltedPlane(
                tilt: _tilt,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _onLandTap,
                  child: InteractiveViewer(
                    transformationController: _camera,
                    minScale: 1,
                    maxScale: _maxScale,
                    boundaryMargin: EdgeInsets.all(_margin),
                    clipBehavior: Clip.none,
                    onInteractionStart: _onInteractionStart,
                    child: SizedBox.fromSize(
                      size: size,
                      child: AnimatedOpacity(
                        opacity: shape == null ? 0 : 1,
                        duration: const Duration(milliseconds: 220),
                        curve: _easeOut,
                        child: shape == null
                            ? null
                            : RepaintBoundary(
                                child: CustomPaint(
                                  painter: _UsMapPainter(
                                    shape: shape,
                                    base: _base,
                                    origin: _origin,
                                    camera: _camera,
                                    tilt: _tilt,
                                    glass: glass,
                                    dpr: dpr,
                                    cache: _plate,
                                    lifts: _lifts,
                                    liftTick: _liftTick,
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
              _PinLayer(
                delegate: _PinFlow(
                  camera: _camera,
                  tilt: _tilt,
                  anchors: [for (final c in _clusters) _child(c.lead.at)],
                  states: [
                    for (final c in _clusters) shape?.stateAt(c.lead.at)?.id,
                  ],
                  lifts: _lifts,
                  liftTick: _liftTick,
                  front: _clusters.indexWhere(
                    (c) => c.lead.event.id == widget.selectedId,
                  ),
                ),
                children: [
                  for (final c in _clusters)
                    RepaintBoundary(
                      key: ValueKey(c.lead.event.id),
                      child: () {
                        final (entrance, delay) = _entranceFor(c.lead);
                        return _PinMarker(
                          cluster: c,
                          selected: c.lead.event.id == widget.selectedId,
                          entrance: entrance,
                          delay: delay,
                          onTap: () => _onClusterTap(c),
                          onHoverChanged: (on) => _overPin.value = on,
                        );
                      }(),
                    ),
                ],
              ),
              // The hovered state's name rides beside the cursor; a pin's own
              // tooltip takes over while the mouse is on a pin.
              if (states)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ListenableBuilder(
                      listenable: Listenable.merge([
                        _hoverState,
                        _hoverAt,
                        _overPin,
                      ]),
                      builder: (context, _) {
                        final state = _hoverState.value;
                        final at = _hoverAt.value;
                        if (state == null || at == null || _overPin.value) {
                          return const SizedBox.shrink();
                        }
                        return CustomSingleChildLayout(
                          delegate: _HoverLabelLayout(at),
                          child: _StateLabel(
                            name: state.name,
                            caption: widget.stateCaption?.call(state),
                          ),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        );
        if (!states) return map;
        // Land is clickable: the cursor says so over a state.
        return ValueListenableBuilder<UsState?>(
          valueListenable: _hoverState,
          builder: (context, hovered, child) => MouseRegion(
            cursor: hovered != null
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            onHover: _onHover,
            onExit: _onExit,
            child: child,
          ),
          child: map,
        );
      },
    );
  }
}

/// Puts the hover label below-right of the cursor, flipping to the other
/// side near the map's edges.
class _HoverLabelLayout extends SingleChildLayoutDelegate {
  final Offset at;

  _HoverLabelLayout(this.at);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = at.dx + 14;
    var y = at.dy + 20;
    if (x + child.width > size.width - 8) x = at.dx - 14 - child.width;
    if (y + child.height > size.height - 8) y = at.dy - 12 - child.height;
    return Offset(math.max(8, x), math.max(8, y));
  }

  @override
  bool shouldRelayout(_HoverLabelLayout old) => old.at != at;
}

/// The hovered state's name on a small raised plate, with its event count.
class _StateLabel extends StatelessWidget {
  final String name;
  final String? caption;

  const _StateLabel({required this.name, this.caption});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return DecoratedBox(
      decoration: MachinedDecoration(
        fill: glass.fillStrong,
        edge: glass.border,
        radius: const BorderRadius.all(Radius.circular(3)),
        wall: 2,
        shadow: 1,
      ),
      child: Padding(
        // The bottom 2 px are the plate's side wall.
        padding: const EdgeInsets.fromLTRB(9, 6, 9, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name.toUpperCase(),
              style: theme.textTheme.labelMedium?.copyWith(
                color: glass.textPrimary,
                letterSpacing: 1.2,
              ),
            ),
            if (caption != null)
              Text(
                caption!.toUpperCase(),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: glass.textSecondary,
                  letterSpacing: 1.2,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A layer of pins over the map that doesn't hide the map from the pointer:
/// a pin still takes its tap and hover, but a drag, pinch or wheel that
/// starts on one reaches the map underneath and moves it. (A pin's tap
/// still wins: it is first in the arena.)
class _PinLayer extends Flow {
  _PinLayer({required super.delegate, super.children});

  @override
  RenderFlow createRenderObject(BuildContext context) =>
      _RenderPinLayer(delegate: delegate, clipBehavior: clipBehavior);
}

class _RenderPinLayer extends RenderFlow {
  _RenderPinLayer({required super.delegate, super.clipBehavior});

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    super.hitTest(result, position: position);
    return false;
  }
}

/// Stands each marker on its anchor, through the live camera and the tilt:
/// upright, a little smaller further away, nearer ones in front. Repaints
/// with the camera, no rebuild per frame.
class _PinFlow extends FlowDelegate {
  final TransformationController camera;
  final MapTilt tilt;
  final List<Offset> anchors;

  /// The state each stands in, whose [lifts] height it rides.
  final List<String?> states;
  final Map<String, _Lift> lifts;

  /// The selected pin, drawn over the rest wherever it stands.
  final int front;

  _PinFlow({
    required this.camera,
    required this.tilt,
    required this.anchors,
    required this.states,
    required this.lifts,
    required ValueListenable<int> liftTick,
    required this.front,
  }) : super(repaint: Listenable.merge([camera, tilt, liftTick]));

  // Panning and zooming never change which of two pins is nearer.
  late final _order = [for (var i = 0; i < anchors.length; i++) i]
    ..sort((a, b) {
      if (a == front) return 1;
      if (b == front) return -1;
      final d = anchors[a].dy.compareTo(anchors[b].dy);
      return d != 0 ? d : a.compareTo(b);
    });

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(_PinMarker.size);

  @override
  void paintChildren(FlowPaintingContext context) {
    final m = camera.value;
    final view = (Offset.zero & context.size).inflate(110);
    const tip = _PinMarker.tip;
    for (final i in _order) {
      final flat = MatrixUtils.transformPoint(m, anchors[i]);
      final height = lifts[states[i]]?.height.value ?? 0;
      final p = tilt.toScreen(flat - Offset(0, height));
      // Off-screen pins cost nothing.
      if (!view.contains(p)) continue;
      final k = tilt.scaleAt(flat).clamp(0.78, 1.18);
      context.paintChild(
        i,
        transform: Matrix4.translationValues(
          p.dx - tip.dx * k,
          p.dy - tip.dy * k,
          0,
        )..multiply(Matrix4.diagonal3Values(k, k, 1)),
      );
    }
  }

  @override
  bool shouldRepaint(_PinFlow old) =>
      old.camera != camera ||
      old.tilt != tilt ||
      old.front != front ||
      !listEquals(old.states, states) ||
      !_sameOffsets(old.anchors, anchors);

  static bool _sameOffsets(List<Offset> a, List<Offset> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// A state standing off the plate. [height] is in screen px.
class _Lift {
  static const hovered = 6.0;
  static const picked = 13.0;

  final AnimationController height;
  double target = 0;

  /// Wears the pick's red (and keeps it while sinking).
  bool red = false;

  _Lift(this.height);
}

/// The land on the water: a thick graphite plate cut to the country's shape,
/// lit from above and slightly left like the rest of the board. State lines
/// are engraved into it, its side wall stands in the water and its shadow
/// lies on it. Everything here works in map units; [px] is one screen pixel
/// in those units, so lines stay hairlines and the plate keeps its thickness
/// at any zoom.
class _Plate {
  final UsMapShape shape;
  final GlassPalette glass;

  _Plate(this.shape, this.glass);

  late final Rect bounds = shape.land.getBounds();

  /// Room round the land, in screen px, for the side wall and its shadow.
  static const pad = 64.0;

  /// The side wall's on-screen height at [px]: grows a little as the land
  /// does, so a phone's small country isn't a slab.
  static double thickness(double px) =>
      (15 * math.pow(1 / px, 0.25)).clamp(9.0, 26.0).toDouble();

  /// The map is laid back toward the reader, so height off the water shows
  /// as distance straight down the plane.
  static Offset _drop(double height) => Offset(0, height);

  /// The side walls, one quad per outline segment, each lit by which way it
  /// faces: the light is up and to the left. [shift] places their top edge.
  void _walls(
    Canvas canvas,
    Float32List edges,
    Offset shift,
    Offset drop, {
    double red = 0,
  }) {
    final n = edges.length ~/ 4;
    if (n == 0) return;
    final at = Float32List(n * 12);
    final ink = Int32List(n * 6);
    final lit = _dark
        ? BoardLight.lift(glass.fill, 0.2)
        : Color.lerp(glass.fill, glass.textSecondary, 0.25)!;
    final shaded = _dark
        ? BoardLight.fall(glass.fill, 0.42)
        : Color.lerp(glass.fill, glass.textSecondary, 0.75)!;
    // A ramp, so shading thousands of segments doesn't mix a colour for each.
    const ramp = 24;
    final tops = Int32List(ramp + 1), feet = Int32List(ramp + 1);
    for (var i = 0; i <= ramp; i++) {
      final c = Color.lerp(
        Color.lerp(shaded, lit, i / ramp)!,
        VortexColors.selected,
        0.45 * red,
      )!;
      tops[i] = c.toARGB32();
      feet[i] = BoardLight.fall(c, 0.4).toARGB32();
    }
    for (var i = 0; i < n; i++) {
      final x1 = edges[i * 4] + shift.dx, y1 = edges[i * 4 + 1] + shift.dy;
      final x2 = edges[i * 4 + 2] + shift.dx, y2 = edges[i * 4 + 3] + shift.dy;
      final dx = x2 - x1, dy = y2 - y1;
      final len = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
      // The normal on the reader's side.
      final nx = (dx >= 0 ? -dy : dy) / len, ny = dx.abs() / len;
      final light = ((-0.8 * nx + 0.35 * ny + 0.8) / 1.68).clamp(0.0, 1.0);
      final tone = (light * ramp).round();
      at.setAll(i * 12, [
        x1, y1, x2, y2, x2 + drop.dx, y2 + drop.dy, //
        x1, y1, x2 + drop.dx, y2 + drop.dy, x1 + drop.dx, y1 + drop.dy,
      ]);
      final top = tops[tone], foot = feet[tone];
      ink.setAll(i * 6, [top, top, foot, top, foot, foot]);
    }
    canvas.drawVertices(
      ui.Vertices.raw(VertexMode.triangles, at, colors: ink),
      BlendMode.dst,
      Paint(),
    );
  }

  bool get _dark => glass.fill.computeLuminance() < 0.5;

  Color get _wallTop => _dark
      ? BoardLight.lift(glass.fill, 0.025)
      : Color.lerp(glass.fill, glass.textSecondary, 0.45)!;

  /// The bottom arris, catching a little light off the water.
  Color get _arris => Color.lerp(glass.fill, glass.textSecondary, 0.13)!;

  /// One shade across the whole country, so a raised state matches the
  /// plate it was cut from. [lighten] steps it toward the light.
  ui.Shader _face([double lighten = 0]) =>
      ui.Gradient.linear(bounds.topCenter, bounds.bottomCenter, [
        BoardLight.lift(glass.fill, 0.062 + lighten),
        BoardLight.lift(glass.fill, 0.034 + lighten),
      ]);

  static Paint _line(double width, Color color) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..strokeWidth = width
    ..color = color;

  /// [path] drawn [at] an offset, without copying it.
  static void _draw(Canvas canvas, Path path, Offset at, Paint paint) {
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..drawPath(path, paint)
      ..restore();
  }

  void _grain(Canvas canvas, Path clip, double px) {
    canvas
      ..save()
      ..clipPath(clip)
      // Grain is a screen-sized speckle, whatever the zoom.
      ..scale(px);
    final b = clip.getBounds();
    BoardGrain.paint(
      canvas,
      RRect.fromRectAndRadius(
        Rect.fromLTRB(b.left / px, b.top / px, b.right / px, b.bottom / px),
        Radius.zero,
      ),
    );
    canvas.restore();
  }

  /// The lit chamfer and its shaded side, just inside [outline]'s edge: each
  /// stroke is nudged half a pixel and clipped to the face, so the light one
  /// survives on upper-left edges and the dark one on lower-right edges.
  void _chamfer(Canvas canvas, Path clip, Path outline, double px) {
    final nudge = Offset(0.6 * px, 0.8 * px);
    canvas
      ..save()
      ..clipPath(clip);
    _draw(
      canvas,
      outline,
      -nudge,
      _line(1.6 * px, VortexColors.black.withValues(alpha: 0.45)),
    );
    _draw(
      canvas,
      outline,
      nudge,
      _line(1.6 * px, VortexColors.white.withValues(alpha: 0.28)),
    );
    canvas.restore();
  }

  /// State lines cut into the face: a dark groove with its far lip lit.
  void _engrave(Canvas canvas, double px) {
    _draw(
      canvas,
      shape.borders,
      Offset(0.7 * px, 0.8 * px),
      _line(px, VortexColors.white.withValues(alpha: _dark ? 0.15 : 0.8)),
    );
    canvas.drawPath(
      shape.borders,
      _line(
        px,
        _dark
            ? BoardLight.fall(glass.fill, 0.7)
            : Color.lerp(glass.fill, glass.textSecondary, 0.5)!,
      ),
    );
  }

  /// One faint contour where the plate meets the water, standing off both
  /// the face's edge and the wall's foot.
  void _waterline(Canvas canvas, Offset drop, double px) {
    canvas.saveLayer(
      bounds.inflate(pad * px),
      Paint()..color = VortexColors.black.withValues(alpha: 0.15),
    );
    for (final at in [Offset.zero, drop]) {
      _draw(canvas, shape.coast, at, _line(15 * px, glass.dotMesh));
    }
    for (final at in [Offset.zero, drop]) {
      _draw(
        canvas,
        shape.coast,
        at,
        _line(13 * px, glass.dotMesh)..blendMode = BlendMode.clear,
      );
    }
    canvas.restore();
  }

  /// The whole resting plate. Costly (blurs, a swept side wall): record it,
  /// don't paint it every frame.
  void paint(Canvas canvas, double px) {
    final height = thickness(px);
    final drop = _drop(height) * px;

    _waterline(canvas, drop, px);

    // The shadow on the water: a soft cast, then a tight line at the foot.
    _draw(
      canvas,
      shape.land,
      drop + Offset(3 * px, 7 * px),
      Paint()
        ..color = VortexColors.black.withValues(alpha: _dark ? 0.6 : 0.2)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 7 * px),
    );
    _draw(
      canvas,
      shape.land,
      drop + Offset(px, 1.5 * px),
      Paint()..color = VortexColors.black.withValues(alpha: _dark ? 0.45 : 0.2),
    );

    // The side walls, over the plate's own outline at the water: that gives
    // them a smooth foot, its last pixel the lit arris.
    _draw(canvas, shape.land, drop, Paint()..color = _arris);
    _walls(
      canvas,
      shape.coastEdges,
      Offset.zero,
      drop * ((height - 1.4) / height),
    );

    canvas.drawPath(shape.land, Paint()..shader = _face());
    _grain(canvas, shape.land, px);
    _engrave(canvas, px);
    canvas.drawPath(
      shape.coast,
      _line(px, glass.textSecondary.withValues(alpha: 0.18)),
    );
    _chamfer(canvas, shape.land, shape.coast, px);
  }

  /// The plate without its blurs or sweep: cheap enough for any frame. Fills
  /// in where a fast pan has outrun the cached image.
  void paintPlain(Canvas canvas, double px) {
    _draw(
      canvas,
      shape.land,
      _drop(thickness(px)) * px,
      Paint()..color = _wallTop,
    );
    canvas.drawPath(shape.land, Paint()..shader = _face());
    _engrave(canvas, px);
    canvas.drawPath(
      shape.coast,
      _line(px, glass.textSecondary.withValues(alpha: 0.4)),
    );
  }

  /// [state] lifted [height] screen px off the plate, as its own small block.
  /// [red] 0..1 is how much of the pick's red it wears.
  void paintRaised(
    Canvas canvas,
    UsState state,
    double px, {
    required double height,
    required double red,
  }) {
    if (height <= 0) return;
    // How far up it is, against the hover height: fades the new edges in.
    final t = (height / _Lift.hovered).clamp(0.0, 1.0);
    final rise = -_drop(height) * px;
    final top = state.path.shift(rise);
    final shadow = state.path.shift(Offset(height * 0.45, height * 0.3) * px);

    canvas
      ..drawPath(
        shadow,
        _line(3 * px, VortexColors.black.withValues(alpha: 0.16 * t)),
      )
      ..drawPath(
        shadow,
        Paint()..color = VortexColors.black.withValues(alpha: 0.4 * t),
      );

    _walls(canvas, state.edges, rise, -rise, red: red);

    canvas.drawPath(top, Paint()..shader = _face(0.045 * t));
    if (red > 0) {
      canvas.drawPath(
        top,
        Paint()..color = VortexColors.selected.withValues(alpha: 0.08 * red),
      );
    }
    _grain(canvas, top, px);
    _chamfer(canvas, top, top, px);
    canvas.drawPath(
      top,
      _line(
        (1 + 0.5 * red) * px,
        Color.lerp(
          glass.textSecondary.withValues(alpha: 0.8 * t),
          VortexColors.selected,
          red,
        )!,
      ),
    );
  }
}

/// The resting plate as a bitmap. A camera frame only moves that bitmap; it
/// is drawn again, sharp, once the camera settles, or mid-move when it has
/// stretched past [_stretch] or the view has run off it (at most every
/// [_gap]). Covers what's on screen plus a margin, never past [_maxSide] px.
class _PlateCache extends ChangeNotifier {
  static const _settleAfter = Duration(milliseconds: 120);
  static const _gap = Duration(milliseconds: 160);
  static const _stretch = 1.35;
  static const _maxSide = 4096;

  ui.Image? image;

  /// How many times the plate has been rasterised.
  int records = 0;

  /// The camera zoom [image] was drawn for.
  double zoom = 1;

  /// Where [image] lies, in the viewer's child space.
  Rect rect = Rect.zero;

  Object? _key;
  Timer? _timer;
  bool _settled = false;
  final _since = Stopwatch();

  void cameraMoved() {
    if (image == null) return;
    _timer?.cancel();
    _timer = Timer(_settleAfter, () {
      _settled = true;
      notifyListeners();
    });
  }

  void paint(
    Canvas canvas, {
    required _Plate plate,
    required Size size,
    required double base,
    required Offset origin,
    required Matrix4 camera,
    required MapTilt tilt,
    required double dpr,
  }) {
    final key = (plate.shape, plate.glass, base, origin, dpr);
    if (key != _key) {
      _key = key;
      _drop();
    }
    final s = camera.getMaxScaleOnAxis();
    final move = camera.getTranslation();
    final shift = Offset(move.x, move.y);
    final footprint = Rect.fromLTRB(
      origin.dx + plate.bounds.left * base,
      origin.dy + plate.bounds.top * base,
      origin.dx + plate.bounds.right * base,
      origin.dy + plate.bounds.bottom * base,
    ).inflate(_Plate.pad / s);
    // Laid back, the screen looks out over more of the plane than its size.
    final seen = tilt.flatBounds(Offset.zero & size);
    final view = ((seen.topLeft - shift) / s) & (seen.size / s);
    final need = view.intersect(footprint);
    if (need.width <= 0 || need.height <= 0) return;

    bool covers() =>
        image != null &&
        rect.inflate(0.5 / s).contains(need.topLeft) &&
        rect.inflate(0.5 / s).contains(need.bottomRight);
    final ratio = s / zoom;
    final exact = covers() && (ratio - 1).abs() < 0.001;
    final stale = !covers() || ratio > _stretch || ratio < 1 / _stretch;
    if (image == null ||
        (_settled && !exact) ||
        (stale && _since.elapsed >= _gap)) {
      _record(plate, size, base, origin, s, dpr, need, footprint);
    }
    _settled = false;

    void toMap() => canvas
      ..translate(origin.dx, origin.dy)
      ..scale(base);

    if (!covers()) {
      canvas
        ..save()
        ..clipRect(rect, clipOp: ui.ClipOp.difference);
      toMap();
      plate.paintPlain(canvas, 1 / (base * s));
      canvas.restore();
    }

    final image_ = image!;
    canvas.drawImageRect(
      image_,
      Offset.zero & Size(image_.width.toDouble(), image_.height.toDouble()),
      rect,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  void _record(
    _Plate plate,
    Size size,
    double base,
    Offset origin,
    double s,
    double dpr,
    Rect need,
    Rect footprint,
  ) {
    // A margin to pan into, trimmed first when the bitmap would be too big.
    double margin(double side) => math.max(
      0,
      math.min(size.shortestSide * 0.2, (_maxSide / dpr - side * s) / 2) / s,
    );
    final mx = margin(need.width), my = margin(need.height);
    final want = Rect.fromLTRB(
      need.left - mx,
      need.top - my,
      need.right + mx,
      need.bottom + my,
    ).intersect(footprint);
    // Device px per child unit; only a screen past 4096 px loses any.
    final k = math.min(dpr * s, (_maxSide - 2) / want.longestSide);
    final left = (want.left * k).floorToDouble();
    final top = (want.top * k).floorToDouble();
    final width = math.max(1, ((want.right * k).ceil() - left).toInt());
    final height = math.max(1, ((want.bottom * k).ceil() - top).toInt());

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..translate(-left, -top)
      ..scale(k)
      ..translate(origin.dx, origin.dy)
      ..scale(base);
    plate.paint(canvas, 1 / (base * s));
    final picture = recorder.endRecording();
    final drawn = picture.toImageSync(width, height);
    picture.dispose();

    image?.dispose();
    image = drawn;
    rect = Rect.fromLTWH(left / k, top / k, width / k, height / k);
    zoom = s;
    records++;
    _since
      ..reset()
      ..start();
  }

  void _drop() {
    image?.dispose();
    image = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _drop();
    super.dispose();
  }
}

/// The cached plate, then whichever states are standing off it.
class _UsMapPainter extends CustomPainter {
  final UsMapShape shape;
  final double base;
  final Offset origin;
  final TransformationController camera;
  final MapTilt tilt;
  final GlassPalette glass;
  final double dpr;
  final _PlateCache cache;
  final Map<String, _Lift> lifts;
  final ValueListenable<int> liftTick;

  _UsMapPainter({
    required this.shape,
    required this.base,
    required this.origin,
    required this.camera,
    required this.tilt,
    required this.glass,
    required this.dpr,
    required this.cache,
    required this.lifts,
    required this.liftTick,
  }) : super(repaint: Listenable.merge([camera, tilt, cache, liftTick]));

  @override
  void paint(Canvas canvas, Size size) {
    final plate = _Plate(shape, glass);
    cache.paint(
      canvas,
      plate: plate,
      size: size,
      base: base,
      origin: origin,
      camera: camera.value,
      tilt: tilt,
      dpr: dpr,
    );
    if (lifts.isEmpty) return;
    final px = 1 / (base * camera.value.getMaxScaleOnAxis());
    canvas
      ..save()
      ..translate(origin.dx, origin.dy)
      ..scale(base);
    // Lowest first: a rising state passes over one that is sinking.
    final raised = lifts.entries.toList()
      ..sort((a, b) => a.value.height.value.compareTo(b.value.height.value));
    for (final MapEntry(key: id, value: lift) in raised) {
      final state = shape.states.where((s) => s.id == id).firstOrNull;
      if (state == null) continue;
      final height = lift.height.value;
      plate.paintRaised(
        canvas,
        state,
        px,
        height: height,
        red: !lift.red
            ? 0
            : lift.target == _Lift.picked
            ? 1
            : height / _Lift.picked,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_UsMapPainter old) =>
      old.shape != shape ||
      old.base != base ||
      old.origin != origin ||
      old.camera != camera ||
      old.tilt != tilt ||
      old.glass != glass ||
      old.dpr != dpr;
}

// ── The markers ─────────────────────────────────────────────────────────────

/// [board]: the first load — waits its turn, then the tag's flaps spin in
/// like the board resetting. [quiet]: uncovered later (zoom, refresh) or
/// under Reduce Motion — a short fade, flaps already settled.
enum _Entrance { board, quiet }

/// One waypoint, standing on the plate. Your events are signs: the day of
/// the month on black flaps in the face of a solid block, on a post whose
/// height says how much it matters (next or live tallest, past shortest).
/// Events live elsewhere are lamps on posts, local stops round heads and
/// Signature events cut gems. Selected turns the post and frame red; hover
/// warms them toward red; press dips the opacity. Boards don't bounce:
/// nothing here scales.
class _PinMarker extends StatefulWidget {
  static const size = Size(96, 124);

  /// Where the marked point sits inside the marker.
  static const tip = Offset(48, 102);

  final PinCluster cluster;
  final bool selected;
  final _Entrance entrance;
  final Duration delay;
  final VoidCallback onTap;

  /// Tells the map the mouse is on a pin, so the state label steps aside.
  final ValueChanged<bool>? onHoverChanged;

  const _PinMarker({
    required this.cluster,
    required this.selected,
    required this.entrance,
    required this.delay,
    required this.onTap,
    this.onHoverChanged,
  });

  @override
  State<_PinMarker> createState() => _PinMarkerState();
}

class _PinMarkerState extends State<_PinMarker> with TickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: Duration(
      milliseconds: widget.entrance == _Entrance.board ? 220 : 160,
    ),
  );
  AnimationController? _pulse;
  Timer? _wait;
  bool _shown = false;
  bool _pressed = false;
  bool _hovered = false;

  MapPin get _lead => widget.cluster.lead;

  @override
  void initState() {
    super.initState();
    if (widget.delay <= Duration.zero) {
      _show();
    } else {
      _wait = Timer(widget.delay, _show);
    }
  }

  void _show() {
    if (!mounted) return;
    setState(() => _shown = true);
    _fade.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(_PinMarker old) {
    super.didUpdateWidget(old);
    _syncPulse();
  }

  /// A lit pin pulses — the lamp's ring spreading over the land, one ring
  /// every 3 s (green for other teams' events, red for yours). It marks
  /// "being played right now" and nothing else.
  void _syncPulse() {
    final want = _lead.kind.lit && !MediaQuery.of(context).disableAnimations;
    if (!want) {
      _pulse?.dispose();
      _pulse = null;
    } else {
      _pulse ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 3000),
      )..repeat();
    }
  }

  @override
  void dispose() {
    // Unmounting doesn't fire onExit.
    if (_hovered) widget.onHoverChanged?.call(false);
    _wait?.cancel();
    _pulse?.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.shrink();
    final glass = GlassPalette.of(context);
    final kind = _lead.kind;
    final selected = widget.selected;
    final frame = selected
        ? VortexColors.selected
        : _hovered
        ? Color.lerp(glass.border, VortexColors.selected, 0.65)!
        : glass.border;
    const tip = _PinMarker.tip;
    final count = widget.cluster.count;

    final metal = selected
        ? VortexColors.selected
        : _hovered
        ? Color.lerp(glass.textSecondary, VortexColors.selected, 0.5)!
        : glass.textSecondary;
    final post = switch (kind) {
      PinKind.live || PinKind.next => 28.0,
      PinKind.upcoming => 20.0,
      PinKind.past => 12.0,
      // Tall enough to show over a sign standing just in front.
      PinKind.liveElsewhere => 28.0,
      PinKind.signature => 16.0,
      PinKind.local => 12.0,
    };

    final Widget head;
    final double headHeight;
    if (kind.mine) {
      final size = switch (kind) {
        PinKind.live || PinKind.next => 13.0,
        PinKind.upcoming => 11.0,
        _ => 10.0,
      };
      final start = _lead.event.start?.toLocal();
      headHeight = 1.36 * size + 4 + (selected ? 3 : 2) + _BlockPainter.depth;
      head = CustomPaint(
        painter: _BlockPainter(glass.fillStrong),
        child: Padding(
          padding: const EdgeInsets.only(
            top: _BlockPainter.depth,
            right: _BlockPainter.depth,
          ),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
            decoration: BoxDecoration(
              color: glass.fillStrong,
              border: Border.all(color: frame, width: selected ? 1.5 : 1),
              borderRadius: const BorderRadius.all(Radius.circular(1.5)),
            ),
            child: FlapText(
              start == null ? '–' : '${start.day}',
              size: size,
              minCells: 2,
              intro: widget.entrance == _Entrance.board,
              ink: kind == PinKind.live
                  ? VortexColors.live
                  : kind == PinKind.past
                  ? VortexColors.inkSecondaryDark
                  : null,
            ),
          ),
        ),
      );
    } else {
      final past = kind == PinKind.local && _lead.event.isPast;
      headHeight = switch (kind) {
        PinKind.signature => 17,
        PinKind.liveElsewhere => 13,
        _ => 11,
      };
      head = SizedBox(
        width: kind == PinKind.signature ? 13 : headHeight,
        height: headHeight,
        child: switch (kind) {
          PinKind.liveElsewhere => Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _BallPainter(
                    selected || _hovered ? metal : VortexColors.flap,
                  ),
                ),
              ),
              const Lamp(size: 8),
            ],
          ),
          PinKind.signature => CustomPaint(painter: _GemPainter(metal)),
          _ => CustomPaint(
            painter: _BallPainter(
              // A competition that's over is dimmed.
              past && !selected ? Color.lerp(metal, glass.fill, 0.5)! : metal,
            ),
          ),
        },
      );
    }
    // y of the head's top edge, for the count plate and the tap area.
    final markTop = tip.dy - post - headHeight;
    final mark = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _PostPainter(
              height: post,
              head: headHeight,
              metal: metal,
              foot: kind == PinKind.live && !selected
                  ? VortexColors.live
                  : metal,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: _PinMarker.size.height - (tip.dy - post),
          child: Center(child: head),
        ),
      ],
    );

    // The tap area runs from the head down to the point it stands on.
    final hitTop = math.min(markTop - 4, tip.dy - 40);
    final hitBottom = tip.dy + 6;
    final label = count > 1
        ? '${_lead.event.name} and ${count - 1} more'
        : _lead.event.name;

    final body = Stack(
      clipBehavior: Clip.none,
      children: [
        if (_pulse != null)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _PulsePainter(
                  progress: _pulse!,
                  center: tip,
                  color: VortexColors.live,
                ),
              ),
            ),
          ),
        Positioned.fill(
          child: AnimatedOpacity(
            opacity: _pressed ? 0.7 : 1,
            duration: const Duration(milliseconds: 120),
            child: mark,
          ),
        ),
        if (count > 1)
          Positioned(
            left: tip.dx + (kind.mine ? 15 : 8),
            top: markTop - 8,
            child: IgnorePointer(child: _CountPlate(count: count)),
          ),
        Positioned(
          left: tip.dx - 24,
          top: hitTop,
          width: 48,
          height: hitBottom - hitTop,
          child: webTooltip(
            label,
            Semantics(
              button: true,
              selected: selected,
              label: label,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) {
                  setState(() => _hovered = true);
                  widget.onHoverChanged?.call(true);
                },
                onExit: (_) {
                  setState(() => _hovered = false);
                  widget.onHoverChanged?.call(false);
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  onTapDown: (_) => setState(() => _pressed = true),
                  onTapUp: (_) => setState(() => _pressed = false),
                  onTapCancel: () => setState(() => _pressed = false),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    // On the first load waypoints come up out of the plate; ones uncovered
    // later only fade.
    return AnimatedBuilder(
      animation: _fade,
      builder: (context, child) {
        final t = _easeOut.transform(_fade.value);
        return Opacity(
          opacity: t,
          child: widget.entrance == _Entrance.board
              ? Transform.translate(
                  offset: Offset(0, 14 * (1 - t)),
                  child: child,
                )
              : child,
        );
      },
      child: body,
    );
  }
}

/// A waypoint's post: a metal cylinder standing on a round foot, its shadow
/// lying across the land away from the light.
class _PostPainter extends CustomPainter {
  final double height;

  /// The head's height, for how long a shadow the whole thing throws.
  final double head;
  final Color metal;
  final Color foot;

  _PostPainter({
    required this.height,
    required this.head,
    required this.metal,
    required this.foot,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const tip = _PinMarker.tip;
    // Flat on the plane, so everything on the ground is squashed by the tilt.
    const throwTo = Offset(0.62, 0.16);
    final neck = tip + throwTo * height;
    final shadow = Paint()
      ..color = BoardLight.contact
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2);
    canvas
      ..drawLine(
        tip,
        neck,
        shadow
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      )
      ..drawOval(
        Rect.fromCenter(
          center: neck + throwTo * (head / 2),
          width: head * 0.95,
          height: head * 0.42,
        ),
        shadow,
      );

    final base = Rect.fromCenter(center: tip, width: 9, height: 6);
    final shaft = Rect.fromLTRB(
      tip.dx - 1.25,
      tip.dy - height - 1,
      tip.dx + 1.25,
      tip.dy,
    );
    canvas
      // The foot's side wall, then its top.
      ..drawOval(base.translate(0, 1.5), Paint()..color = VortexColors.flap)
      ..drawOval(
        base,
        Paint()
          ..shader = ui.Gradient.linear(base.topLeft, base.bottomRight, [
            BoardLight.lift(foot, 0.35),
            BoardLight.fall(foot, 0.45),
          ]),
      )
      ..drawRect(
        shaft,
        Paint()
          ..shader = ui.Gradient.linear(
            shaft.topLeft,
            shaft.topRight,
            [
              BoardLight.fall(metal, 0.15),
              BoardLight.lift(metal, 0.5),
              BoardLight.fall(metal, 0.6),
            ],
            const [0, 0.35, 1],
          ),
      );
  }

  @override
  bool shouldRepaint(_PostPainter old) =>
      old.height != height ||
      old.head != head ||
      old.metal != metal ||
      old.foot != foot;
}

/// The top and right side of a sign: seen from above and in front, those are
/// the faces that show round its front.
class _BlockPainter extends CustomPainter {
  static const depth = 4.0;

  final Color fill;

  _BlockPainter(this.fill);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    const d = depth;
    canvas
      ..drawPath(
        Path()..addPolygon([
          const Offset(0.5, d + 0.5),
          const Offset(d, 0),
          Offset(w, 0),
          Offset(w - d, d + 0.5),
        ], true),
        Paint()..color = BoardLight.lift(fill, 0.34),
      )
      ..drawPath(
        Path()..addPolygon([
          Offset(w - d - 0.5, d),
          Offset(w, 0),
          Offset(w, h - d),
          Offset(w - d - 0.5, h - 0.5),
        ], true),
        Paint()..color = BoardLight.fall(fill, 0.5),
      );
  }

  @override
  bool shouldRepaint(_BlockPainter old) => old.fill != fill;
}

/// A turned metal ball, brightest toward the light.
class _BallPainter extends CustomPainter {
  final Color metal;

  _BallPainter(this.metal);

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    canvas
      ..drawCircle(
        c,
        r,
        Paint()
          ..shader = ui.Gradient.radial(
            c + Offset(-r * 0.35, -r * 0.45),
            r * 1.5,
            [BoardLight.lift(metal, 0.65), metal, BoardLight.fall(metal, 0.6)],
            const [0, 0.42, 1],
          ),
      )
      ..drawCircle(
        c,
        r - 0.25,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = VortexColors.flap,
      );
  }

  @override
  bool shouldRepaint(_BallPainter old) => old.metal != metal;
}

/// A cut gem: four flat facets, each as light as the way it faces.
class _GemPainter extends CustomPainter {
  final Color metal;

  _GemPainter(this.metal);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final top = Offset(w / 2, 0), foot = Offset(w / 2, h);
    final left = Offset(0, h * 0.42), right = Offset(w, h * 0.42);
    // The near corner of its waist, below centre because we look down on it.
    final near = Offset(w * 0.44, h * 0.54);
    for (final (a, b, color) in [
      (top, left, BoardLight.lift(metal, 0.6)),
      (top, right, BoardLight.lift(metal, 0.12)),
      (foot, left, BoardLight.fall(metal, 0.2)),
      (foot, right, BoardLight.fall(metal, 0.58)),
    ]) {
      canvas.drawPath(
        Path()..addPolygon([a, b, near], true),
        Paint()..color = color,
      );
    }
    canvas.drawPath(
      Path()..addPolygon([top, right, foot, left], true),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..color = VortexColors.flap,
    );
  }

  @override
  bool shouldRepaint(_GemPainter old) => old.metal != metal;
}

/// "+3" beside a tag that stands for several events.
class _CountPlate extends StatelessWidget {
  final int count;

  const _CountPlate({required this.count});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return DecoratedBox(
      decoration: MachinedDecoration(
        fill: glass.fillStrong,
        edge: glass.border,
        radius: const BorderRadius.all(Radius.circular(3)),
        wall: 2,
        shadow: 0.6,
      ),
      child: Padding(
        // The bottom 2 px are the plate's side wall.
        padding: const EdgeInsets.fromLTRB(5, 2, 5, 4),
        child: Text(
          '+${count - 1}',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: glass.textPrimary,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }
}

/// One ring spreading out from a lit point and fading, then a pause: 1.8 s
/// of ring in every 3 s.
class _PulsePainter extends CustomPainter {
  final Animation<double> progress;
  final Offset center;
  final Color color;

  _PulsePainter({
    required this.progress,
    required this.center,
    required this.color,
  }) : super(repaint: progress);

  @override
  void paint(Canvas canvas, Size size) {
    final p = progress.value / 0.6;
    if (p >= 1) return;
    final r = 4 + 16 * _easeOut.transform(p);
    // Lying on the land, so foreshortened like it.
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: 2.4 * r,
        height: 2.4 * r * math.cos(MapTilt.pitch),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 0.55 * (1 - p)),
    );
  }

  @override
  bool shouldRepaint(_PulsePainter old) =>
      old.center != center || old.color != color;
}
