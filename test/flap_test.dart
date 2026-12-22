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

  testWidgets('mid-flip shows both the old and the new character',
      (tester) async {
    await tester.pumpWidget(_host(const FlapText('1')));
    await tester.pumpAndSettle();
    // Settled: one Text per cell, nothing left over from the leaves.
    expect(find.byType(Text), findsOneWidget);
    await tester.pumpWidget(_host(const FlapText('2')));
    await tester.pump(); // the first cell's (zero) cascade delay
    await tester.pump(const Duration(milliseconds: 1)); // the flip starts
    await tester.pump(const Duration(milliseconds: 110));
    expect(find.text('1'), findsWidgets);
    expect(find.text('2'), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('cells and lamps keep their layout size', (tester) async {
    await tester.pumpWidget(_host(const FlapText('12', size: 20)));
    final board = tester.getSize(find.byType(FlapText));
    expect(board.width, moreOrLessEquals(20 * (0.86 * 2 + 0.12)));
    expect(board.height, moreOrLessEquals(20 * 1.36));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(const Lamp(size: 10)));
    expect(tester.getSize(find.byType(Lamp)), const Size.square(10));
  });
}
