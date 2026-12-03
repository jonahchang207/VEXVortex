// "Reduce Motion" freezes the river. On the web, Flutter maps the browser's
// `prefers-reduced-motion: reduce` onto MediaQuery.disableAnimations (engine:
// platform_dispatcher.dart `_updateReducedMotion`), so this is the switch the
// website honours too.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/dot_mesh_background.dart';

Widget _app({required bool reduceMotion, Widget? child}) => MaterialApp(
      theme: AppTheme.dark(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
          child: DotMeshBackground(child: child ?? const SizedBox.expand()),
        ),
      ),
    );

void main() {
  testWidgets('currents keep flowing normally', (tester) async {
    await tester.pumpWidget(_app(reduceMotion: false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue,
        reason: 'the river ticks every frame');
  });

  testWidgets('reduced motion: no ticking at all', (tester) async {
    await tester.pumpWidget(_app(reduceMotion: true));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isFalse,
        reason: 'a frozen river schedules no frames');
  });

  testWidgets('a nested backdrop steps aside (one river, one ticker)',
      (tester) async {
    await tester.pumpWidget(_app(
      reduceMotion: true,
      child: const DotMeshBackground(child: Text('pane')),
    ));
    expect(find.byType(CustomPaint), findsWidgets);
    // Two DotMeshBackgrounds in the tree, but only the outer one paints.
    final painters = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .where((p) => p.painter.runtimeType.toString() == '_CurrentsPainter');
    expect(painters, hasLength(1));
    expect(find.text('pane'), findsOneWidget);
  });
}
