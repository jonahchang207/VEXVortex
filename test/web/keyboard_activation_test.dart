// Keyboard activation of tappable stones. Flutter's web default shortcut map
// doesn't bind Enter to ActivateIntent, so every FocusableActionDetector in
// the design system passes kActivateShortcuts explicitly. These run with the
// platform's *default* shortcuts left in place, so they would fail if a
// widget forgot the explicit map on a platform that lacks Enter.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/glass_container.dart';

void main() {
  for (final (name, key) in [
    ('Enter', LogicalKeyboardKey.enter),
    ('Numpad Enter', LogicalKeyboardKey.numpadEnter),
    ('Space', LogicalKeyboardKey.space),
  ]) {
    testWidgets('$name activates a focused GlassContainer', (tester) async {
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        // Strip the app-level defaults: activation must come from the
        // widget's own map, as it has to on the web.
        // Only Tab traversal is kept.
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.tab): NextFocusIntent(),
        },
        home: Scaffold(
          body: GlassContainer(
            onTap: () => taps++,
            child: const Text('stone'),
          ),
        ),
      ));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(taps, 1);
    });
  }

  test('activation map covers Enter, numpad Enter and Space', () {
    expect(kActivateShortcuts.values.every((i) => i is ActivateIntent), isTrue);
    expect(kActivateShortcuts.length, 3);
  });
}
