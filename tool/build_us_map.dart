// VEX Vortex — build the Home map's US outline asset.
//
// Reads us-atlas's unprojected state topology (U.S. Census Bureau
// cartographic boundaries, 2017), projects it with the app's own
// `AlbersUsa` (so pins and land share one projection), simplifies each arc
// once (shared borders simplify identically on both sides — no slivers),
// and writes `assets/map/us_states.json`:
//
//   states  — per-state rings for the land fill (flat [x, y, x, y, …])
//   borders — arcs shared by two states (interior state lines)
//   coast   — arcs owned by one state (the outer shoreline / frontier)
//
// Coordinates are map space (975×610) stored as integer tenths.
//
//   dart run tool/build_us_map.dart                     (downloads us-atlas)
//   dart run tool/build_us_map.dart --in=states-10m.json
//
// Only needs re-running if the projection or the tolerance changes.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:vex_vortex/utils/albers_usa.dart';

const _source = 'https://cdn.jsdelivr.net/npm/us-atlas@3.0.1/states-10m.json';
const _out = 'assets/map/us_states.json';

// Max deviation (map units) a simplified arc may stray from the original.
// The whole-US view on a phone is ~0.4 px/unit, the deepest zoom ~5 px/unit,
// so 0.25 stays under a pixel at every zoom the map allows.
const _tolerance = 0.25;

// Pacific territories have no inset in Albers USA; VEX doesn't visit them.
const _skip = {'60', '66', '69'};

Future<void> main(List<String> args) async {
  final inArg = args
      .where((a) => a.startsWith('--in='))
      .map((a) => a.substring(5))
      .firstOrNull;
  final raw = inArg != null
      ? await File(inArg).readAsString()
      : await _download(_source);
  final topo = jsonDecode(raw) as Map<String, dynamic>;

  // ── Decode the quantized, delta-encoded arcs into lon/lat. ─────────────
  final transform = topo['transform'] as Map<String, dynamic>;
  final scale = [
    for (final v in transform['scale'] as List) (v as num).toDouble(),
  ];
  final translate = [
    for (final v in transform['translate'] as List) (v as num).toDouble(),
  ];
  final arcs = <List<(double, double)>>[
    for (final arc in topo['arcs'] as List)
      () {
        var x = 0, y = 0;
        return [
          for (final p in (arc as List).cast<List>())
            (
              (x += (p[0] as num).toInt()) * scale[0] + translate[0],
              (y += (p[1] as num).toInt()) * scale[1] + translate[1],
            ),
        ];
      }(),
  ];

  // ── Which state owns each arc (and how many do)? ───────────────────────
  final states =
      ((topo['objects'] as Map)['states'] as Map)['geometries'] as List;
  final owners = <int, Set<String>>{};
  final kept = <Map<String, dynamic>>[];
  for (final g in states.cast<Map<String, dynamic>>()) {
    final id = g['id'] as String;
    if (_skip.contains(id)) continue;
    kept.add(g);
    for (final i in _arcIndices(g)) {
      owners.putIfAbsent(i < 0 ? ~i : i, () => {}).add(id);
    }
  }

  // ── Project + simplify each arc exactly once. ──────────────────────────
  final projected = <int, List<MapPoint>>{};
  for (final MapEntry(key: i, value: ids) in owners.entries) {
    final fips = ids.first; // every owner of an arc shares one inset
    projected[i] = _simplify([
      for (final (lon, lat) in arcs[i])
        AlbersUsa.projectForState(fips, lat, lon),
    ], _tolerance);
  }

  List<MapPoint> arcPoints(int i) =>
      i < 0 ? projected[~i]!.reversed.toList() : projected[i]!;

  List<int> flat(Iterable<MapPoint> pts) => [
    for (final p in pts) ...[(p.x * 10).round(), (p.y * 10).round()],
  ];

  final outStates = <Map<String, dynamic>>[];
  for (final g in kept) {
    final polygons = switch (g['type']) {
      'Polygon' => [g['arcs'] as List],
      'MultiPolygon' => (g['arcs'] as List).cast<List>(),
      _ => const <List>[],
    };
    final rings = <List<int>>[];
    for (final polygon in polygons) {
      for (final ring in polygon.cast<List>()) {
        final pts = <MapPoint>[];
        for (final i in ring.cast<int>()) {
          final a = arcPoints(i);
          pts.addAll(pts.isEmpty ? a : a.skip(1));
        }
        // Simplification can collapse a speck of an island to a sliver;
        // anything under three points has no area to fill. The far
        // Aleutians land left of the viewport entirely — drop them rather
        // than paint off-canvas.
        if (pts.length >= 4 && !_offCanvas(pts)) rings.add(flat(pts));
      }
    }
    outStates.add({
      'id': g['id'],
      'name': (g['properties'] as Map)['name'],
      'rings': rings,
    });
  }

  final borders = [
    for (final MapEntry(key: i, value: ids) in owners.entries)
      if (ids.length > 1 && !_offCanvas(projected[i]!)) flat(projected[i]!),
  ];
  final coast = [
    for (final MapEntry(key: i, value: ids) in owners.entries)
      if (ids.length == 1 && !_offCanvas(projected[i]!)) flat(projected[i]!),
  ];

  final points = [
    ...outStates.expand((s) => s['rings'] as List<List<int>>),
  ].fold<int>(0, (n, r) => n + r.length ~/ 2);

  await File(_out).create(recursive: true);
  await File(_out).writeAsString(
    jsonEncode({
      'width': AlbersUsa.width,
      'height': AlbersUsa.height,
      'unit': 0.1,
      'source':
          'U.S. Census Bureau cartographic boundaries (2017) via '
          'us-atlas 3.0.1, Copyright 2013-2019 Michael Bostock, ISC license',
      'states': outStates,
      'borders': borders,
      'coast': coast,
    }),
  );
  stdout.writeln(
    'wrote $_out — ${outStates.length} states, '
    '$points ring points, ${borders.length} border arcs, '
    '${coast.length} coast arcs, '
    '${(await File(_out).length()) ~/ 1024} KB',
  );
}

bool _offCanvas(List<MapPoint> pts) => pts.every((p) => p.x < 0);

Iterable<int> _arcIndices(Map<String, dynamic> g) sync* {
  final arcs = g['arcs'] as List;
  if (g['type'] == 'Polygon') {
    for (final ring in arcs) {
      yield* (ring as List).cast<int>();
    }
  } else if (g['type'] == 'MultiPolygon') {
    for (final polygon in arcs) {
      for (final ring in polygon as List) {
        yield* (ring as List).cast<int>();
      }
    }
  }
}

/// Douglas–Peucker. Endpoints always survive, which is what keeps arcs
/// stitched together after simplification.
List<MapPoint> _simplify(List<MapPoint> pts, double tolerance) {
  if (pts.length < 3) return pts;
  final keep = List<bool>.filled(pts.length, false)
    ..[0] = true
    ..[pts.length - 1] = true;
  final stack = <(int, int)>[(0, pts.length - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    var worst = -1.0, at = -1;
    for (var i = a + 1; i < b; i++) {
      final d = _segmentDistance(pts[i], pts[a], pts[b]);
      if (d > worst) {
        worst = d;
        at = i;
      }
    }
    if (worst > tolerance) {
      keep[at] = true;
      stack
        ..add((a, at))
        ..add((at, b));
    }
  }
  return [
    for (var i = 0; i < pts.length; i++)
      if (keep[i]) pts[i],
  ];
}

double _segmentDistance(MapPoint p, MapPoint a, MapPoint b) {
  final dx = b.x - a.x, dy = b.y - a.y;
  final len2 = dx * dx + dy * dy;
  final t = len2 == 0
      ? 0.0
      : (((p.x - a.x) * dx + (p.y - a.y) * dy) / len2).clamp(0.0, 1.0);
  final ex = a.x + t * dx - p.x, ey = a.y + t * dy - p.y;
  return math.sqrt(ex * ex + ey * ey);
}

Future<String> _download(String url) async {
  stdout.writeln('downloading $url');
  final client = HttpClient();
  try {
    final res = await (await client.getUrl(Uri.parse(url))).close();
    if (res.statusCode != 200) {
      throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
    }
    return await res.transform(utf8.decoder).join();
  } finally {
    client.close();
  }
}
