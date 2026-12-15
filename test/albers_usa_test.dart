import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/utils/albers_usa.dart';

void main() {
  // Expected values are d3-geo 3.1.1's own output for
  // geoAlbersUsa().scale(1300).translate([487.5, 305]) (Puerto Rico from
  // d3-composite-projections 1.4.0's geoAlbersUsaTerritories at the same
  // scale/translate). If these drift, pins stop landing on the bundled
  // outline, which was projected with the same parameters.
  const cases = <String, (double, double, double, double)>{
    //            lat        lon        x         y
    'Dallas': (32.7767, -96.797, 482.9086, 440.5339),
    'St. Louis': (38.627, -90.1994, 599.784, 303.5994),
    'Seattle': (47.6062, -122.3321, 97.625, 46.3187),
    'Miami': (25.7617, -80.1918, 822.7383, 572.5408),
    'Portland, ME': (43.6591, -70.2553, 913.6566, 135.0018),
    'San Diego': (32.7157, -117.1611, 99.7437, 397.4679),
    'Anchorage (inset)': (61.2181, -149.9003, 112.2774, 544.2779),
    'Honolulu (inset)': (21.3069, -157.8583, 266.9599, 549.1904),
    'San Juan (inset)': (18.4655, -66.1057, 940.2235, 585.6416),
  };

  for (final MapEntry(key: name, value: (lat, lon, x, y)) in cases.entries) {
    test('$name matches d3', () {
      final p = AlbersUsa.project(lat, lon);
      expect(p, isNotNull);
      expect(p!.x, closeTo(x, 1e-3));
      expect(p.y, closeTo(y, 1e-3));
    });
  }

  test('points outside every region project to nothing', () {
    expect(AlbersUsa.project(51.5072, -0.1276), isNull); // London
    expect(AlbersUsa.project(31.2304, 121.4737), isNull); // Shanghai
  });

  test('state outlines use their inset regardless of clip box', () {
    // Attu Island, the far end of the Aleutians, sits west of Alaska's clip
    // box. The outline must still be drawn with the Alaska projection.
    final attu = AlbersUsa.projectForState('02', 52.9, 172.9);
    final anchorage = AlbersUsa.project(61.2181, -149.9003)!;
    expect(attu.y, greaterThan(anchorage.y)); // south-west of Anchorage
    expect(attu.x, lessThan(anchorage.x));
  });
}
