import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/widgets/flap.dart';

Widget _host(Widget child, {bool reduceMotion = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  testWidgets('on open the flaps spin up and land on the text', (tester) async {
    await tester.pumpWidget(_host(const FlapText('Q11')));
    // First frame: the board is still blank, the drum hasn't turned yet.
    expect(find.text('Q'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Q'), findsOneWidget);
    expect(find.text('1'), findsNWidgets(2));
  });

  testWidgets('once settled the hinge line fades away', (tester) async {
    await tester.pumpWidget(_host(const FlapText('7')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(Opacity), findsOneWidget); // hinge while spinning
    await tester.pumpAndSettle();
    expect(find.byType(Opacity), findsNothing); // gone once it lands
  });

  testWidgets('Reduce Motion shows the text at once, no hinge',
      (tester) async {
    await tester
        .pumpWidget(_host(const FlapText('Q11'), reduceMotion: true));
    expect(find.text('Q'), findsOneWidget);
    expect(find.byType(Opacity), findsNothing);
  });

  testWidgets('a changed value flips to the new character', (tester) async {
    await tester.pumpWidget(_host(const FlapText('12')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(const FlapText('13')));
    await tester.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsNothing);
    expect(find.byType(Opacity), findsNothing);
  });
}
