import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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
import 'common.dart';
import 'flap.dart';

// Things arriving: a strong ease-out, so the first frames already move.
const _easeOut = Cubic(0.23, 1, 0.32, 1);
// Camera flights are on-screen movement: ease-in-out, a notch softer than
// the UI-strength curve so a short flight doesn't hang at the start.
const _cameraCurve = Cubic(0.65, 0, 0.35, 1);

// Events being played right now, anywhere, are green points on the map —
// the owner's call, an exception to the board's amber-for-live rule (your
// own event, when it's on, keeps its amber tag).
const _liveGreen = VortexColors.brandSecondary;

// ── The land ────────────────────────────────────────────────────────────────

/// One state (or DC / Puerto Rico) as drawn on the map.
class UsState {
  /// Census FIPS code, e.g. "23" for Maine.
  final String id;
  final String name;

  /// The state's outline in map space.
  final Path path;
  final Rect bounds;

  UsState(this.id, this.name, this.path) : bounds = path.getBounds();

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
  final Map<String, UsState> _byName;

  UsMapShape._(this.land, this.borders, this.coast, this.states)
    : _byName = {for (final s in states) s.name.toLowerCase(): s};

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

    final land = Path()..fillType = PathFillType.evenOdd;
    final states = <UsState>[];
    for (final state in (json['states'] as List).cast<Map>()) {
      final outline = Path()..fillType = PathFillType.evenOdd;
      for (final ring in state['rings'] as List) {
        trace(land, ring as List, close: true);
        trace(outline, ring, close: true);
      }
      states.add(
        UsState(state['id'] as String, state['name'] as String, outline),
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
    return UsMapShape._(land, borders, coast, states);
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

/// The Home map: the US as a steel plate floating on the running-water
/// backdrop, the season's competitions pinned on it as little departure
/// tags (the day on flaps), events live right now as lamps. Pinch, pan and
/// double-tap zoom; pins keep their size at any zoom and fold into a counted
/// tag when they'd overlap.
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

  /// The picked state: outlined amber, and the camera frames it.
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

class _UsMapState extends ConsumerState<UsMap>
    with SingleTickerProviderStateMixin {
  static const _maxScale = 14.0;
  // Pins closer than this on screen fold into one.
  static const _clusterPx = 34.0;

  final _camera = TransformationController();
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
    _landTap?.cancel();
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
      MatrixUtils.transformPoint(_camera.value, _child(p));

  /// The map point under a point on screen.
  MapPoint? _unproject(Offset screen) {
    final inverse = Matrix4.tryInvert(_camera.value);
    if (inverse == null || _base == 0) return null;
    final c = MatrixUtils.transformPoint(inverse, screen);
    return (x: (c.dx - _origin.dx) / _base, y: (c.dy - _origin.dy) / _base);
  }

  UsState? _stateAtScreen(Offset screen) {
    final p = _unproject(screen);
    return p == null ? null : _shape?.stateAt(p);
  }

  /// What the overlays leave visible, with headroom for the tags, which
  /// stand above the point they mark.
  Rect get _visible {
    final p = widget.overlayPadding;
    return Rect.fromLTRB(
      p.left + 16,
      p.top + 48,
      math.max(p.left + 17, _viewport.width - p.right - 16),
      math.max(p.top + 49, _viewport.height - p.bottom - 12),
    );
  }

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
    final availW = math.max(1.0, size.width - p.left - p.right - 24);
    final availH = math.max(1.0, size.height - p.top - p.bottom - 24);
    _base = math.max(
      0.05,
      math.min(availW / AlbersUsa.width, availH / AlbersUsa.height),
    );
    _origin = Offset(
      p.left + 12 + (availW - AlbersUsa.width * _base) / 2,
      p.top + 12 + (availH - AlbersUsa.height * _base) / 2,
    );
    _margin = size.shortestSide * 0.35;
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
  Matrix4 _fit(Rect mapRect, {double minSpan = 150}) {
    final r = Rect.fromCenter(
      center: mapRect.center,
      width: math.max(mapRect.width, minSpan) * 1.2,
      height: math.max(mapRect.height, minSpan * 0.62) * 1.2,
    );
    final child = Rect.fromPoints(
      _child((x: r.left, y: r.top)),
      _child((x: r.right, y: r.bottom)),
    );
    final v = _visible;
    final s = math
        .min(v.width / child.width, v.height / child.height)
        .clamp(1.0, _maxScale);
    // Barely bigger than the whole country: just show the whole country.
    if (s < 1.08) return Matrix4.identity();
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
    _focus = focus ?? _visible.center;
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
      _clamp(_scale, _translation + (v.center - p)),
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
      _fit(state.bounds, minSpan: 40),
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
    final state = _stateAtScreen(p);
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
    final state = _stateAtScreen(p);
    _hoverAt.value = p;
    if (state?.id != _hoverState.value?.id) _hoverState.value = state;
  }

  // ── Pins ──────────────────────────────────────────────────────────────────

  void _onCamera() {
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
    final selectedState = widget.selectedStateId == null
        ? null
        : shape?.states
              .where((s) => s.id == widget.selectedStateId)
              .firstOrNull;

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _viewport) _layout(size);
        if (_dropClock == null && widget.pins.isNotEmpty) _startDrop();

        // Clipped to its own box: zoomed-in land must not spill over the
        // app's top bar, which sits above the page rather than over it.
        final map = ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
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
                                  glass: glass,
                                  hover: _hoverState,
                                  selectedState: selectedState,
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
                  anchors: [for (final c in _clusters) _child(c.lead.at)],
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

/// The hovered state's name on a small steel plate, with its event count.
class _StateLabel extends StatelessWidget {
  final String name;
  final String? caption;

  const _StateLabel({required this.name, this.caption});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: glass.fillStrong,
        borderRadius: const BorderRadius.all(Radius.circular(3)),
        border: Border.all(color: glass.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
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

/// Positions each marker so its point sits on its anchor, through the live
/// camera transform. Repaints with the camera — no rebuild per frame.
class _PinFlow extends FlowDelegate {
  final TransformationController camera;
  final List<Offset> anchors;

  _PinFlow({required this.camera, required this.anchors})
    : super(repaint: camera);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(_PinMarker.size);

  @override
  void paintChildren(FlowPaintingContext context) {
    final m = camera.value;
    final bounds = Offset.zero & context.size;
    for (var i = 0; i < context.childCount; i++) {
      final p = MatrixUtils.transformPoint(m, anchors[i]);
      // Off-screen pins cost nothing.
      if (!bounds.inflate(80).contains(p)) continue;
      final o = p - _PinMarker.tip;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(o.dx, o.dy, 0),
      );
    }
  }

  @override
  bool shouldRepaint(_PinFlow old) =>
      old.camera != camera || !_sameOffsets(old.anchors, anchors);

  static bool _sameOffsets(List<Offset> a, List<Offset> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The land on the water: a flat steel plate with frame-rule state lines —
/// the same steel as the board's panels, so the map reads as part of the
/// board rather than a picture pasted onto it. Two thin contour lines stand
/// off the shore in the water's own steel. Strokes are divided by the zoom
/// so lines stay hairlines at any scale instead of swelling into ropes.
class _UsMapPainter extends CustomPainter {
  final UsMapShape shape;
  final double base;
  final Offset origin;
  final TransformationController camera;
  final GlassPalette glass;
  final ValueListenable<UsState?> hover;
  final UsState? selectedState;

  _UsMapPainter({
    required this.shape,
    required this.base,
    required this.origin,
    required this.camera,
    required this.glass,
    required this.hover,
    required this.selectedState,
  }) : super(repaint: Listenable.merge([camera, hover]));

  @override
  void paint(Canvas canvas, Size size) {
    // Map units per screen pixel at the current zoom.
    final px = 1 / (base * camera.value.getMaxScaleOnAxis());
    canvas
      ..save()
      ..translate(origin.dx, origin.dy)
      ..scale(base);

    // Shoreline contours: each is a wide stroke with a slightly narrower
    // one cleared out of it, so only a ring remains; the land fill then
    // covers the inner half. Outer first so the inner clear can't eat it.
    final water = glass.dotMesh;
    canvas.saveLayer(shape.land.getBounds().inflate(14 * px), Paint());
    for (final (gap, alpha) in [(11.0, 0.16), (5.0, 0.32)]) {
      final w = 1.0 * px;
      canvas
        ..drawPath(
          shape.coast,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = 2 * gap * px + w
            ..color = water.withValues(alpha: alpha),
        )
        ..drawPath(
          shape.coast,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = 2 * gap * px - w
            ..blendMode = BlendMode.clear,
        );
    }
    canvas.restore();

    // The picked state carries a faint amber wash; the hovered one steps a
    // shade lighter. Both sit under the state lines so the rules stay crisp.
    final picked = selectedState;
    final hovered = hover.value?.id == picked?.id ? null : hover.value;
    canvas.drawPath(shape.land, Paint()..color = glass.fill);
    if (picked != null) {
      canvas.drawPath(
        picked.path,
        Paint()
          ..color = Color.alphaBlend(
            VortexColors.live.withValues(alpha: 0.08),
            glass.fill,
          ),
      );
    }
    if (hovered != null) {
      canvas.drawPath(
        hovered.path,
        Paint()..color = Color.lerp(glass.fill, glass.textSecondary, 0.12)!,
      );
    }
    canvas
      ..drawPath(
        shape.borders,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 1 * px
          ..color = glass.border,
      )
      ..drawPath(
        shape.coast,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 1 * px
          ..color = glass.textSecondary.withValues(alpha: 0.45),
      );
    if (hovered != null) {
      canvas.drawPath(
        hovered.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 1 * px
          ..color = glass.textSecondary,
      );
    }
    if (picked != null) {
      canvas.drawPath(
        picked.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 1.5 * px
          ..color = VortexColors.live,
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
      old.glass != glass ||
      old.hover != hover ||
      old.selectedState != selectedState;
}

// ── The markers ─────────────────────────────────────────────────────────────

/// [board]: the first load — waits its turn, then the tag's flaps spin in
/// like the board resetting. [quiet]: uncovered later (zoom, refresh) or
/// under Reduce Motion — a short fade, flaps already settled.
enum _Entrance { board, quiet }

/// One pin. Your events are departure tags: the day of the month on black
/// flaps in a steel plate, on a hairline stem down to the point it marks.
/// Events live elsewhere are lamps; layer events (Signature) are small steel
/// plates. Selected lights the frame amber; hover warms it toward amber;
/// press dips the opacity. Boards don't bounce: nothing here scales.
class _PinMarker extends StatefulWidget {
  // Room below the point for a bare mark's tap square to centre on it.
  static const size = Size(96, 96);

  /// Where the marked point sits inside the marker.
  static const tip = Offset(48, 74);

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
  /// every 3 s (green for other teams' events, amber for yours). It marks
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
        ? VortexColors.live
        : _hovered
        ? Color.lerp(glass.border, VortexColors.live, 0.65)!
        : glass.border;
    const tip = _PinMarker.tip;
    final count = widget.cluster.count;

    final Widget mark;
    double markTop; // y of the mark's top edge, for the count plate
    if (kind.mine) {
      final size = switch (kind) {
        PinKind.live || PinKind.next => 13.0,
        PinKind.upcoming => 11.0,
        _ => 10.0,
      };
      final start = _lead.event.start?.toLocal();
      final tag = AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: glass.fillStrong,
          borderRadius: const BorderRadius.all(Radius.circular(3)),
          border: Border.all(color: frame, width: selected ? 1.5 : 1),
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
      );
      const stem = 9.0;
      final tagHeight = 1.36 * size + 6 + (selected ? 3 : 2);
      markTop = tip.dy - 3 - stem - tagHeight;
      mark = Stack(
        clipBehavior: Clip.none,
        children: [
          // Stem: a hairline from the tag down to the point.
          Positioned(
            left: tip.dx - 0.5,
            top: tip.dy - 3 - stem,
            width: 1,
            height: stem,
            child: ColoredBox(
              color: selected ? VortexColors.live : glass.textSecondary,
            ),
          ),
          Positioned(
            left: tip.dx - 3,
            top: tip.dy - 3,
            width: 6,
            height: 6,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kind == PinKind.live || selected
                    ? VortexColors.live
                    : glass.textPrimary,
                border: Border.all(color: VortexColors.flap),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: _PinMarker.size.height - (tip.dy - 3 - stem),
            child: Center(child: tag),
          ),
        ],
      );
    } else if (kind == PinKind.liveElsewhere) {
      markTop = tip.dy - 6;
      mark = Stack(
        children: [
          Positioned(
            left: tip.dx - 7,
            top: tip.dy - 7,
            width: 14,
            height: 14,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected || _hovered
                      ? frame
                      : VortexColors.flap.withValues(alpha: 0),
                  width: 1.5,
                ),
              ),
              alignment: Alignment.center,
              child: const Lamp(size: 8, color: _liveGreen),
            ),
          ),
        ],
      );
    } else if (kind == PinKind.local) {
      // A state's competition: a small round stop, dimmed once it's over.
      markTop = tip.dy - 5;
      final past = _lead.event.isPast;
      mark = Stack(
        children: [
          Positioned(
            left: tip.dx - 5,
            top: tip.dy - 5,
            width: 10,
            height: 10,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: past
                    ? Color.lerp(glass.textSecondary, glass.fill, 0.55)
                    : glass.textSecondary,
                border: Border.all(
                  color: selected || _hovered ? frame : VortexColors.flap,
                  width: selected ? 1.5 : 1,
                ),
              ),
            ),
          ),
        ],
      );
    } else {
      markTop = tip.dy - 5;
      mark = Stack(
        children: [
          Positioned(
            left: tip.dx - 5,
            top: tip.dy - 5,
            width: 10,
            height: 10,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              decoration: BoxDecoration(
                color: glass.textSecondary,
                borderRadius: const BorderRadius.all(Radius.circular(2)),
                border: Border.all(
                  color: selected || _hovered ? frame : VortexColors.flap,
                  width: selected ? 1.5 : 1,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // A tag's tap area runs from the tag down to its point. A bare mark gets
    // a 44 px square centred on it, so the land just above a dot still
    // picks its state.
    final (hitTop, hitBottom) = kind.mine
        ? (math.min(markTop - 4, tip.dy - 44), tip.dy + 6)
        : (tip.dy - 22, tip.dy + 22);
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
                  color: kind == PinKind.liveElsewhere
                      ? _liveGreen
                      : VortexColors.live,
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
            left: tip.dx + (kind.mine ? 14 : 8),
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

    return FadeTransition(
      opacity: CurvedAnimation(parent: _fade, curve: _easeOut),
      child: body,
    );
  }
}

/// "+3" beside a tag that stands for several events.
class _CountPlate extends StatelessWidget {
  final int count;

  const _CountPlate({required this.count});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: glass.fill,
        borderRadius: const BorderRadius.all(Radius.circular(3)),
        border: Border.all(color: glass.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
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
    canvas.drawCircle(
      center,
      r,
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
