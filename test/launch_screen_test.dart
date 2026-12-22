import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/screens/launch_screen.dart';

void main() {
  const app = MaterialApp(home: Text('the app'));

  testWidgets('shows the loading screen until the app is ready, then leaves',
      (tester) async {
    final ready = Completer<Widget>();
    await tester.pumpWidget(LaunchGate(app: ready.future));
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(LaunchScreen), findsOneWidget);
    expect(find.text('the app'), findsNothing);

    ready.complete(app);
    await tester.pumpAndSettle();
    expect(find.text('the app'), findsOneWidget);
    expect(find.byType(LaunchScreen), findsNothing);
  });

  testWidgets('says so when the app cannot start', (tester) async {
    final ready = Completer<Widget>();
    await tester.pumpWidget(LaunchGate(app: ready.future));
    ready.completeError(StateError('no storage'));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isStateError);
    expect(find.textContaining("couldn't start"), findsOneWidget);
  });

  testWidgets('holds still with Reduce Motion', (tester) async {
    await tester.pumpWidget(const MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: Directionality(
          textDirection: TextDirection.ltr, child: LaunchScreen()),
    ));
    expect(tester.hasRunningAnimations, isFalse);
  });

  test('the iOS launch screen is the same picture on the same black', () {
    const set = 'ios/Runner/Assets.xcassets/LaunchMark.imageset';
    for (final (ios, flutter) in [
      ('LaunchMark.png', 'launch_mark.png'),
      ('LaunchMark@2x.png', '2.0x/launch_mark.png'),
      ('LaunchMark@3x.png', '3.0x/launch_mark.png'),
    ]) {
      expect(File('$set/$ios').readAsBytesSync(),
          File('assets/branding/$flutter').readAsBytesSync());
    }
    final storyboard = File('ios/Runner/Base.lproj/LaunchScreen.storyboard')
        .readAsStringSync();
    expect(storyboard, contains('image="LaunchMark"'));
    expect(storyboard, isNot(contains('systemBackgroundColor')));
  });
}
