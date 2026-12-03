import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/widgets/board_motion.dart';

Widget _host(Widget child, {bool reduceMotion = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: child),
      ),
    );

/// A drop's hinge transform that is actually rotated (at rest the drop
/// keeps an identity transform, so the row is never remounted).
Finder _hinged() => find.byWidgetPredicate((w) =>
    w is Transform &&
    w.alignment == Alignment.topCenter &&
    w.transform != Matrix4.identity());

void main() {
  testWidgets('a row falls open on its hinge, then sits flat', (tester) async {
    await tester.pumpWidget(
        _host(const FlapDrop(index: 0, child: Text('row'))));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_hinged(), findsOneWidget); // mid-swing
    await tester.pumpAndSettle();
    expect(_hinged(), findsNothing); // settled: no transform left behind
    expect(find.text('row'), findsOneWidget);
  });

  testWidgets('nested drops move once', (tester) async {
    await tester.pumpWidget(_host(const FlapDrop(
        index: 0, child: FlapDrop(index: 3, child: Text('card')))));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_hinged(), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('Reduce Motion: no swing at all', (tester) async {
    await tester.pumpWidget(_host(
        const FlapDrop(index: 0, child: Text('row')),
        reduceMotion: true));
    expect(_hinged(), findsNothing);
    expect(find.text('row'), findsOneWidget);
  });

  testWidgets('a stat rolls up and lands on its value', (tester) async {
    await tester.pumpWidget(_host(const BoardStat('66.7%')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('66.7%'), findsNothing); // still rolling
    await tester.pumpAndSettle();
    expect(find.text('66.7%'), findsOneWidget);
  });

  testWidgets('Reduce Motion: the stat is simply there', (tester) async {
    await tester.pumpWidget(
        _host(const BoardStat('13 / 23'), reduceMotion: true));
    expect(find.text('13 / 23'), findsOneWidget);
  });
}
