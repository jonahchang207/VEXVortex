import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Session;
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/auth_provider.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/providers/leaderboard_providers.dart';
import 'package:vex_vortex/services/data_sync_service.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/ui/screens/tournament_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/detail_band.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

import 'tournament_fixtures.dart';

/// Pumps the live board over a started session on the synthetic division.
Future<Rig> pumpBoard(
  WidgetTester tester, {
  required Size size,
  bool reduceMotion = false,
  bool failFirst = false,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);

  final rig = Rig();
  final d = syntheticDivision();
  rig.api.matches = d.matches;
  rig.api.rankings = d.rankings;
  rig.api.skills = d.skills;
  rig.now = base.add(const Duration(minutes: 40 * 6 + 12));
  if (failFirst) rig.api.failWith = Exception('server down');
  await rig.service.start(event: event(), team: me, settings: quietSettings);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();

  await tester.pumpWidget(ProviderScope(
    overrides: [
      tournamentModeServiceProvider.overrideWithValue(rig.service),
      // Signed out, notes on the device: the match brief reads scouting.
      sharedPreferencesProvider.overrideWithValue(prefs),
      authStateProvider.overrideWith((ref) => Stream<Session?>.value(null)),
      signedInProvider.overrideWithValue(false),
      myTeamProvider.overrideWith((ref) async => const SyncResult<Team>(me)),
      eventPriorsProvider.overrideWith((ref, id) async =>
          (const <int, TrueSkillRating>{}, const <int, int>{})),
      engineParamsProvider.overrideWith((ref) => EngineParams.defaults),
      learnedNetProvider.overrideWith((ref) => MatchNet.baseline()),
      teamNamesProvider
          .overrideWith((ref, key) async => const <int, String>{}),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: TournamentScreen(event: event()),
        ),
      ),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return rig;
}

/// Unmount (cancels the board's tick timers) and let entrance delays drain.
Future<void> unmount(WidgetTester tester, Rig rig) async {
  await rig.service.stop();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  testWidgets('phone: the board in priority order, no overflow',
      (tester) async {
    final rig = await pumpBoard(tester, size: const Size(390, 844));
    expect(tester.takeException(), isNull);
    expect(find.text('NEXT MATCH'), findsOneWidget);
    expect(find.text('MATCH BRIEF · Q41'), findsOneWidget);
    expect(find.text('PARTNER'), findsOneWidget);
    expect(find.textContaining('RUNNING +12 MIN'), findsOneWidget);
    expect(find.text('MY MATCHES'), findsOneWidget);

    final top = tester.getTopLeft(find.text('NEXT MATCH')).dy;
    final brief = tester.getTopLeft(find.text('MATCH BRIEF · Q41')).dy;
    final mine = tester.getTopLeft(find.text('MY MATCHES')).dy;
    expect(top < brief && brief < mine, isTrue);

    // The rest of the board is further down the same scroll.
    await tester.drag(find.byType(NestedScrollView), const Offset(0, -900));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.text('PROJECTED FINISH'), findsOneWidget);

    // Past my panels, the event's boards: tabs pinned, rankings below.
    await tester.drag(find.byType(NestedScrollView), const Offset(0, -3000));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.text('RANKS'), findsOneWidget);
    expect(find.text('MATCHES'), findsOneWidget);
    await unmount(tester, rig);
  });

  testWidgets('desktop: two columns, boards beside my panels',
      (tester) async {
    final rig = await pumpBoard(tester, size: const Size(1440, 900));
    expect(tester.takeException(), isNull);
    final panel = tester.getTopLeft(find.text('NEXT MATCH'));
    final tabs = tester.getTopLeft(find.text('RANKS'));
    expect(tabs.dx, greaterThan(panel.dx + 300));
    expect(find.text('ALLIANCE SELECTION OUTLOOK'), findsOneWidget);
    expect(find.text('PICKS BOARD'), findsOneWidget);
    await unmount(tester, rig);
  });

  testWidgets('desktop: one band, no app bar; refresh and stop in it',
      (tester) async {
    final rig = await pumpBoard(tester, size: const Size(1210, 756));
    expect(tester.takeException(), isNull);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byTooltip('Refresh now'), findsOneWidget);
    expect(find.byTooltip('Exit tournament mode'), findsOneWidget);
    // The boards' tabs sit at the very top, level with the band.
    expect(tester.getTopLeft(find.byType(TabBar)).dy, lessThan(8));
    expect(tester.getSize(find.byType(TabBar)).height, DetailBand.height);
    await unmount(tester, rig);
  });

  testWidgets('phone keeps its app bar with the same two actions',
      (tester) async {
    final rig = await pumpBoard(tester, size: const Size(390, 844));
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byTooltip('Refresh now'), findsOneWidget);
    expect(find.byTooltip('Exit tournament mode'), findsOneWidget);
    await unmount(tester, rig);
  });

  testWidgets('a failed first refresh shows Retry, which recovers (D5)',
      (tester) async {
    final rig =
        await pumpBoard(tester, size: const Size(390, 844), failFirst: true);
    expect(find.text('Couldn\'t load live data for this event.'),
        findsOneWidget);
    expect(find.text('NEXT MATCH'), findsNothing);

    rig.api.failWith = null;
    await tester.tap(find.text('TRY AGAIN'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('NEXT MATCH'), findsOneWidget);
    await unmount(tester, rig);
  });

  testWidgets('Reduce Motion: nothing moves once built', (tester) async {
    final rig = await pumpBoard(tester,
        size: const Size(390, 844), reduceMotion: true);
    expect(tester.takeException(), isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);

    // A routine refresh with nothing new schedules no motion either.
    await rig.service.refreshNow();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await unmount(tester, rig);
  });
}
