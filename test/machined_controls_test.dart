import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/theme/colors.dart';
import 'package:vex_vortex/ui/theme/machined.dart';
import 'package:vex_vortex/ui/widgets/common.dart';
import 'package:vex_vortex/ui/widgets/machined_controls.dart';

Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.dark(),
    home: Scaffold(body: Center(child: child)),
  ),
);

/// The key's surface inside a button.
MachinedDecoration keyOf(WidgetTester tester, Finder button) => tester
    .widgetList<DecoratedBox>(
      find.descendant(of: button, matching: find.byType(DecoratedBox)),
    )
    .map((b) => b.decoration)
    .whereType<MachinedDecoration>()
    .single;

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}

void main() {
  group('keys', () {
    for (final (name, build) in <(String, Widget Function(VoidCallback?))>[
      ('filled', (f) => FilledButton(onPressed: f, child: const Text('Go'))),
      (
        'outlined',
        (f) => OutlinedButton(onPressed: f, child: const Text('Go')),
      ),
    ]) {
      testWidgets('$name: same size pressed, label travels down and back', (
        tester,
      ) async {
        await pump(tester, build(() {}));
        final button = find.byWidgetPredicate((w) => w is ButtonStyleButton);
        final size = tester.getSize(button);
        final rest = tester.getTopLeft(find.text('Go'));

        final finger = await tester.startGesture(tester.getCenter(button));
        await tester.pumpAndSettle();
        expect(tester.getSize(button), size);
        expect(tester.getTopLeft(find.text('Go')).dy, rest.dy + 2);
        expect(keyOf(tester, button).sink, 2);

        await finger.up();
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.text('Go')), rest);
        expect(keyOf(tester, button).sink, 0);
      });

      testWidgets('$name: disabled has no wall and ignores taps', (
        tester,
      ) async {
        await pump(tester, build(null));
        final button = find.byWidgetPredicate((w) => w is ButtonStyleButton);
        final rest = tester.getTopLeft(find.text('Go'));
        final finger = await tester.startGesture(tester.getCenter(button));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.text('Go')), rest);
        final key = keyOf(tester, button);
        expect((key.wall, key.shadow, key.sink), (0, 0, 0));
        await finger.up();
      });
    }

    testWidgets('a drag that starts on a key releases it', (tester) async {
      await pump(
        tester,
        FilledButton(onPressed: () {}, child: const Text('Go')),
      );
      final button = find.byType(FilledButton);
      final finger = await tester.startGesture(tester.getCenter(button));
      await finger.moveBy(const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(keyOf(tester, button).sink, 0);
      await finger.up();
    });

    testWidgets('a call site keeps its padding and can repaint the face', (
      tester,
    ) async {
      await pump(
        tester,
        FilledButton(
          onPressed: () {},
          style: FilledButton.styleFrom(
            backgroundColor: VortexColors.infoBlue,
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: const Text('Go'),
        ),
      );
      expect(
        keyOf(tester, find.byType(FilledButton)).fill,
        VortexColors.infoBlue,
      );
    });
  });

  group('switch', () {
    late bool value;

    Future<void> pumpSwitch(WidgetTester tester, {bool start = false}) {
      value = start;
      return pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => MachinedSwitch(
            value: value,
            semanticLabel: 'Alerts',
            onChanged: (v) => setState(() => value = v),
          ),
        ),
      );
    }

    testWidgets('tap, Space, Enter', (tester) async {
      await pumpSwitch(tester);
      expect(tester.getSize(find.byType(MachinedSwitch)), const Size(46, 44));
      await tester.tap(find.byType(MachinedSwitch));
      await tester.pumpAndSettle();
      expect(value, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(value, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(value, isTrue);
    });

    testWidgets('drag and flick', (tester) async {
      await pumpSwitch(tester);
      final at = find.byType(MachinedSwitch);
      await tester.drag(at, const Offset(30, 0));
      await tester.pumpAndSettle();
      expect(value, isTrue);
      await tester.fling(at, const Offset(-10, 0), 800);
      await tester.pumpAndSettle();
      expect(value, isFalse);
      // Pulled across and most of the way back: it springs home.
      final finger = await tester.startGesture(tester.getCenter(at));
      await finger.moveBy(
        const Offset(30, 0),
        timeStamp: const Duration(seconds: 1),
      );
      await finger.moveBy(
        const Offset(-26, 0),
        timeStamp: const Duration(seconds: 2),
      );
      await finger.up(timeStamp: const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(value, isFalse);
    });

    testWidgets('announced as a toggled button', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpSwitch(tester, start: true);
      expect(
        tester.getSemantics(find.byType(MachinedSwitch)),
        isSemantics(
          label: 'Alerts',
          isButton: true,
          hasToggledState: true,
          isToggled: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('disabled ignores tap and drag', (tester) async {
      await pump(tester, const MachinedSwitch(value: false, onChanged: null));
      await tester.tap(find.byType(MachinedSwitch));
      await tester.drag(find.byType(MachinedSwitch), const Offset(30, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('tile: whole row toggles once, merged semantics', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      var on = false;
      var calls = 0;
      await pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => MachinedSwitchTile(
            value: on,
            dense: true,
            onChanged: (v) => setState(() {
              calls++;
              on = v;
            }),
            title: const Text('Awards'),
          ),
        ),
      );
      await tester.tap(find.text('Awards'));
      await tester.pumpAndSettle();
      expect((on, calls), (true, 1));
      await tester.tap(find.byType(MachinedSwitch));
      await tester.pumpAndSettle();
      expect((on, calls), (false, 2));
      expect(
        tester.getSemantics(find.text('Awards')),
        isSemantics(
          label: 'Awards',
          hasToggledState: true,
          isToggled: false,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('checkbox tile toggles from the row and the box', (
      tester,
    ) async {
      var on = false;
      await pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => MachinedCheckboxTile(
            value: on,
            dense: true,
            onChanged: (v) => setState(() => on = v),
            title: const Text('Next match'),
          ),
        ),
      );
      await tester.tap(find.text('Next match'));
      await tester.pumpAndSettle();
      expect(on, isTrue);
      await tester.tap(find.byType(MachinedCheckbox));
      await tester.pumpAndSettle();
      expect(on, isFalse);
    });
  });

  group('gauge', () {
    for (final (value, percent) in [
      (double.nan, '0'),
      (0.0, '0'),
      (0.01, '1'),
      (1.0, '100'),
      (7.0, '100'),
    ]) {
      testWidgets('$value reads as $percent', (tester) async {
        final handle = tester.ensureSemantics();
        await pump(
          tester,
          SizedBox(
            width: 100,
            child: Gauge(value: value, height: 4, fill: Colors.white),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(Gauge)), const Size(100, 4));
        expect(tester.getSemantics(find.byType(Gauge)).value, percent);
        handle.dispose();
      });
    }

    testWidgets('empty draws only the groove; a sliver is still a nub', (
      tester,
    ) async {
      Widget gauge(double v) => SizedBox(
        width: 102,
        child: Gauge(value: v, height: 6, fill: Colors.white),
      );
      final painted = find.descendant(
        of: find.byType(Gauge),
        matching: find.byType(CustomPaint),
      );
      final groove = RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 102, 6),
        const Radius.circular(3),
      );

      await pump(tester, gauge(0));
      expect(
        painted,
        paints
          ..rrect()
          ..rrect(rrect: groove),
      );
      expect(
        painted,
        isNot(
          paints
            ..rrect()
            ..rrect()
            ..rrect(),
        ),
      );

      await pump(tester, gauge(0.001));
      expect(
        painted,
        paints
          ..rrect()
          ..rrect()
          ..rrect(
            rrect: RRect.fromRectAndRadius(
              const Rect.fromLTWH(1, 1, 6, 4),
              const Radius.circular(2),
            ),
          ),
      );
    });
  });

  testWidgets('chips: selecting moves no chip', (tester) async {
    var chosen = 0;
    await pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              TapTarget(
                onTap: () => setState(() => chosen = i),
                child: ChipKey(selected: chosen == i, child: Text('C$i')),
              ),
          ],
        ),
      ),
    );
    List<Rect> rects() => [
      for (var i = 0; i < 3; i++) tester.getRect(find.byType(ChipKey).at(i)),
    ];
    final before = rects();
    final textTop = tester.getTopLeft(find.text('C1')).dy;
    await tester.tap(find.text('C1'));
    await tester.pump(const Duration(milliseconds: 35));
    expect(rects(), before);
    await tester.pumpAndSettle();
    expect(rects(), before);
    // Pushed in: the label went down with the face.
    expect(tester.getTopLeft(find.text('C1')).dy, textTop + 2);
  });

  test('inks read on the new faces', () {
    final theme = AppTheme.dark();
    final field = theme.inputDecorationTheme.fillColor!;
    expect(
      contrast(GlassPalette.dark.textSecondary, field),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      contrast(
        GlassPalette.light.textSecondary,
        AppTheme.light().inputDecorationTheme.fillColor!,
      ),
      greaterThanOrEqualTo(4.5),
    );
    // White on the enamel key, lightened by hover.
    expect(
      contrast(VortexColors.white, BoardLight.lift(VortexColors.vexRed, .06)),
      greaterThanOrEqualTo(4.5),
    );
    // The "on" slot against the panel.
    expect(
      contrast(theme.colorScheme.primary, GlassPalette.dark.fill),
      greaterThanOrEqualTo(3),
    );
  });
}
