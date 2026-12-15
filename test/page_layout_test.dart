import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Session;
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/auth_provider.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/providers/desktop_providers.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/providers/leaderboard_providers.dart';
import 'package:vex_vortex/providers/search_provider.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/data_sync_service.dart';
import 'package:vex_vortex/services/season_records.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/ui/navigation/app_routes.dart';
import 'package:vex_vortex/ui/screens/leaderboards_screen.dart';
import 'package:vex_vortex/ui/screens/search_screen.dart';
import 'package:vex_vortex/ui/screens/settings_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/board_tabs.dart';
import 'package:vex_vortex/ui/widgets/common.dart';
import 'package:vex_vortex/ui/widgets/dashboard_cards.dart';

/// Pumps [screen] in a window of [size] with the providers a signed-out
/// visitor on the web would have, and returns once it has settled.
Future<void> _pump(WidgetTester tester, Widget screen, Size size,
    {List<Override> extra = const []}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.binding.setSurfaceSize(size);
  tester.view.devicePixelRatio = 1;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      supabaseServiceProvider
          .overrideWithValue(SupabaseService(enabled: false)),
      authStateProvider.overrideWith((ref) => Stream<Session?>.value(null)),
      signedInProvider.overrideWithValue(false),
      apiKeyRotatorProvider.overrideWithValue(ApiKeyRotator()),
      myTeamProvider
          .overrideWith((ref) async => null),
      ...extra,
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(body: screen),
    ),
  ));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('Settings', () {
    testWidgets('two columns at 1210 px, top-aligned, no overflow',
        (tester) async {
      await _pump(tester, const SettingsScreen(), const Size(1210, 756));
      expect(tester.takeException(), isNull);
      final account = tester.getTopLeft(find.text('ACCOUNT').first);
      final notifications =
          tester.getTopLeft(find.text('NOTIFICATIONS').first);
      // Same row of the page, different columns.
      expect((account.dy - notifications.dy).abs(), lessThan(1));
      expect(notifications.dx, greaterThan(account.dx + 400));
      // The Scouting group sits under My Team, in the left column.
      final scouting = tester.getTopLeft(find.text('SCOUTING GROUP').first);
      expect(scouting.dx, account.dx);
    });

    testWidgets('one column at 390 px, today\'s order, no overflow',
        (tester) async {
      await _pump(tester, const SettingsScreen(), const Size(390, 844));
      expect(tester.takeException(), isNull);
      final account = tester.getTopLeft(find.text('ACCOUNT').first);
      final team = tester.getTopLeft(find.text('MY TEAM').first);
      expect(team.dx, account.dx);
      expect(team.dy, greaterThan(account.dy));
    });
  });

  group('Ranks controls', () {
    final overrides = <Override>[
      skillsLeaderboardProvider.overrideWith(
          (ref) async => const SyncResult<List<SkillsStanding>>([])),
      trueSkillLeaderboardProvider
          .overrideWith((ref) async => const TrueSkillBoard()),
      leaderboardScopeChoicesProvider.overrideWith((ref) => <VexEvent>[]),
    ];

    testWidgets('search and scope share one 48 px row at 1210 px',
        (tester) async {
      await _pump(
          tester, const LeaderboardsScreen(), const Size(1210, 756),
          extra: overrides);
      expect(tester.takeException(), isNull);
      expect(find.byType(BoardTabBar), findsOneWidget);
      final search = tester.getRect(find.byType(TextField));
      final scope = tester.getRect(find.byType(DropdownButton<VexEvent?>));
      expect((search.center.dy - scope.center.dy).abs(), lessThan(1));
      expect(search.height, 48);
      expect(scope.left, greaterThan(search.right));
      // 2 : 3 split.
      expect(scope.width, greaterThan(search.width));
    });

    testWidgets('TrueSkill tab: search takes the whole row', (tester) async {
      await _pump(
          tester, const LeaderboardsScreen(urlBoard: RanksBoard.trueSkill),
          const Size(1210, 756),
          extra: overrides);
      expect(tester.takeException(), isNull);
      expect(find.byType(DropdownButton<VexEvent?>), findsNothing);
      expect(tester.getRect(find.byType(TextField)).width, greaterThan(900));
    });

    testWidgets('stacked at 390 px', (tester) async {
      await _pump(tester, const LeaderboardsScreen(), const Size(390, 844),
          extra: overrides);
      expect(tester.takeException(), isNull);
      final search = tester.getRect(find.byType(TextField));
      final scope = tester.getRect(find.byType(DropdownButton<VexEvent?>));
      expect(scope.top, greaterThan(search.bottom));
    });

    testWidgets('three tabs; Skills runs is the default', (tester) async {
      await _pump(
        tester,
        const LeaderboardsScreen(),
        const Size(1210, 756),
        extra: overrides,
      );
      final labels = tester
          .widget<BoardTabBar>(find.byType(BoardTabBar))
          .labels;
      expect(labels, ['Skills runs', 'TrueSkill', 'Season']);
      expect(find.byType(DropdownButton<VexEvent?>), findsOneWidget);
    });
  });

  group('Ranks Season tab', () {
    // Test text is the 1 em-wide Ahem box unless real fonts are loaded; the
    // cards' headline row only fits a phone with Barlow's real metrics.
    setUpAll(() async {
      for (final family in ['Barlow', 'BarlowCondensed']) {
        final loader = FontLoader(family);
        final dir = Directory('assets/fonts/barlow');
        for (final f in dir.listSync().whereType<File>()) {
          final name = f.uri.pathSegments.last;
          if (name.endsWith('.ttf') && name.startsWith('$family-')) {
            loader.addFont(
              Future.value(ByteData.sublistView(f.readAsBytesSync())),
            );
          }
        }
        await loader.load();
      }
    });

    final base = <Override>[
      skillsLeaderboardProvider.overrideWith(
        (ref) async => const SyncResult<List<SkillsStanding>>([]),
      ),
      trueSkillLeaderboardProvider.overrideWith(
        (ref) async => const TrueSkillBoard(),
      ),
      leaderboardScopeChoicesProvider.overrideWith((ref) => <VexEvent>[]),
    ];
    final withData = <Override>[
      ...base,
      scorecardProvider.overrideWith(
        (ref) async => const Scorecard(1200, 0.68, 0.6, 0.2),
      ),
      seasonRecordsProvider.overrideWith(
        (ref) async => const SeasonRecords(
          qualScore: ScoreRecord(
            score: 280,
            opposingScore: 0,
            teams: [1, 2],
            eventId: 1,
            matchId: 1,
            onRed: true,
          ),
        ),
      ),
    ];

    testWidgets('no control row; cards side by side at 1210 px', (
      tester,
    ) async {
      await _pump(
        tester,
        const LeaderboardsScreen(urlBoard: RanksBoard.season),
        const Size(1210, 756),
        extra: withData,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(DropdownButton<VexEvent?>), findsNothing);
      final records = tester.getRect(find.byType(SeasonRecordsCard));
      final model = tester.getRect(find.byType(ScorecardCard));
      expect(model.left, greaterThan(records.right));
      expect((model.top - records.top).abs(), lessThan(1));
      // Content starts right under the tab bar, not under an empty row.
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expect(records.top - tabs.bottom, lessThan(80));
    });

    testWidgets('stacked at 390 px without overflow', (tester) async {
      await _pump(
        tester,
        const LeaderboardsScreen(urlBoard: RanksBoard.season),
        const Size(390, 844),
        extra: withData,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsNothing);
      final records = tester.getRect(find.byType(SeasonRecordsCard));
      final model = tester.getRect(find.byType(ScorecardCard));
      expect(model.top, greaterThan(records.bottom - 1));
      expect(model.left, records.left);
    });

    testWidgets('switching to it hides the controls, back restores them', (
      tester,
    ) async {
      await _pump(
        tester,
        const LeaderboardsScreen(),
        const Size(1210, 756),
        extra: withData,
      );
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.text('SEASON'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('SKILLS RUNS'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('no data: an empty state', (tester) async {
      await _pump(
        tester,
        const LeaderboardsScreen(urlBoard: RanksBoard.season),
        const Size(1210, 756),
        extra: [
          ...base,
          scorecardProvider.overrideWith((ref) async => null),
          seasonRecordsProvider.overrideWith((ref) async => null),
        ],
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(EmptyState), findsOneWidget);
    });
  });

  group('Search', () {
    testWidgets('idle state lays out at 1210 px and 390 px', (tester) async {
      final overrides = <Override>[
        signatureEventsProvider
            .overrideWith((ref) async => const <VexEvent>[]),
      ];
      await _pump(tester, const SearchScreen(), const Size(1210, 756),
          extra: overrides);
      expect(tester.takeException(), isNull);
      await _pump(tester, const SearchScreen(), const Size(390, 844),
          extra: overrides);
      expect(tester.takeException(), isNull);
    });

    group('results', () {
      VexEvent ev(int id, int season) => VexEvent(
            id: id,
            sku: 'RE-V5RC-26-$id',
            name: 'Event number $id',
            start: DateTime(2026, 12, 20 + id % 5),
            end: DateTime(2026, 12, 21 + id % 5),
            season: IdInfo(id: season, name: 'S$season'),
            program: const IdInfo(id: 1, name: 'V5RC'),
            location: const Location(),
          );
      final teams = [
        for (var i = 0; i < 6; i++)
          Team(id: i + 1, number: '${100 + i}A', teamName: 'Team $i'),
      ];
      final events = [
        for (var i = 0; i < 5; i++) ev(i + 1, 2),
        for (var i = 0; i < 3; i++) ev(i + 20, 1),
      ];

      Override results(SearchResults r) => searchProvider
          .overrideWith((ref) => SearchNotifier(ref)..state = r);

      SearchResults mixed({bool withTeams = true, bool withEvents = true}) =>
          SearchResults(
            teams: withTeams ? teams : const [],
            events: withEvents ? events : const [],
            activeSeasonId: 2,
            query: 'a',
          );

      testWidgets('teams left, events right from 1000 px', (tester) async {
        await _pump(tester, const SearchScreen(), const Size(1210, 756),
            extra: [results(mixed())]);
        expect(tester.takeException(), isNull);
        final teamsHead = tester.getTopLeft(find.text('TEAMS').first);
        final eventsHead =
            tester.getTopLeft(find.text('EVENTS — THIS SEASON').first);
        final pastHead = tester.getTopLeft(find.text('PAST EVENTS').first);
        expect((teamsHead.dy - eventsHead.dy).abs(), lessThan(1));
        expect(eventsHead.dx, greaterThan(teamsHead.dx + 400));
        expect(pastHead.dx, eventsHead.dx);
        expect(pastHead.dy, greaterThan(eventsHead.dy));
      });

      testWidgets('events alone deal into two columns', (tester) async {
        await _pump(tester, const SearchScreen(), const Size(1210, 756),
            extra: [results(mixed(withTeams: false))]);
        expect(tester.takeException(), isNull);
        // Time order is 5, 1, 2, 3, 4: column-major puts the first ⌈5/2⌉ = 3
        // (5, 1, 2) down the left and 3, 4 on the right.
        final first = tester.getTopLeft(find.text('Event number 5'));
        final third = tester.getTopLeft(find.text('Event number 2'));
        final fourth = tester.getTopLeft(find.text('Event number 3'));
        expect(third.dx, first.dx);
        expect(third.dy, greaterThan(first.dy));
        expect(fourth.dx, greaterThan(first.dx + 300));
      });

      testWidgets('stacked below 1000 px', (tester) async {
        await _pump(tester, const SearchScreen(), const Size(390, 844),
            extra: [results(mixed())]);
        expect(tester.takeException(), isNull);
        final teamsHead = tester.getTopLeft(find.text('TEAMS').first);
        final eventsHead =
            tester.getTopLeft(find.text('EVENTS — THIS SEASON').first);
        expect(eventsHead.dx, teamsHead.dx);
        expect(eventsHead.dy, greaterThan(teamsHead.dy));
      });
    });
  });
}
