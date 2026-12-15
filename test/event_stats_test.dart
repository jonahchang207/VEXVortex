import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/advanced_stats.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/event_stats.dart';
import 'package:vex_vortex/services/forecast_service.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

IdInfo _team(int id) => IdInfo(id: id, name: '${1000 + id}A');

VexMatch _match(
  int n, {
  required List<int> red,
  required List<int> blue,
  int? redScore,
  int? blueScore,
  int round = 2,
  int instance = 1,
}) {
  final done = redScore != null && blueScore != null;
  Alliance side(String c, List<int> ids, int? s) => Alliance(
        color: c,
        score: s,
        teams: [for (final id in ids) AllianceTeam(team: _team(id))],
      );
  return VexMatch(
    id: 9000 + round * 1000 + n,
    event: const IdInfo(id: 1, name: ''),
    division: const IdInfo(id: 1, name: ''),
    round: round,
    instance: instance,
    matchnum: n,
    scheduled: DateTime.utc(2026, 11, 1, 9).add(Duration(minutes: 7 * n)),
    started: done ? DateTime.utc(2026, 11, 1, 9) : null,
    scored: done,
    name: 'Q$n',
    alliances: [side('red', red, redScore), side('blue', blue, blueScore)],
  );
}

Ranking _ranking(int team, int rank,
        {int w = 0, int l = 0, int t = 0, int? high, int? total}) =>
    Ranking(
      id: team,
      event: const IdInfo(id: 1, name: ''),
      division: const IdInfo(id: 1, name: ''),
      rank: rank,
      team: _team(team),
      wins: w,
      losses: l,
      ties: t,
      wp: 2 * w + t,
      highScore: high,
      totalPoints: total,
    );

SkillRun _skill(int team, String type, int score, {int event = 1}) => SkillRun(
      id: team * 10 + (type == 'driver' ? 1 : 2) + event * 1000,
      event: IdInfo(id: event, name: 'Event $event'),
      team: _team(team),
      type: type,
      score: score,
      attempts: 1,
    );

void main() {
  group('sorting', () {
    final rows = [
      RankingRow(
          ranking: _ranking(1, 1, w: 5, l: 1),
          advanced: const TeamAdvancedStats(opr: 30, dpr: 20, ccwm: 10, matches: 6),
          trueSkill: const TrueSkillRating(mu: 30, sigma: 2)),
      RankingRow(
          ranking: _ranking(2, 2, w: 4, l: 2),
          advanced: const TeamAdvancedStats(opr: 40, dpr: 35, ccwm: 5, matches: 6),
          trueSkill: const TrueSkillRating(mu: 28, sigma: 2)),
      RankingRow(
          ranking: _ranking(3, 3, w: 3, l: 3),
          advanced: const TeamAdvancedStats(opr: 25, dpr: 10, ccwm: 15, matches: 6),
          trueSkill: const TrueSkillRating(mu: 35, sigma: 2)),
      // No results yet: every computed column is unknown.
      RankingRow(ranking: _ranking(4, 4)),
    ];
    List<int> ids(List<RankingRow> r) => [for (final x in r) x.teamId];

    test('rank ascending by default, reversed on request', () {
      expect(ids(RankingRow.sort(rows.reversed, RankingSort.rank)),
          [1, 2, 3, 4]);
      expect(ids(RankingRow.sort(rows, RankingSort.rank, reversed: true)),
          [4, 3, 2, 1]);
    });

    test('stats sort best first; a team with no data always sinks', () {
      expect(ids(RankingRow.sort(rows, RankingSort.opr)), [2, 1, 3, 4]);
      expect(ids(RankingRow.sort(rows, RankingSort.ccwm)), [3, 1, 2, 4]);
      expect(ids(RankingRow.sort(rows, RankingSort.trueSkill)), [3, 1, 2, 4]);
      expect(ids(RankingRow.sort(rows, RankingSort.opr, reversed: true)),
          [3, 1, 2, 4]);
    });

    test('DPR (points allowed) puts the best defence first', () {
      expect(ids(RankingRow.sort(rows, RankingSort.dpr)), [3, 1, 2, 4]);
    });

    test('win% counts ties as half and orders by it', () {
      final tie = RankingRow(ranking: _ranking(5, 5, w: 1, l: 0, t: 2));
      expect(tie.winPct, closeTo(2 / 3, 1e-9));
      expect(ids(RankingRow.sort([...rows, tie], RankingSort.winPct)),
          [1, 2, 5, 3, 4]);
    });

    test('equal keys fall back to rank, so a re-sort never shuffles ties', () {
      final a = RankingRow(ranking: _ranking(7, 7));
      final b = RankingRow(ranking: _ranking(6, 6));
      expect(ids(RankingRow.sort([a, b], RankingSort.opr)), [6, 7]);
    });

    test('assemble drops OPR for teams without a scored match', () {
      final adv = AdvancedStats({
        1: const TeamAdvancedStats(opr: 12, matches: 3),
        2: const TeamAdvancedStats(opr: 0, matches: 0),
      });
      final out = RankingRow.assemble(
          rankings: [_ranking(2, 2), _ranking(1, 1)], advanced: adv);
      expect(ids(out), [1, 2]);
      expect(out.first.opr, 12);
      expect(out.last.opr, isNull);
    });
  });

  group('columns', () {
    const cols = [
      BoardColumn('a', 'A', 50, 2),
      BoardColumn('b', 'B', 50, 0),
      BoardColumn('c', 'C', 50, 1),
    ];
    test('keeps the highest-priority columns that fit, in display order', () {
      expect([for (final c in fitColumns(cols, 120)) c.id], ['b', 'c']);
      expect([for (final c in fitColumns(cols, 200)) c.id], ['a', 'b', 'c']);
      expect(fitColumns(cols, 200, fixed: 140).map((c) => c.id), ['b']);
      expect(fitColumns(cols, 40), isEmpty);
    });
  });

  group('upsets', () {
    test('flags a winner whose pre-match chance was under the threshold', () {
      final m1 = _match(1, red: [1, 2], blue: [3, 4], redScore: 50, blueScore: 80);
      final m2 = _match(2, red: [1, 3], blue: [2, 4], redScore: 90, blueScore: 40);
      final tie = _match(3, red: [1, 4], blue: [2, 3], redScore: 60, blueScore: 60);
      final upsets = findUpsets([m1, m2, tie], {
        m1.id: 0.8, // blue won at 20%: upset
        m2.id: 0.6, // red won at 60%: expected
        tie.id: 0.9, // a tie has no winner
      });
      expect(upsets.keys, [m1.id]);
      expect(upsets[m1.id], closeTo(0.2, 1e-9));
    });

    test('a match without a pre-match probability is never guessed', () {
      final m = _match(1, red: [1, 2], blue: [3, 4], redScore: 10, blueScore: 99);
      expect(findUpsets([m], const {}), isEmpty);
    });

    test('pre-match odds never see the result of the match they price', () {
      // Two identical first matches with OPPOSITE results must get the same
      // pre-match odds: the result can only move the ratings afterwards.
      final a = _match(1, red: [1, 2], blue: [3, 4], redScore: 100, blueScore: 0);
      final b = _match(1, red: [1, 2], blue: [3, 4], redScore: 0, blueScore: 100);
      final pa = preMatchTrueSkillOdds([a])[a.id]!;
      final pb = preMatchTrueSkillOdds([b])[b.id]!;
      expect(pa, closeTo(0.5, 1e-9));
      expect(pb, closeTo(pa, 1e-12));
    });

    test('later matches learn from earlier ones, in play order', () {
      final first = _match(1, red: [1, 2], blue: [3, 4], redScore: 100, blueScore: 10);
      final second = _match(2, red: [1, 2], blue: [3, 4], redScore: 5, blueScore: 90);
      // Given in reverse: the replay must still put Q1 first.
      final odds = preMatchTrueSkillOdds([second, first]);
      expect(odds[first.id], closeTo(0.5, 1e-9));
      expect(odds[second.id]!, greaterThan(0.6),
          reason: 'red won Q1, so red is favoured before Q2');
      // ...which makes red losing Q2 an upset by the replay's own odds.
      expect(findUpsets([first, second], odds, threshold: 0.45).keys,
          [second.id]);
    });

    test('practice and elimination results never move the ratings', () {
      final practice = _match(1,
          red: [1, 2], blue: [3, 4], redScore: 200, blueScore: 0, round: 1);
      final qual = _match(1, red: [1, 2], blue: [3, 4], redScore: 1, blueScore: 0);
      final odds = preMatchTrueSkillOdds([practice, qual]);
      expect(odds[qual.id], closeTo(0.5, 1e-9));
    });

    test('season priors carried in shape the first match', () {
      final m = _match(1, red: [1, 2], blue: [3, 4], redScore: 10, blueScore: 90);
      final odds = preMatchTrueSkillOdds([m], priors: {
        1: const TrueSkillRating(mu: 40, sigma: 2),
        2: const TrueSkillRating(mu: 40, sigma: 2),
      });
      expect(odds[m.id]!, greaterThan(0.8));
      expect(findUpsets([m], odds).keys, [m.id]);
    });
  });

  group('glance', () {
    test('high score, average winning score, rounds, toss-ups, skills leader',
        () {
      final matches = [
        _match(1, red: [1, 2], blue: [3, 4], redScore: 120, blueScore: 80),
        _match(2, red: [1, 3], blue: [2, 4], redScore: 70, blueScore: 90),
        _match(3, red: [1, 4], blue: [2, 3], redScore: 50, blueScore: 50),
        _match(4, red: [1, 2], blue: [3, 4]),
        _match(5, red: [1, 3], blue: [2, 4]),
        _match(1, red: [1, 2], blue: [3, 4], round: 4),
      ];
      final g = EventGlance.compute(
        matches: matches,
        skills: [_skill(3, 'driver', 100), _skill(3, 'programming', 60),
          _skill(1, 'driver', 120)],
        rankings: [_ranking(9, 1, high: 130)],
        redWinProbability: (m) => m.matchnum == 4 ? 0.55 : 0.8,
      );
      expect(g.highScore, 130, reason: 'a ranking high score counts too');
      expect(g.averageWinningScore, closeTo((120 + 90) / 2, 1e-9));
      expect(g.tossUps, 1);
      expect(g.skillsLeader?.team.id, 3);
      expect(g.skillsLeader?.combined, 160);
      expect([for (final r in g.rounds) (r.label, r.played, r.total)], [
        ('Qualification', 3, 5),
        ('Semifinal', 0, 1),
      ]);
    });

    test('toss-up means within ten points of a coin flip', () {
      expect(EventGlance.isTossUp(0.5), isTrue);
      expect(EventGlance.isTossUp(0.41), isTrue);
      expect(EventGlance.isTossUp(0.39), isFalse);
      expect(EventGlance.isTossUp(null), isFalse);
    });
  });

  group('picks', () {
    EventForecast forecast() {
      final rng = Random(3);
      final strength = {for (var t = 1; t <= 16; t++) t: rng.nextDouble() * 30};
      final matches = <VexMatch>[];
      for (var i = 0; i < 48; i++) {
        final ids = (List.generate(16, (k) => k + 1)..shuffle(rng)).take(4).toList();
        final red = strength[ids[0]]! + strength[ids[1]]!;
        final blue = strength[ids[2]]! + strength[ids[3]]!;
        matches.add(_match(i + 1,
            red: ids.sublist(0, 2),
            blue: ids.sublist(2),
            redScore: (red * 2).round(),
            blueScore: (blue * 2).round()));
      }
      final engine = PredictionEngine.build(
          matches: matches,
          params: EngineParams.defaults,
          net: MatchNet.baseline());
      return EventForecast.build(
          engine: engine, matches: matches, rankings: const [], eventId: 1);
    }

    test('every forecast team gets a row; scores are 0–100 percentiles', () {
      final f = forecast();
      final rows = PickRow.build(
        forecast: f,
        advanced: AdvancedStats.compute(const []),
        skills: SkillsStanding.fromRuns([_skill(5, 'driver', 50)]),
      );
      expect(rows.length, f.standings.length);
      expect(rows.first.score, 100);
      expect(rows.last.score, 0);
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].score, lessThanOrEqualTo(rows[i - 1].score));
      }
      expect(rows.firstWhere((r) => r.teamId == 5).skillsCombined, 50);
      expect(rows.firstWhere((r) => r.teamId == 5).skillsRank, 1);
    });

    test('with only ratings, the pick order is the rating order', () {
      final rows = PickRow.build(
          forecast: forecast(), advanced: const AdvancedStats({}));
      final byRating = PickRow.sort(rows, PickSort.rating);
      expect([for (final r in rows) r.teamId],
          [for (final r in byRating) r.teamId]);
    });

    test('sorts by any column; projected rank ascends', () {
      final rows = PickRow.build(
          forecast: forecast(), advanced: const AdvancedStats({}));
      final byProj = PickRow.sort(rows, PickSort.projected);
      for (var i = 1; i < byProj.length; i++) {
        expect(byProj[i].projectedRank,
            greaterThanOrEqualTo(byProj[i - 1].projectedRank));
      }
      // OPR unknown for everyone here: order falls back to projected rank.
      expect([for (final r in PickRow.sort(rows, PickSort.opr)) r.teamId],
          [for (final r in byProj) r.teamId]);
    });
  });

  group('team page', () {
    test('season best combined is driver + programming at ONE event', () {
      final best = SeasonBestSkills.of([
        _skill(1, 'driver', 150, event: 1),
        _skill(1, 'programming', 20, event: 1),
        _skill(1, 'driver', 100, event: 2),
        _skill(1, 'programming', 90, event: 2),
      ]);
      expect(best?.event.id, 2);
      expect(best?.combined, 190);
      expect(best?.driver, 100);
      expect(best?.programming, 90);
      expect(SeasonBestSkills.of(const []), isNull);
    });

    test('rankings by event keep the first row per event', () {
      final a = _ranking(1, 4);
      final map = rankingsByEvent([a, _ranking(1, 9)]);
      expect(map[1]?.rank, 4);
    });

    test('field ranks by conservative rating, ties share the better rank', () {
      final ranks = fieldRanks({
        1: const TrueSkillRating(mu: 30, sigma: 2),
        2: const TrueSkillRating(mu: 30, sigma: 2),
        3: const TrueSkillRating(mu: 20, sigma: 2),
      });
      expect(ranks, {1: 1, 2: 1, 3: 3});
    });

    test('a team\'s OPR and CCWM rank within its event', () {
      final adv = AdvancedStats({
        1: const TeamAdvancedStats(opr: 30, ccwm: 2, matches: 4),
        2: const TeamAdvancedStats(opr: 40, ccwm: 8, matches: 4),
        3: const TeamAdvancedStats(opr: 10, ccwm: -5, matches: 4),
      });
      final mine = TeamEventAdvanced.of(adv, 1)!;
      expect(mine.oprRank, 2);
      expect(mine.ccwmRank, 2);
      expect(mine.teams, 3);
      expect(TeamEventAdvanced.of(adv, 99), isNull);
    });

    test('a team\'s view of a forecast: standing and its alliance', () {
      final rng = Random(9);
      final matches = [
        for (var i = 0; i < 40; i++)
          () {
            final ids =
                (List.generate(16, (k) => k + 1)..shuffle(rng)).take(4).toList();
            return _match(i + 1,
                red: ids.sublist(0, 2),
                blue: ids.sublist(2),
                redScore: ids[0] * 10,
                blueScore: ids[2] * 10);
          }(),
      ];
      final engine = PredictionEngine.build(
          matches: matches,
          params: EngineParams.defaults,
          net: MatchNet.baseline());
      final f = EventForecast.build(
          engine: engine, matches: matches, rankings: const [], eventId: 2);
      final captain = f.alliances.first.captain;
      final view = TeamForecastView.of(f, captain.teamId)!;
      expect(view.isCaptain, isTrue);
      expect(view.alliance?.seed, 1);
      expect(view.fieldSize, f.standings.length);
      expect(TeamForecastView.of(f, 999), isNull);
    });
  });

  group('field strength', () {
    // σ = 1 everywhere, so each rating's conservative value is μ − 3.
    TrueSkillRating r(double conservative) =>
        TrueSkillRating(mu: conservative + 3, sigma: 1);
    const cutoffs = SeasonCutoffs(total: 5000, top100: 30, topTenth: 20);

    test('counts the season top 100 and top 10%, inclusive of the line', () {
      final f = FieldStrength.of(
        [r(35), r(30), r(25), r(20), r(19.9), r(5)],
        cutoffs,
      )!;
      expect(f.rated, 6);
      expect(f.top100, 2);
      expect(f.topTenth, 4);
    });

    test('top-8 average takes the eight strongest only', () {
      final f = FieldStrength.of(
        [for (var i = 1; i <= 10; i++) r(i * 1.0)],
        cutoffs,
      )!;
      // 10 + 9 + … + 3 = 52, over 8.
      expect(f.top8Average, closeTo(6.5, 1e-9));
    });

    test('a field under four rated teams is too thin to call', () {
      expect(FieldStrength.of([r(30), r(25), r(20)], cutoffs), isNull);
    });

    test('a season board without a line counts no one past it', () {
      final f = FieldStrength.of(
        [r(40), r(30), r(20), r(10)],
        const SeasonCutoffs(total: 60, topTenth: 25),
      )!;
      expect(f.top100, 0);
      expect(f.topTenth, 2);
    });

    test('the top-10% line sits at a whole rank, never zero', () {
      expect(SeasonCutoffs.tenthRank(7038), 704);
      expect(SeasonCutoffs.tenthRank(4), 1);
    });
  });
}
