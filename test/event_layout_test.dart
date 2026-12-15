import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/services/advanced_stats.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/event_stats.dart';
import 'package:vex_vortex/services/forecast_service.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/services/team_outlook_service.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/common.dart';
import 'package:vex_vortex/ui/widgets/forecast_section.dart';
import 'package:vex_vortex/ui/widgets/glass_container.dart';
import 'package:vex_vortex/ui/widgets/leaderboard_tile.dart';
import 'package:vex_vortex/ui/widgets/match_tile.dart';
import 'package:vex_vortex/ui/widgets/stats/event_boards.dart';
import 'package:vex_vortex/ui/widgets/team_outlook_section.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

/// Layout guards for the dense event/team boards at the two extremes the
/// app ships to: a 320 px phone and a 1440 px desktop window. A RenderFlex
/// overflow surfaces as a test exception, so "no exception" is the check.

const _widths = [320.0, 1440.0];

Future<void> _at(WidgetTester tester, double width, Widget child,
    {bool reduceMotion = true}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.dark(),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: Scaffold(body: child),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

IdInfo _team(int id) => IdInfo(id: id, name: '${10000 + id}XYZ');

Ranking _ranking(int team, int rank) => Ranking(
      id: team,
      event: const IdInfo(id: 1, name: ''),
      division: const IdInfo(id: 1, name: ''),
      rank: rank,
      team: _team(team),
      wins: 10,
      losses: 3,
      ties: 1,
      wp: 21,
      ap: 120,
      sp: 1450,
      highScore: 188,
      averagePoints: 123.4,
      totalPoints: 1999,
    );

List<RankingRow> _rows(int n) => [
      for (var i = 1; i <= n; i++)
        RankingRow(
          ranking: _ranking(i, i),
          // OPR runs opposite to rank, so sorting by it reverses the board.
          advanced: TeamAdvancedStats(
              opr: 0.5 * i, dpr: 50.0 + i, ccwm: 0.25 * i - 10, matches: 9),
          trueSkill: TrueSkillRating(mu: 40.0 - i, sigma: 2),
          projectedRank: n + 1 - i,
        ),
    ];

final _longNames = {
  for (var i = 1; i <= 120; i++)
    i: 'The Extraordinarily Long Robotics Team Name Number $i',
};

VexMatch _match(int n,
    {int round = 2, int? red, int? blue, int instance = 1}) {
  Alliance side(String c, List<int> ids, int? s) => Alliance(
      color: c,
      score: s,
      teams: [for (final id in ids) AllianceTeam(team: _team(id))]);
  final done = red != null && blue != null;
  return VexMatch(
    id: 7000 + n,
    event: const IdInfo(id: 1, name: ''),
    division: const IdInfo(id: 1, name: ''),
    round: round,
    instance: instance,
    matchnum: n,
    scheduled: DateTime.utc(2026, 11, 1, 9),
    started: done ? DateTime.utc(2026, 11, 1, 9) : null,
    field: 'Field Number Twelve',
    scored: done,
    name: 'Q$n',
    alliances: [side('red', [1, 2], red), side('blue', [3, 4], blue)],
  );
}

({EventForecast forecast, List<VexMatch> matches}) _forecast() {
  final rng = Random(5);
  final strength = {for (var t = 1; t <= 24; t++) t: rng.nextDouble() * 30};
  final matches = <VexMatch>[];
  for (var i = 0; i < 70; i++) {
    final ids = (List.generate(24, (k) => k + 1)..shuffle(rng)).take(4).toList();
    final done = i < 60;
    Alliance side(String c, List<int> t, double s) => Alliance(
        color: c,
        score: done ? (s * 3).round() : null,
        teams: [for (final id in t) AllianceTeam(team: _team(id))]);
    matches.add(VexMatch(
      id: 100 + i,
      event: const IdInfo(id: 1, name: ''),
      division: const IdInfo(id: 1, name: ''),
      round: 2,
      instance: 1,
      matchnum: i + 1,
      scored: done,
      name: 'Q${i + 1}',
      alliances: [
        side('red', ids.sublist(0, 2), strength[ids[0]]! + strength[ids[1]]!),
        side('blue', ids.sublist(2), strength[ids[2]]! + strength[ids[3]]!),
      ],
    ));
  }
  final engine = PredictionEngine.build(
      matches: matches, params: EngineParams.defaults, net: MatchNet.baseline());
  return (
    forecast: EventForecast.build(
        engine: engine, matches: matches, rankings: const [], eventId: 3),
    matches: matches,
  );
}

void main() {
  for (final w in _widths) {
    testWidgets('rankings board fits and sorts instantly at ${w.toInt()} px',
        (tester) async {
      var sorted = RankingSort.rank;
      await _at(
        tester,
        w,
        StatefulBuilder(
          builder: (context, setState) => RankingStatsBoard(
            rows: _rows(120),
            sort: sorted,
            reversed: false,
            onSort: (s) => setState(() => sorted = s),
            names: _longNames,
            myTeamId: 3,
            onOpenTeam: (_) {},
          ),
        ),
        // Motion on: the board opens with its cascade, and the re-sort
        // below must not start any of it again.
        reduceMotion: false,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Number 120'), findsNothing);
      if (w >= 1000) {
        // Desktop: the columns the brief asks for are on the header.
        for (final label in ['OPR', 'CCWM', 'TS', 'WIN%', 'HIGH']) {
          expect(find.text(label), findsWidgets, reason: label);
        }
      } else {
        // Phone: sort chips, OPR and TS on each row.
        expect(find.text('SORT'), findsOneWidget);
      }
      await tester.tap(find.text('OPR').first);
      await tester.pump();
      // Past the first entrance/flap delays: any motion would be running.
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      // The best OPR (team 120) is now on top...
      expect(find.textContaining('Number 120'), findsOneWidget);
      // ...and nothing moved to get it there: no entrance, no flap spin.
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('picks board fits at ${w.toInt()} px', (tester) async {
      final f = _forecast().forecast;
      await _at(
        tester,
        w,
        PicksBoard(
          rows: PickRow.build(forecast: f, advanced: const AdvancedStats({})),
          sort: PickSort.score,
          reversed: false,
          onSort: (_) {},
          names: _longNames,
          onOpenTeam: (_) {},
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('PICK'), findsWidgets);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('match rows with an upset fit at ${w.toInt()} px',
        (tester) async {
      await _at(
        tester,
        w,
        LayoutBuilder(
          builder: (context, box) => ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              if (MatchTile.wideIn(box.maxWidth)) MatchTile.header(context),
              GroupedColumn(children: [
                MatchTile(
                    match: _match(1, red: 188, blue: 199),
                    myTeamId: 3,
                    upsetWinnerOdds: 0.21),
                MatchTile(
                    match: _match(2, round: 6, instance: 3, red: 101, blue: 99),
                    myTeamId: 1,
                    upsetWinnerOdds: 0.05),
                MatchTile(match: _match(3), redWinProbability: 0.37),
              ]),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('UPSET 21%'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('ranking tile (tournament) fits at ${w.toInt()} px',
        (tester) async {
      await _at(
        tester,
        w,
        ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            GroupedColumn(children: [
              RankingTile(
                  ranking: _ranking(1, 104),
                  teamName: _longNames[1],
                  projectedRank: 3),
              RankingTile(ranking: _ranking(2, 2), projectedRank: 9),
            ]),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('forecast fits at ${w.toInt()} px', (tester) async {
      final f = _forecast().forecast;
      await _at(
        tester,
        w,
        ForecastSection(
          forecast: f,
          names: _longNames,
          record: const ModelRecord(40, 60),
          onOpenTeam: (_) {},
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('team outlook fits at ${w.toInt()} px', (tester) async {
      final f = _forecast().forecast;
      final event = VexEvent(
        id: 9,
        sku: 'RE-V5RC-26-0001',
        name: 'A Very Long Signature Event Name At A Big Venue',
        start: DateTime.utc(2026, 10, 1),
        end: DateTime.utc(2026, 10, 2),
        season: const IdInfo(id: 1, name: ''),
        program: const IdInfo(id: 1, name: ''),
        location: const Location(city: 'Somewhere'),
      );
      await _at(
        tester,
        w,
        TeamOutlookSection(
          outlook: TeamOutlook(
            rating: const TrueSkillRating(mu: 30, sigma: 2),
            played: 40,
            rank: 404,
            ratedTeams: 2235,
            form: [
              FormPoint(event, const TrueSkillRating(), 0),
              FormPoint(event, const TrueSkillRating(mu: 28, sigma: 3), 10),
            ],
            formNow: const TrueSkillRating(mu: 31, sigma: 2),
          ),
          seasonName: 'Override',
          onOpenEvent: (_) {},
          nextForecast: Future.value(
              TeamForecastView.of(f, f.alliances.first.captain.teamId)),
          lastEventStats: Future.value(const TeamEventAdvanced(
              stats: TeamAdvancedStats(
                  opr: 45.2, dpr: 30.1, ccwm: 15.1, matches: 9),
              oprRank: 3,
              ccwmRank: 2,
              teams: 40)),
          lastEvent: event,
        ),
      );
      expect(tester.takeException(), isNull);
      // A phone stacks the panels; scroll the lazy list down to each.
      for (final head in ['NEXT EVENT FORECAST', 'LATEST EVENT']) {
        await tester.dragUntilVisible(
            find.text(head), find.byType(ListView), const Offset(0, -200));
        expect(find.text(head), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 2));
    });
  }

  testWidgets('error state speaks plainly and hides the raw error',
      (tester) async {
    var retried = 0;
    await _at(
      tester,
      320,
      ErrorState(
        error: Exception('SocketException: Connection refused (errno 61)'),
        onRetry: () => retried++,
      ),
    );
    expect(find.textContaining('errno'), findsNothing);
    expect(find.textContaining("Couldn't reach the server"), findsOneWidget);
    await tester.tap(find.text('DETAILS'));
    await tester.pump();
    expect(find.textContaining('errno 61'), findsOneWidget);
    await tester.tap(find.text('TRY AGAIN'));
    expect(retried, 1);
    // The retry is a steel plate, not a filled amber lamp button.
    expect(find.byType(FilledButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('error descriptions', () {
    expect(ErrorState.describe('FeedMiss(/teams/1): not cached'),
        contains('still fetching'));
    expect(ErrorState.describe(StateError('weird')),
        "Couldn't load this right now.");
  });
}
