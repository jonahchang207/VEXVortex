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
import 'package:vex_vortex/utils/trueskill.dart';
import 'package:vex_vortex/ui/navigation/app_routes.dart';
import 'package:vex_vortex/ui/screens/leaderboards_screen.dart';
import 'package:vex_vortex/ui/screens/search_screen.dart';
import 'package:vex_vortex/ui/screens/settings_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/board_tabs.dart';
import 'package:vex_vortex/ui/widgets/common.dart';
import 'package:vex_vortex/ui/widgets/dashboard_cards.dart';
import 'package:vex_vortex/ui/widgets/export_csv.dart';
import 'package:vex_vortex/ui/widgets/glass_container.dart' show GroupedRow;
import 'package:vex_vortex/ui/widgets/leaderboard_tile.dart';

/// Pumps [screen] in a window of [size] with the providers a signed-out
/// visitor on the web would have, and returns once it has settled.
Future<void> _pump(WidgetTester tester, Widget screen, Size size,
    {List<Override> extra = const []}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  // The view itself, not setSurfaceSize: MediaQuery (and so layoutSize)
  // follows the view.
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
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
  // Test text is the 1 em-wide Ahem box unless real fonts are loaded; the
  // phone rows only fit with Barlow's real metrics.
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

    testWidgets('no visible title at 1210 px; columns start under the bar',
        (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, const SettingsScreen(), const Size(1210, 756));
      expect(tester.takeException(), isNull);
      expect(find.text('Settings'), findsNothing);
      expect(find.bySemanticsLabel('Settings'), findsOneWidget);
      // 16 px of padding, then the first section header.
      expect(tester.getTopLeft(find.text('ACCOUNT').first).dy, lessThan(48));
      handle.dispose();
    });

    testWidgets('phone keeps the title, and it scrolls with the page',
        (tester) async {
      await _pump(tester, const SettingsScreen(), const Size(390, 844));
      final title = find.text('Settings');
      expect(title, findsOneWidget);
      expect(find.byType(ListView).evaluate().isNotEmpty, isTrue);
      final before = tester.getTopLeft(title).dy;
      await tester.drag(find.byType(ListView).first, const Offset(0, -120));
      await tester.pump();
      // Gone, or at least moved up: it scrolls with the page.
      expect(
        title.evaluate().isEmpty || tester.getTopLeft(title).dy < before,
        isTrue,
      );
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

  group('Ranks toolbar', () {
    final standings = [
      for (var i = 0; i < 30; i++)
        SkillsStanding(
          team: IdInfo(id: i + 1, name: '${100 + i}A'),
          driverBest: 100 - i,
          programmingBest: 50 - i,
        ),
    ];
    final data = <Override>[
      skillsLeaderboardProvider
          .overrideWith((ref) async => SyncResult(standings)),
      trueSkillLeaderboardProvider
          .overrideWith((ref) async => const TrueSkillBoard()),
      leaderboardScopeChoicesProvider.overrideWith((ref) => <VexEvent>[]),
      teamRecordsProvider.overrideWith((ref, key) async => <int, Team>{}),
    ];

    double midY(WidgetTester t, Finder f) => t.getRect(f).center.dy;

    void expectInRow(WidgetTester t, Finder f, Rect tabs, String what) {
      final y = midY(t, f);
      expect(y, inInclusiveRange(tabs.top, tabs.bottom),
          reason: '$what sits in the tab bar\'s row');
    }

    testWidgets('1210 px: one row holds tabs, search, scope, export, refresh',
        (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, const LeaderboardsScreen(), const Size(1210, 756),
          extra: data);
      expect(tester.takeException(), isNull);
      expect(find.text('Leaderboards'), findsNothing);
      expect(find.bySemanticsLabel('Leaderboards'), findsOneWidget);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expectInRow(tester, find.byType(TextField), tabs, 'search');
      expectInRow(
          tester, find.byType(DropdownButton<VexEvent?>), tabs, 'scope');
      expectInRow(tester, find.byType(ExportCsvButton), tabs, 'export');
      expectInRow(tester, find.byTooltip('Refresh'), tabs, 'refresh');
      expect(tester.getRect(find.byType(TextField)).height, 40);
      // Left to right: tabs, search, scope, export, refresh.
      final order = [
        tester.getRect(find.byType(TextField)).left,
        tester.getRect(find.byType(DropdownButton<VexEvent?>)).left,
        tester.getRect(find.byType(ExportCsvButton)).left,
        tester.getRect(find.byTooltip('Refresh')).left,
      ];
      expect(order, [...order]..sort());
      // The board starts right under the toolbar: gap + sticky header.
      final first = tester.getTopLeft(find.byType(GroupedRow).first);
      expect(first.dy, lessThanOrEqualTo(tabs.bottom + 16 + 46 + 4));
      handle.dispose();
    });

    testWidgets('1210 px TrueSkill: search and export, no scope',
        (tester) async {
      await _pump(
          tester, const LeaderboardsScreen(urlBoard: RanksBoard.trueSkill),
          const Size(1210, 756),
          extra: [
            ...data,
            trueSkillLeaderboardProvider.overrideWith(
                (ref) async => TrueSkillBoard(standings: [
                      TrueSkillStanding(
                        teamId: 1,
                        teamNumber: '100A',
                        rating: const TrueSkillRating(mu: 25, sigma: 8),
                        played: 4,
                      ),
                    ])),
          ]);
      expect(tester.takeException(), isNull);
      expect(find.byType(DropdownButton<VexEvent?>), findsNothing);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expectInRow(tester, find.byType(TextField), tabs, 'search');
      expectInRow(tester, find.byType(ExportCsvButton), tabs, 'export');
      expectInRow(tester, find.byTooltip('Refresh'), tabs, 'refresh');
    });

    testWidgets('Season tab: tabs and refresh only', (tester) async {
      await _pump(
          tester, const LeaderboardsScreen(urlBoard: RanksBoard.season),
          const Size(1210, 756),
          extra: data);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(ExportCsvButton), findsNothing);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expectInRow(tester, find.byTooltip('Refresh'), tabs, 'refresh');
    });

    testWidgets('900 px: exactly two rows, export and refresh on the first',
        (tester) async {
      await _pump(tester, const LeaderboardsScreen(), const Size(900, 756),
          extra: data);
      expect(tester.takeException(), isNull);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expectInRow(tester, find.byType(ExportCsvButton), tabs, 'export');
      expectInRow(tester, find.byTooltip('Refresh'), tabs, 'refresh');
      final search = tester.getRect(find.byType(TextField));
      final scope = tester.getRect(find.byType(DropdownButton<VexEvent?>));
      expect(search.top, greaterThanOrEqualTo(tabs.bottom));
      expect((search.center.dy - scope.center.dy).abs(), lessThan(1));
      expect(search.height, 48);
      expect(scope.left, greaterThan(search.right));
    });

    testWidgets('420 px pane (desktop window): tabs row, then stacked controls',
        (tester) async {
      await _pump(
        tester,
        const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 420, child: LeaderboardsScreen()),
        ),
        const Size(1300, 756),
        extra: data,
      );
      expect(tester.takeException(), isNull);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expectInRow(tester, find.byTooltip('Refresh'), tabs, 'refresh');
      final search = tester.getRect(find.byType(TextField));
      expect(search.top, greaterThanOrEqualTo(tabs.bottom));
      expectInRow(tester, find.byType(ExportCsvButton),
          Rect.fromLTRB(0, search.top, 1300, search.bottom), 'export');
    });

    testWidgets('390 px: no title, tabs on top, export on the chips row',
        (tester) async {
      await _pump(tester, const LeaderboardsScreen(), const Size(390, 844),
          extra: data);
      expect(tester.takeException(), isNull);
      expect(find.text('Leaderboards'), findsNothing);
      expect(find.byTooltip('Refresh'), findsNothing);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      expect(tabs.top, 0);
      expect(tabs.width, 390);
      final chip = tester.getRect(find.text('Combined'));
      final export = tester.getRect(find.byType(ExportCsvButton));
      expect((chip.center.dy - export.center.dy).abs(), lessThan(2));
      expect(export.left, greaterThan(chip.right));
    });

    testWidgets('390 px: controls scroll away, tabs stay, search filters',
        (tester) async {
      await _pump(tester, const LeaderboardsScreen(), const Size(390, 844),
          extra: data);
      final tabs = tester.getRect(find.byType(BoardTabBar));
      final field = find.byType(TextField);
      expect(tester.getRect(field).top, greaterThan(tabs.bottom));

      await tester.enterText(field, '105');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('teams match'), findsOneWidget);
      expect(find.byType(SkillsStandingTile), findsOneWidget);
      // Typing didn't drop the controller: the text is still there.
      expect(tester.widget<TextField>(field).controller!.text, '105');

      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 100));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.drag(
          find.byType(CustomScrollView).first, const Offset(0, -300));
      await tester.pump(const Duration(milliseconds: 300));
      // Scrolled off (and, unfocused, let go of), while the tab bar is fixed.
      expect(
        field.evaluate().isEmpty ||
            tester.getRect(field).bottom <= tabs.bottom,
        isTrue,
      );
      expect(tester.getRect(find.byType(BoardTabBar)), tabs);
      // Let the scrollbar/cursor timers run out before the tree goes.
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('390 px Season tab pulls to refresh', (tester) async {
      await _pump(
          tester, const LeaderboardsScreen(urlBoard: RanksBoard.season),
          const Size(390, 844),
          extra: [
            ...data,
            scorecardProvider.overrideWith(
                (ref) async => const Scorecard(1200, 0.68, 0.6, 0.2)),
            seasonRecordsProvider.overrideWith((ref) async => null),
          ]);
      expect(find.byType(RefreshIndicator), findsOneWidget);
    });
  });

  group('Ranks Season tab', () {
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

    testWidgets('the hint replaces the caption line, and fits at 390 px',
        (tester) async {
      await _pump(tester, const SearchScreen(), const Size(390, 844),
          extra: [
            signatureEventsProvider
                .overrideWith((ref) async => const <VexEvent>[]),
          ]);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Search by team number'), findsNothing);
      final hint = find.text('Team number (1698V), event SKU or name');
      expect(hint, findsOneWidget);
      final field = tester.getRect(find.byType(TextField));
      final text = tester.getRect(hint);
      expect(text.right, lessThanOrEqualTo(field.right));
      expect(text.height, lessThan(30)); // one line, not wrapped
      // Results start right under the field: the first section header.
      final header = tester.getTopLeft(find.text('UPCOMING SIGNATURE EVENTS'));
      expect(header.dy - field.bottom, lessThan(50));
    });

    group('results', () {
      final today = DateTime.now();
      VexEvent ev(int id, int season) => VexEvent(
            id: id,
            sku: 'RE-V5RC-26-$id',
            name: 'Event number $id',
            // Ahead of today, always: finished events sort differently.
            start: DateTime(today.year, today.month, today.day + 30 + id % 5),
            end: DateTime(today.year, today.month, today.day + 31 + id % 5),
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
