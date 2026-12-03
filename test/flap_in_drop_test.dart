import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/widgets/board_motion.dart';
import 'package:vex_vortex/ui/widgets/flap.dart';

void main() {
  testWidgets('flaps inside a dropping row still land on their text',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: FlapDrop(index: 2, child: FlapText('17', minCells: 2)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
  });
}
