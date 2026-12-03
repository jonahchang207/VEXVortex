import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/forecast_service.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

/// A synthetic event: [teams] teams with latent strengths, [played] decided
/// qualification matches (stronger alliance usually wins) and [upcoming]
/// scheduled-but-unplayed ones.
({List<VexMatch> matches, PredictionEngine engine}) event({
  int teams = 32,
  int played = 90,
  int upcoming = 8,
  int seed = 4,
}) {
  final rng = Random(seed);
  final strength = {for (var t = 1; t <= teams; t++) t: rng.nextDouble() * 40};
  final base = DateTime.utc(2026, 10, 17, 14);
  final matches = <VexMatch>[];
  VexMatch make(int i, {required bool done}) {
    final ids = (List.generate(teams, (k) => k + 1)..shuffle(rng)).take(4).toList();
    final red = strength[ids[0]]! + strength[ids[1]]!;
    final blue = strength[ids[2]]! + strength[ids[3]]!;
    final redWins = rng.nextDouble() < 1 / (1 + exp(-(red - blue) / 14));
    Alliance side(String color, List<int> t, int score) => Alliance(
          color: color,
          score: done ? score : null,
          teams: [
            for (final id in t)
              AllianceTeam(team: IdInfo(id: id, name: '${1000 + id}A')),
          ],
        );
    return VexMatch(
      id: 5000 + i,
      event: const IdInfo(id: 1, name: ''),
      division: const IdInfo(id: 1, name: ''),
      round: 2,
      instance: 1,
      matchnum: i + 1,
      scheduled: base.add(Duration(minutes: 8 * i)),
      started: done ? base.add(Duration(minutes: 8 * i)) : null,
      scored: done,
      name: 'Q${i + 1}',
      alliances: [
        side('red', ids.sublist(0, 2), redWins ? 90 + rng.nextInt(40) : 40 + rng.nextInt(30)),
        side('blue', ids.sublist(2), redWins ? 40 + rng.nextInt(30) : 90 + rng.nextInt(40)),
      ],
    );
  }

  for (var i = 0; i < played; i++) {
    matches.add(make(i, done: true));
  }
  for (var i = played; i < played + upcoming; i++) {
    matches.add(make(i, done: false));
  }
  final engine = PredictionEngine.build(
    matches: matches,
    params: EngineParams.defaults,
    net: MatchNet.baseline(),
  );
  return (matches: matches, engine: engine);
}

EventForecast forecastFor(({List<VexMatch> matches, PredictionEngine engine}) e) =>
    EventForecast.build(
        engine: e.engine, matches: e.matches, rankings: const [], eventId: 1);

void main() {
  group('alliance selection', () {
    test('an event with fewer than 12 teams projects no alliances', () {
      expect(forecastFor(event(teams: 10, played: 40)).alliances, isEmpty);
    });

    test('alliance count follows the field (a captain per four teams, max 8)', () {
      expect(EventForecast.allianceCountFor(11), 0);
      expect(EventForecast.allianceCountFor(12), 3);
      expect(EventForecast.allianceCountFor(24), 6);
      expect(EventForecast.allianceCountFor(32), 8);
      expect(EventForecast.allianceCountFor(80), 8);
    });

    test('no team appears twice, and every alliance has two distinct teams', () {
      final f = forecastFor(event());
      final ids = [
        for (final a in f.alliances) ...[a.captain.teamId, a.partner.teamId],
      ];
      expect(ids.length, f.alliances.length * 2);
      expect(ids.toSet().length, ids.length);
    });

    test('captains are taken in projected-rank order', () {
      final f = forecastFor(event());
      final ranks = [for (final a in f.alliances) a.captain.projectedRank];
      expect(ranks, orderedEquals([...ranks]..sort()));
      // The first captain is the projected #1 seed.
      expect(f.alliances.first.captain.projectedRank, 1);
    });

    test('a captain picks the best-rated team left, not the next-ranked one', () {
      final f = forecastFor(event());
      final first = f.alliances.first;
      final chosen = {
        for (final a in f.alliances) ...[a.captain.teamId, a.partner.teamId],
      };
      // Nobody not picked at all out-rates the very first partner: they took
      // the best available.
      final unpicked =
          f.standings.where((t) => !chosen.contains(t.teamId)).toList();
      for (final t in unpicked) {
        expect(first.partner.rating, greaterThanOrEqualTo(t.rating));
      }
    });
  });

  group('bracket odds', () {
    for (final teams in [12, 16, 20, 24, 28, 32]) {
      test('title odds sum to exactly 1 with $teams teams '
          '(${EventForecast.allianceCountFor(teams)} alliances, byes included)', () {
        final f = forecastFor(event(teams: teams, played: teams * 3));
        expect(f.alliances.length, EventForecast.allianceCountFor(teams));
        final sum = f.alliances.fold(0.0, (a, b) => a + b.titleOdds);
        expect(sum, closeTo(1.0, 1e-9));
        // Two teams reach every final, so finals odds sum to 2.
        final finals = f.alliances.fold(0.0, (a, b) => a + b.finalsOdds);
        expect(finals, closeTo(2.0, 1e-9));
        for (final a in f.alliances) {
          expect(a.titleOdds, inInclusiveRange(0.0, 1.0));
          expect(a.titleOdds, lessThanOrEqualTo(a.finalsOdds + 1e-12));
        }
      });
    }

    test('the strongest alliance is a better bet than the weakest', () {
      final f = forecastFor(event(played: 120));
      final byStrength = [...f.alliances]
        ..sort((a, b) => b.strength.compareTo(a.strength));
      expect(byStrength.first.titleOdds, greaterThan(byStrength.last.titleOdds));
    });

    test('odds are exact, so a rebuild gives identical numbers', () {
      final a = forecastFor(event());
      final b = forecastFor(event());
      expect([for (final x in a.alliances) x.titleOdds],
          orderedEquals([for (final x in b.alliances) x.titleOdds]));
    });
  });

  group('informative gate', () {
    test('a schedule with almost no results is not a forecast', () {
      // One match played, no skills: nearly every team sits at the default
      // rating, so the "odds" would be bracket seeding alone.
      expect(forecastFor(event(teams: 20, played: 1, upcoming: 19)).informative,
          isFalse);
    });

    test('enough results make it informative', () {
      expect(forecastFor(event(played: 90)).informative, isTrue);
    });
  });

  group('standings and upcoming matches', () {
    test('standings are ordered by projected rank, 1..n', () {
      final f = forecastFor(event());
      expect([for (final t in f.standings) t.projectedRank],
          orderedEquals(List.generate(f.standings.length, (i) => i + 1)));
    });

    test('upcoming matches are unplayed, in schedule order, capped', () {
      final f = forecastFor(event(upcoming: 12));
      expect(f.upcoming.length, 6);
      expect(f.upcoming.every((u) => !u.match.hasResult), isTrue);
      final times = [for (final u in f.upcoming) u.match.scheduled!];
      expect(times, orderedEquals([...times]..sort()));
      for (final u in f.upcoming) {
        expect(u.redWinProbability, inExclusiveRange(0.0, 1.0));
      }
    });

    test('no eliminations are reported for a qualification-only event', () {
      expect(forecastFor(event()).eliminationsPlayed, 0);
    });

    test('played/total counts match the input', () {
      final f = forecastFor(event(played: 90, upcoming: 8));
      expect(f.matchesPlayed, 90);
      expect(f.matchesTotal, 98);
    });
  });

  group('rank simulation', () {
    test('every team gets odds; #1-seed odds sum to 1, captain odds to the spots', () {
      final f = forecastFor(event(played: 60, upcoming: 40));
      expect(f.standings.every((t) => t.odds != null), isTrue);
      final first = f.standings.fold(0.0, (a, t) => a + t.odds!.first);
      expect(first, closeTo(1.0, 1e-9));
      final captains = f.standings.fold(0.0, (a, t) => a + t.odds!.captain);
      expect(captains, closeTo(f.captainSpots.toDouble(), 1e-9));
      for (final t in f.standings) {
        expect(t.odds!.likelyBest, lessThanOrEqualTo(t.odds!.likelyWorst));
        expect(t.odds!.first, inInclusiveRange(0.0, 1.0));
      }
    });

    test('with nothing left to play the outcome is certain', () {
      final f = forecastFor(event(played: 90, upcoming: 0));
      final certain = f.standings.where((t) => t.odds!.first == 1.0).toList();
      expect(certain.length, 1);
      for (final t in f.standings) {
        expect(t.odds!.likelyBest, t.odds!.likelyWorst);
      }
    });

    test('seeded: the same event state gives the same odds', () {
      final a = forecastFor(event(played: 60, upcoming: 40));
      final b = forecastFor(event(played: 60, upcoming: 40));
      expect([for (final t in a.standings) t.odds!.first],
          orderedEquals([for (final t in b.standings) t.odds!.first]));
    });
  });

  group('ModelRecord', () {
    test('counts decisive matches the pre-match pick got right', () {
      final r = ModelRecord.fromRows([
        {'pre_red_win_prob': 0.7, 'red_score': 100, 'blue_score': 50}, // right
        {'pre_red_win_prob': 0.7, 'red_score': 50, 'blue_score': 100}, // wrong
        {'pre_red_win_prob': 0.3, 'red_score': 50, 'blue_score': 100}, // right
        {'pre_red_win_prob': 0.6, 'red_score': 80, 'blue_score': 80}, // tie: skipped
        {'pre_red_win_prob': null, 'red_score': 80, 'blue_score': 10}, // no pick
      ]);
      expect(r.total, 3);
      expect(r.correct, 2);
      expect(r.accuracy, closeTo(2 / 3, 1e-12));
    });

    test('an empty record has zero accuracy rather than NaN', () {
      expect(const ModelRecord(0, 0).accuracy, 0);
    });
  });

  group('pre-schedule forecast', () {
    EventForecast pre({int teams = 24, int rated = 24, int seed = 1}) {
      final priors = <int, TrueSkillRating>{
        for (var i = 1; i <= rated; i++)
          i: TrueSkillRating(mu: 15.0 + i, sigma: 4),
      };
      final engine = PredictionEngine.build(
        matches: const [],
        skills: const [],
        priorRatings: priors,
        priorPlayed: {for (final id in priors.keys) id: 10},
        params: EngineParams.defaults,
        net: MatchNet.baseline(),
      );
      return EventForecast.buildPreSchedule(
        engine: engine,
        teams: [for (var i = 1; i <= teams; i++) (i, 'T$i')],
        eventId: 900 + seed,
        beta: EngineParams.defaults.beta,
      );
    }

    test('ranks the field by season form, with consistent odds', () {
      final f = pre();
      expect(f.preSchedule, isTrue);
      expect(f.informative, isTrue);
      expect(f.standings.length, 24);
      // Team 24 has the best season form; it should project near the top.
      expect(f.standings.first.teamId, greaterThanOrEqualTo(20));
      expect(f.standings.last.teamId, lessThanOrEqualTo(5));
      expect(f.standings.fold(0.0, (a, t) => a + t.odds!.first),
          closeTo(1.0, 1e-9));
      expect(f.standings.fold(0.0, (a, t) => a + t.odds!.captain),
          closeTo(f.captainSpots.toDouble(), 1e-9));
      expect(f.alliances.length, EventForecast.allianceCountFor(24));
      expect(f.alliances.fold(0.0, (a, x) => a + x.titleOdds),
          closeTo(1.0, 1e-9));
      for (final t in f.standings) {
        expect(t.currentRank, isNull);
      }
    });

    test('seeded: the same field gives the same forecast', () {
      final a = pre(), b = pre();
      expect([for (final t in a.standings) t.teamId],
          orderedEquals([for (final t in b.standings) t.teamId]));
    });

    test('mostly unrated field is not informative', () {
      final f = pre(teams: 24, rated: 3);
      expect(f.ratedTeams, 3);
      expect(f.informative, isFalse);
    });

    test('a field too small to play 2v2 yields no standings', () {
      expect(pre(teams: 3, rated: 3).standings, isEmpty);
    });
  });
}
