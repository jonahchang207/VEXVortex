import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/ui/widgets/us_map.dart';
import 'package:vex_vortex/utils/albers_usa.dart';

VexEvent _event(
  int id,
  double lat,
  double lon, {
  DateTime? start,
  String? level,
}) => VexEvent(
  id: id,
  sku: 'RE-TEST-$id',
  name: 'Event $id',
  start: start,
  level: level,
  season: const IdInfo(id: 1, name: ''),
  program: const IdInfo(id: 1, name: ''),
  location: Location(
    coordinates: Coordinates(lat: lat, lon: lon),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bundled outline', () {
    late UsMapShape shape;

    setUpAll(() async {
      shape = await UsMapShape.load(rootBundle);
    });

    // The point of sharing one projection between the asset builder and
    // the pins: a pin for an inland city must land on land. Inland on
    // purpose — the outline is simplified to a quarter map-unit (~3/4 mi),
    // which is enough to move a waterfront downtown into the sea.
    const inland = <String, (double, double)>{
      'Denver': (39.7392, -104.9903),
      'Kansas City': (39.0997, -94.5786),
      'Atlanta': (33.749, -84.388),
      'Phoenix': (33.4484, -112.074),
      'Columbus, OH': (39.9612, -82.9988),
      'Dallas': (32.7767, -96.797),
      'Fairbanks (inset)': (64.8378, -147.7164),
      'Mililani, HI (inset)': (21.4513, -158.0153),
      'Caguas, PR (inset)': (18.2341, -66.0485),
    };
    for (final MapEntry(key: name, value: (lat, lon)) in inland.entries) {
      test('$name lands on land', () {
        final p = AlbersUsa.project(lat, lon)!;
        expect(shape.land.contains(Offset(p.x, p.y)), isTrue);
      });
    }

    test('open water is not land', () {
      // Gulf of Mexico and Lake Michigan both project, neither is land.
      for (final (lat, lon) in [(26.0, -90.0), (43.5, -87.0)]) {
        final p = AlbersUsa.project(lat, lon)!;
        expect(shape.land.contains(Offset(p.x, p.y)), isFalse);
      }
    });

    test('the outline fills the viewport it was built for', () {
      final b = shape.land.getBounds();
      // Only the Aleutian tail strays left of the frame, as it does in d3;
      // islands entirely off-canvas were dropped by the builder.
      expect(b.left, greaterThan(-60));
      expect(b.right, lessThanOrEqualTo(AlbersUsa.width));
      expect(b.width, greaterThan(AlbersUsa.width * 0.9));
    });

    group('states', () {
      test('every state, DC and Puerto Rico can be hit', () {
        expect(shape.states.length, greaterThanOrEqualTo(52));
        expect(shape.stateNamed('Maine')?.id, '23');
        expect(shape.stateNamed('  maine ')?.id, '23');
        expect(shape.stateNamed('Ontario'), isNull);
      });

      test('a point lands in the state it is in', () {
        for (final (lat, lon, name) in [
          (44.3106, -69.7795, 'Maine'), // Augusta
          (39.7392, -104.9903, 'Colorado'),
          (39.9612, -82.9988, 'Ohio'),
          (64.8378, -147.7164, 'Alaska'),
        ]) {
          final p = AlbersUsa.project(lat, lon)!;
          expect(shape.stateAt(p)?.name, name, reason: '$lat,$lon');
        }
        // Open water is in no state.
        expect(shape.stateAt(AlbersUsa.project(26.0, -90.0)!), isNull);
      });

      test('a location goes by its region name, else its coordinates', () {
        // Named: wins even when the coordinates say otherwise.
        expect(
          shape
              .stateOfLocation(
                const Location(
                  region: 'Maine',
                  country: 'United States',
                  coordinates: Coordinates(lat: 39.74, lon: -104.99),
                ),
              )
              ?.name,
          'Maine',
        );
        // No region: the coordinates decide.
        expect(
          shape
              .stateOfLocation(
                const Location(
                  coordinates: Coordinates(lat: 39.74, lon: -104.99),
                ),
              )
              ?.name,
          'Colorado',
        );
        // A same-named region abroad is not the state.
        expect(
          shape.stateOfLocation(
            const Location(region: 'Georgia', country: 'Canada'),
          ),
          isNull,
        );
      });

      test('events group by state; virtual and foreign ones drop out', () {
        final byState = shape.groupByState([
          _event(1, 44.31, -69.78), // Maine
          _event(2, 43.66, -70.26), // Portland, ME
          _event(3, 39.74, -104.99), // Denver
          _event(4, 0, 0), // virtual
          _event(5, 51.5, -0.12), // London
        ]);
        expect(byState['23']!.map((e) => e.id), [1, 2]);
        expect(byState['08']!.map((e) => e.id), [3]);
        expect(byState.values.expand((l) => l).length, 3);
      });
    });
  });

  group('a state\'s competitions', () {
    test('Signature and World events are plates, the rest round stops', () {
      final pins = MapPin.others([
        _event(1, 39.74, -104.99, level: 'Signature'),
        _event(2, 39.75, -105.0, level: 'World'),
        _event(3, 32.78, -96.80, level: 'State'),
        _event(4, 32.79, -96.81),
        _event(5, 0, 0, level: 'Signature'), // virtual: no pin
      ]);
      expect({for (final p in pins) p.event.id: p.kind}, {
        1: PinKind.signature,
        2: PinKind.signature,
        3: PinKind.local,
        4: PinKind.local,
      });
    });
  });

  group('pins', () {
    final next = _event(1, 39.74, -104.99, start: DateTime(2099, 3, 1));
    final events = [
      next,
      _event(2, 39.75, -105.0, start: DateTime(2099, 4, 1)), // Denver too
      _event(3, 32.78, -96.80, start: DateTime(2099, 2, 1)), // Dallas
      _event(4, 51.5, -0.13), // London: not on this map
      _event(5, 0, 0), // RobotEvents' "no coordinates"
    ];

    test('only events that land on the map get pins', () {
      final pins = MapPin.season(events, next: next);
      expect(pins.map((p) => p.event.id), unorderedEquals([1, 2, 3]));
      expect(pins.firstWhere((p) => p.event.id == 1).kind, PinKind.next);
      expect(pins.firstWhere((p) => p.event.id == 3).kind, PinKind.upcoming);
    });

    test('nearby pins fold under the loudest one, and split when zoomed', () {
      final pins = MapPin.season(events, next: next);
      final wide = clusterPins(pins, 30);
      expect(wide, hasLength(2));
      final denver = wide.firstWhere((c) => c.count == 2);
      expect(denver.lead.event.id, 1, reason: 'the next event leads');

      expect(clusterPins(pins, 0.05), hasLength(3));
    });

    test('layers merge one pin per event, the loudest kind winning', () {
      final season = MapPin.season(events, next: next);
      final liveLayer = MapPin.layer([
        events[0],
        events[2],
      ], PinKind.liveElsewhere);
      final merged = MapPin.merge([liveLayer, season]);
      expect(merged.map((p) => p.event.id), unorderedEquals([1, 2, 3]));
      // Your own event never shows as somebody else's live lamp.
      expect(merged.firstWhere((p) => p.event.id == 1).kind, PinKind.next);
      expect(PinKind.next.mine, isTrue);
      expect(PinKind.liveElsewhere.mine, isFalse);
      expect(PinKind.liveElsewhere.lit, isTrue);
    });

    test('the selected pin always leads its cluster', () {
      final pins = MapPin.season(events, next: next);
      final clusters = clusterPins(pins, 30, selectedId: 2);
      expect(clusters.firstWhere((c) => c.count == 2).lead.event.id, 2);
    });

    test('upcoming leads by date, past by recency', () {
      final a = MapPin(_event(10, 0, 0, start: DateTime(2099, 5, 1)), (
        x: 0,
        y: 0,
      ), PinKind.upcoming);
      final b = MapPin(_event(11, 0, 0, start: DateTime(2099, 1, 1)), (
        x: 0,
        y: 0,
      ), PinKind.upcoming);
      final c = MapPin(_event(12, 0, 0, start: DateTime(2000, 1, 1)), (
        x: 0,
        y: 0,
      ), PinKind.past);
      final d = MapPin(_event(13, 0, 0, start: DateTime(2001, 1, 1)), (
        x: 0,
        y: 0,
      ), PinKind.past);
      expect(([a, b, c, d]..sort(comparePinPriority)).map((p) => p.event.id), [
        11,
        10,
        13,
        12,
      ]);
    });
  });
}
