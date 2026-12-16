import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vex_vortex/models/award.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/season.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/vex_api_service.dart';
import 'package:vex_vortex/ui/screens/event_detail_screen.dart';
import 'package:vex_vortex/ui/screens/team_detail_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/flap.dart';

/// Whole event and team pages, every tab, at a 320 px phone and a 1440 px
/// desktop window, on a synthetic 24-team event served by a fake data
/// source (no network, Supabase off). An overflow anywhere fails the test.

const _teams = 24;

IdInfo _ref(int id) => IdInfo(id: id, name: '${20000 + id}ABC');

final _season = Season(
  id: 205,
  name: 'VEX V5 Robotics Competition 2026-2027: Override',
  start: DateTime.utc(2026, 5, 1),
  end: DateTime.utc(2027, 4, 30),
  yearsStart: 2026,
  yearsEnd: 2027,
);

final _event = VexEvent(
  id: 777,
  sku: 'RE-V5RC-26-7777',
  name: 'The Extremely Long Named Signature Event Presented By Sponsors',
  start: DateTime.utc(2026, 11, 7),
  end: DateTime.utc(2026, 11, 8),
  season: IdInfo(id: _season.id, name: ''),
  program: const IdInfo(id: 1, name: 'V5RC'),
  location: const Location(
      venue: 'Convention Center Hall B', city: 'Springfield', region: 'IL'),
  divisions: const [
    Division(id: 1, name: 'Technology', order: 1),
    Division(id: 2, name: 'Engineering', order: 2),
  ],
  level: 'Signature',
);

List<VexMatch> _matches(int division) {
  final rng = Random(division * 31);
  final strength = {for (var t = 1; t <= _teams; t++) t: rng.nextDouble() * 40};
  return [
    for (var i = 0; i < 80; i++)
      () {
        final ids =
            (List.generate(_teams, (k) => k + 1)..shuffle(rng)).take(4).toList();
        final done = i < 64;
        final r = (strength[ids[0]]! + strength[ids[1]]! + rng.nextDouble() * 30)
            .round();
        final b = (strength[ids[2]]! + strength[ids[3]]! + rng.nextDouble() * 30)
            .round();
        Alliance side(String c, List<int> t, int s) => Alliance(
            color: c,
            score: done ? s : null,
            teams: [for (final id in t) AllianceTeam(team: _ref(id))]);
        return VexMatch(
          id: division * 1000 + i,
          event: IdInfo(id: _event.id, name: ''),
          division: IdInfo(id: division, name: ''),
          round: i < 76 ? 2 : 6, // a few Round-of-16 codes ("R16 2-1")
          instance: i < 76 ? 1 : i - 74,
          matchnum: i < 76 ? i + 1 : 1,
          scheduled: DateTime.utc(2026, 11, 7, 9).add(Duration(minutes: 6 * i)),
          started: done ? DateTime.utc(2026, 11, 7, 9) : null,
          field: 'Field ${i % 4 + 1}',
          scored: done,
          name: 'Q${i + 1}',
          alliances: [side('red', ids.sublist(0, 2), r), side('blue', ids.sublist(2), b)],
        );
      }(),
  ];
}

List<Ranking> _rankings(int division) => [
      for (var i = 1; i <= _teams; i++)
        Ranking(
          id: division * 100 + i,
          event: IdInfo(id: _event.id, name: _event.name),
          division: IdInfo(id: division, name: ''),
          rank: i,
          team: _ref(i),
          wins: 10 - i % 7,
          losses: i % 5,
          ties: i % 2,
          wp: 20 - i % 7,
          ap: 30 + i,
          sp: 400 - i,
          highScore: 150 - i,
          averagePoints: 90.5 - i,
          totalPoints: 1200 - 10 * i,
        ),
    ];

class _FakeApi extends VexApiService {
  _FakeApi() : super(ApiKeyRotator());

  @override
  Future<VexEvent> getEvent(int eventId) async => _event;

  @override
  Future<List<Team>> getEventTeams(int eventId) async => [
        for (var i = 1; i <= _teams; i++)
          Team(
            id: i,
            number: '${20000 + i}ABC',
            teamName: 'An Unreasonably Long Robotics Team Name $i',
            organization: 'Some Very Long High School Name Academy',
            location: const Location(city: 'Springfield', region: 'IL'),
            registered: true,
            grade: 'High School',
          ),
      ];

  @override
  Future<List<SkillRun>> getEventSkills(int eventId) async => [
        for (var i = 1; i <= _teams; i++) ...[
          SkillRun(
              id: i * 2,
              event: IdInfo(id: _event.id, name: _event.name),
              team: _ref(i),
              type: 'driver',
              score: 120 - i,
              attempts: 3),
          SkillRun(
              id: i * 2 + 1,
              event: IdInfo(id: _event.id, name: _event.name),
              team: _ref(i),
              type: 'programming',
              score: 80 - i,
              attempts: 2),
        ],
      ];

  @override
  Future<List<Award>> getEventAwards(int eventId) async => [
        // Several, so the two-column awards board has something to split.
        for (var i = 1; i <= 5; i++)
          Award(
            id: i,
            event: IdInfo(id: _event.id, name: _event.name),
            title: 'Excellence Award - High School (VRC/VEXU/VAIRC)',
            qualifications: const ['World Championship', 'State Championship'],
            teamWinners: [TeamAwardWinner(team: _ref(i + 2))],
          ),
      ];

  @override
  Future<List<VexMatch>> getDivisionMatches(int eventId, int divisionId) async =>
      _matches(divisionId);

  @override
  Future<List<Ranking>> getDivisionRankings(int eventId, int divisionId) async =>
      _rankings(divisionId);

  @override
  Future<List<Team>> getTeamsByIds(Iterable<int> ids) async => const [];

  @override
  Future<Team> getTeam(int teamId) async => (await getEventTeams(0))[0];

  @override
  Future<List<Season>> getSeasons({int? programId, int? teamId}) async =>
      [_season];

  @override
  Future<List<VexEvent>> getTeamEvents(int teamId, {int? seasonId}) async => [
        _event,
        // One still ahead, so the Events tab has both groups (two-up when wide).
        VexEvent(
          id: 778,
          sku: 'RE-V5RC-26-7778',
          name: 'Springfield Spring Classic',
          start: DateTime.utc(2099, 3, 7),
          end: DateTime.utc(2099, 3, 8),
          season: IdInfo(id: _season.id, name: ''),
          program: const IdInfo(id: 1, name: 'V5RC'),
          location: const Location(city: 'Springfield', region: 'IL'),
        ),
      ];

  @override
  Future<List<SkillRun>> getTeamSkills(int teamId, {int? seasonId}) async => [
        for (final r in await getEventSkills(0))
          if (r.team.id == 1) r,
        // More runs, so the Skills tab splits into two boards when wide.
        for (var i = 0; i < 5; i++)
          SkillRun(
              id: 900 + i,
              event: IdInfo(id: 800 + i, name: 'Qualifier ${i + 1}'),
              team: _ref(1),
              type: i.isEven ? 'driver' : 'programming',
              score: 60 + i,
              attempts: 2),
      ];

  @override
  Future<List<Award>> getTeamAwards(int teamId, {int? seasonId}) async => [
        ...await getEventAwards(0),
        for (var i = 0; i < 3; i++)
          Award(
            id: 50 + i,
            event: IdInfo(id: 800 + i, name: 'Qualifier ${i + 1}'),
            title: 'Tournament Champions (VRC/VEXU/VAIRC)',
            teamWinners: [TeamAwardWinner(team: _ref(1))],
          ),
      ];

  @override
  Future<List<Ranking>> getTeamRankings(int teamId, {int? eventId}) async =>
      [_rankings(1).first];
}

Future<void> _pump(WidgetTester tester, double width, Widget screen,
    {double height = 1000, bool pushed = false}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final api = _FakeApi();
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(ProviderScope(
    overrides: [
      supabaseEnabledProvider.overrideWithValue(false),
      sharedPreferencesProvider.overrideWithValue(prefs),
      vexApiProvider.overrideWithValue(api),
      liveVexApiProvider.overrideWithValue(api),
      myTeamProvider.overrideWith((ref) async => null),
    ],
    child: MaterialApp(
      navigatorKey: navigator,
      theme: AppTheme.dark(),
      // Reduce Motion: the backdrop's currents freeze, so the page can
      // settle.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      // Pushed on top of another page, so the page has somewhere to go back to.
      home: pushed ? const SizedBox() : screen,
    ),
  ));
  if (pushed) {
    navigator.currentState!
        .push(MaterialPageRoute<void>(builder: (_) => screen));
  }
  await tester.pumpAndSettle();
}

void main() {
  const tabs = [
    'matches',
    'rankings',
    'teams',
    'skills',
    'awards',
    'forecast',
    'picks',
  ];
  // 1210: the owner's laptop window; 1900: wide enough for the two-up
  // matches and the three-column team list.
  for (final width in [320.0, 1210.0, 1440.0, 1900.0]) {
    for (final tab in tabs) {
      testWidgets('event page, $tab tab, fits at ${width.toInt()} px',
          (tester) async {
        await _pump(tester, width,
            EventDetailScreen(event: _event, initialTab: tab));
        expect(tester.takeException(), isNull);
        // Scroll the tab's list to the end: lazily built rows must fit too.
        final lists = find.byType(Scrollable);
        if (lists.evaluate().isNotEmpty) {
          await tester.fling(lists.last, const Offset(0, -3000), 3000);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('division chips are 44 px buttons at ${width.toInt()} px',
        (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, width,
          EventDetailScreen(event: _event, initialTab: 'rankings'));
      final chip = find.bySemanticsLabel(RegExp('^Technology division'));
      expect(chip, findsOneWidget);
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
      expect(tester.getSemantics(chip),
          containsSemantics(isButton: true, isSelected: true));
      expect(
          tester.getSemantics(
              find.bySemanticsLabel(RegExp('^Engineering division'))),
          containsSemantics(isButton: true, isSelected: false));
      if (width < 980) {
        // The phone tab bar: every tab a full thumb target.
        expect(tester.getSize(find.byType(Tab).first).height,
            greaterThanOrEqualTo(44));
      }
      handle.dispose();
    });
  }

  // 1210 px is the owner's laptop: the desktop frame with the tabs on top.
  for (final width in [320.0, 900.0, 1210.0, 1440.0]) {
    testWidgets('team page, every tab, fits at ${width.toInt()} px',
        (tester) async {
      await _pump(
          tester,
          width,
          TeamDetailScreen(
              team: (await _FakeApi().getEventTeams(0))[0]));
      expect(tester.takeException(), isNull);
      for (final label in ['Skills', 'Awards', 'Outlook', 'Notes', 'Events']) {
        final tab = find.text(label.toUpperCase()).first;
        await tester.ensureVisible(tab);
        await tester.pumpAndSettle();
        await tester.tap(tab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: label);
      }
      // Events tab: the team's line at the event.
      expect(find.textContaining('RANKED'), findsWidgets);
    });
  }

  // The owner's laptop (1210 x 756): the app's top bar is the only title
  // bar; the page's own row is one 46 px band beside the tab bar.
  group('desktop: one band, no second title bar', () {
    Future<void> check(WidgetTester tester, Widget screen,
        List<String> tooltips) async {
      await _pump(tester, 1210, screen, height: 756, pushed: true);
      expect(tester.takeException(), isNull);
      expect(find.byType(AppBar), findsNothing);
      // The tab bar is the very top of its column.
      expect(tester.getTopLeft(find.byType(TabBar)).dy, lessThan(8));
      expect(find.byType(BackButton), findsOneWidget);
      for (final t in tooltips) {
        expect(find.byTooltip(t), findsOneWidget, reason: t);
      }
      // Same top and height as the sidebar's band.
      final back = tester.getRect(find.byType(BackButton));
      expect(back.top, lessThan(8));
    }

    testWidgets('event page', (tester) async {
      await check(tester, EventDetailScreen(event: _event), ['Save event']);
      // The name moved into the sidebar card.
      expect(find.text(_event.name), findsOneWidget);
    });

    testWidgets('team page', (tester) async {
      final team = (await _FakeApi().getEventTeams(0))[0];
      await check(
          tester, TeamDetailScreen(team: team), ['Matchup', 'Save team']);
      // The number leads the sidebar card, on flaps.
      expect(
          tester
              .widgetList<FlapText>(find.byType(FlapText))
              .any((f) => f.text == team.number),
          isTrue);
    });
  });

  // Phone: the app bar stays; the header card scrolls away and the tabs pin.
  group('phone: header scrolls away, tabs stay', () {
    Future<void> check(
        WidgetTester tester, Widget screen, Finder header) async {
      await _pump(tester, 390, screen, height: 844);
      expect(tester.takeException(), isNull);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byType(NestedScrollView), findsOneWidget);
      final appBarBottom = tester.getBottomLeft(find.byType(AppBar)).dy;
      expect(header, findsOneWidget);
      expect(tester.getTopLeft(header).dy, greaterThan(appBarBottom));

      await tester.drag(find.byType(TabBarView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The tabs sit just under the app bar (8 px of air above them)...
      final tabTop = tester.getTopLeft(find.byType(TabBar)).dy;
      expect(tabTop, inInclusiveRange(appBarBottom, appBarBottom + 10));
      // ...and the header card has gone off the top.
      expect(
          header.evaluate().isEmpty ||
              tester.getBottomLeft(header).dy <= appBarBottom + 1,
          isTrue);
    }

    testWidgets('event page', (tester) async {
      await check(tester, EventDetailScreen(event: _event, initialTab: 'teams'),
          find.text(_event.dateLabel));
    });

    testWidgets('event page, matches', (tester) async {
      await check(
          tester,
          EventDetailScreen(event: _event, initialTab: 'matches'),
          find.text(_event.dateLabel));
    });

    testWidgets('team page', (tester) async {
      final team = (await _FakeApi().getEventTeams(0))[0];
      await check(tester, TeamDetailScreen(team: team),
          find.text('Some Very Long High School Name Academy'));
    });
  });
}
