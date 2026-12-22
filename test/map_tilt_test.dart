import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/map_tilt.dart';
import 'package:vex_vortex/ui/widgets/us_map.dart';
import 'package:vex_vortex/utils/albers_usa.dart';

void main() {
  group('MapTilt', () {
    final tilt = MapTilt()
      ..place(pivot: const Offset(195, 300), distance: 1266);

    test('screen and flat undo each other, and match the painted matrix', () {
      for (final p in const [Offset(0, 0), Offset(390, 844), Offset(80, 500)]) {
        final there = tilt.toScreen(p);
        expect((tilt.toFlat(there) - p).distance, lessThan(0.01));
        final painted = MatrixUtils.transformPoint(tilt.matrix, p);
        expect((painted - there).distance, lessThan(0.01));
      }
    });

    test('further north is smaller', () {
      expect(tilt.scaleAt(const Offset(195, 300)), 1);
      expect(tilt.scaleAt(const Offset(195, 0)), lessThan(1));
      expect(tilt.scaleAt(const Offset(195, 600)), greaterThan(1));
    });

    test('flat when seen from above', () {
      final above = MapTilt()
        ..place(pivot: const Offset(195, 300), distance: 1266)
        ..amount = 0;
      expect(above.toScreen(const Offset(10, 20)), const Offset(10, 20));
    });

    test('a fit fills the window it was given and stays inside it', () {
      const window = Rect.fromLTRB(12, 120, 378, 560);
      for (final shape in const [Size(975, 610), Size(100, 400)]) {
        final r = tilt.fit(shape, window);
        expect(r.width / r.height, closeTo(shape.aspectRatio, 0.01));
        final corners = [
          r.topLeft, r.topRight, r.bottomLeft, r.bottomRight, //
        ].map(tilt.toScreen).toList();
        for (final c in corners) {
          expect(window.inflate(0.5).contains(c), isTrue, reason: '$c');
        }
        final wide = corners[3].dx - corners[2].dx;
        final tall = corners[2].dy - corners[0].dy;
        expect(
          wide > window.width - 1 || tall > window.height - 1,
          isTrue,
          reason: 'touches an edge',
        );
        expect(
          (corners[0].dy + corners[2].dy) / 2,
          closeTo(window.center.dy, 1),
        );
      }
    });
  });

  group('the laid-back map', () {
    final shape = UsMapShape.fromJson(
      jsonDecode(File('assets/map/us_states.json').readAsStringSync()),
    );
    const size = Size(390, 600);

    MapPin pin(int id, double lat, double lon) => MapPin(
      VexEvent(
        id: id,
        sku: '$id',
        name: 'Event $id',
        start: DateTime(2099, 3, 14),
        season: const IdInfo(id: 1, name: ''),
        program: const IdInfo(id: 1, name: ''),
        location: Location(
          coordinates: Coordinates(lat: lat, lon: lon),
        ),
      ),
      AlbersUsa.project(lat, lon)!,
      PinKind.upcoming,
    );

    Future<void> show(
      WidgetTester tester, {
      List<MapPin> pins = const [],
      ValueChanged<UsState?>? onState,
      String? state,
      EdgeInsets covered = EdgeInsets.zero,
      ValueChanged<MapSelection?>? onSelect,
    }) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [usMapShapeProvider.overrideWith((ref) => shape)],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: MediaQuery(
              data: const MediaQueryData(size: size, disableAnimations: true),
              child: Scaffold(
                body: UsMap(
                  pins: pins,
                  onSelect: onSelect ?? (_) {},
                  onStateTap: onState ?? (_) {},
                  selectedStateId: state,
                  overlayPadding: covered,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    dynamic state(WidgetTester tester) => tester.state(find.byType(UsMap));

    TransformationController camera(WidgetTester tester) => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;

    /// Where a place shows, by its fraction of the fitted land.
    Offset at(WidgetTester tester, double lat, double lon) {
      final tilt = state(tester).tilt as MapTilt;
      final land = tilt.fit(
        const Size(AlbersUsa.width, AlbersUsa.height),
        Rect.fromLTWH(12, 36, size.width - 24, size.height - 56),
      );
      final p = AlbersUsa.project(lat, lon)!;
      final k = land.width / AlbersUsa.width;
      final flat = land.topLeft + Offset(p.x * k, p.y * k);
      return tilt.toScreen(
        MatrixUtils.transformPoint(camera(tester).value, flat),
      );
    }

    testWidgets('a tap picks the state drawn under the finger', (tester) async {
      UsState? picked;
      await show(tester, onState: (s) => picked = s);
      for (final (lat, lon, name) in [
        (39.0, -105.5, 'Colorado'),
        (47.3, -120.0, 'Washington'),
        (31.0, -99.0, 'Texas'),
      ]) {
        await tester.tapAt(at(tester, lat, lon));
        await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 20));
        expect(picked?.name, name);
      }
    });

    testWidgets('a picked state comes out from behind the sheet', (
      tester,
    ) async {
      for (final name in ['Texas', 'Alaska', 'Florida', 'Maine', 'Colorado']) {
        final s = shape.stateNamed(name)!;
        const open = EdgeInsets.only(top: 60, bottom: 200);
        const sheet = EdgeInsets.only(top: 60, bottom: 330);
        await show(tester, covered: open);
        await show(tester, state: s.id, covered: sheet);
        final render = tester.renderObject<RenderBox>(
          find.descendant(
            of: find.byType(InteractiveViewer),
            matching: find.byType(CustomPaint),
          ),
        );
        final tilt = (state(tester).tilt as MapTilt);
        // The land was fitted for the sheet's resting height.
        final land = tilt.fit(
          const Size(AlbersUsa.width, AlbersUsa.height),
          Rect.fromLTWH(12, 96, size.width - 24, size.height - 316),
        );
        final k = land.width / AlbersUsa.width;
        final middle = render.localToGlobal(land.topLeft + s.bounds.center * k);
        expect(
          Rect.fromLTRB(0, 60, size.width, size.height - 330).contains(middle),
          isTrue,
          reason: '$name at $middle',
        );
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a waypoint takes the tap at its head', (tester) async {
      MapSelection? selected;
      await show(
        tester,
        pins: [pin(1, 39.0, -105.5), pin(2, 33.0, -84.0)],
        onSelect: (s) => selected = s,
      );
      camera(tester).value = Matrix4.identity();
      await tester.pump();
      await tester.tapAt(at(tester, 33.0, -84.0) - const Offset(0, 28));
      await tester.pump(const Duration(milliseconds: 400));
      expect(selected?.event.id, 2);
    });

    testWidgets('a drag keeps the land under the finger', (tester) async {
      await show(tester);
      camera(tester).value = Matrix4.identity()
        ..translateByDouble(-size.width, -size.height, 0, 1)
        ..scaleByDouble(3, 3, 1, 1);
      await tester.pump();
      final before = at(tester, 39.0, -98.0);
      final finger = await tester.startGesture(before);
      // Past the slop first; the pan proper starts from there.
      await finger.moveBy(const Offset(0, 40));
      await tester.pump();
      final start = at(tester, 39.0, -98.0);
      await finger.moveBy(const Offset(30, 50));
      await tester.pump();
      final moved = at(tester, 39.0, -98.0) - start;
      expect(moved.dx, closeTo(30, 4));
      expect(moved.dy, closeTo(50, 5));
      await finger.up();
      await tester.pumpAndSettle();
    });
  });
}
