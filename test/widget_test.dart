import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/season.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/providers/leaderboard_providers.dart';
import 'package:vex_vortex/services/advanced_stats.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/utils/fuzzy.dart';
import 'package:vex_vortex/utils/greetings.dart';
import 'package:vex_vortex/utils/trueskill.dart';

VexMatch _match(
  int id, {
  required List<int> red,
  required List<int> blue,
  int? redScore,
  int? blueScore,
  int round = 2,
}) =>
    VexMatch.fromJson({
      'id': id,
      'round': round,
      'instance': 1,
      'matchnum': id,
      'scored': redScore != null,
      'name': 'Q$id',
      'alliances': [
        {
          'color': 'red',
          'score': redScore,
          'teams': [
            for (final t in red)
              {'team': {'id': t, 'name': 'T$t'}},
          ],
        },
        {
          'color': 'blue',
          'score': blueScore,
          'teams': [
            for (final t in blue)
              {'team': {'id': t, 'name': 'T$t'}},
          ],
        },
      ],
    });

Ranking _ranking(
  int teamId,
  int rank,
  int wp, {
  double? avgPoints,
  int wins = 0,
  int losses = 0,
  int ap = 0,
  int sp = 0,
}) =>
    Ranking.fromJson({
      'id': teamId,
      'rank': rank,
      'team': {'id': teamId, 'name': 'T$teamId'},
      'wp': wp,
      'wins': wins,
      'losses': losses,
      'ap': ap,
      'sp': sp,
      'average_points': avgPoints,
    });

void main() {
  group('ApiKeyRotator', () {
    test('round-robins and skips header/placeholder rows', () {
      final r = ApiKeyRotator()
        ..loadFromString('key\nAAA\nBBB\nREPLACE_ME_WITH_REAL_KEY_1\nCCC\n');
      expect(r.keyCount, 3);
      expect(r.nextKey(), 'AAA');
      expect(r.nextKey(), 'BBB');
      expect(r.nextKey(), 'CCC');
      expect(r.nextKey(), 'AAA');
    });

    test('benches rate-limited keys', () {
      final r = ApiKeyRotator()..loadFromString('AAA\nBBB');
      expect(r.nextKey(), 'AAA');
      r.reportRateLimited('BBB');
      expect(r.nextKey(), 'AAA'); // BBB cooling, rotation wraps back
    });

    test('a 401-revoked key leaves rotation for good', () {
      final r = ApiKeyRotator()..loadFromString('AAA\nBBB\nCCC');
      r.reportRevoked('BBB');
      expect(r.liveKeyCount, 2);
      // BBB never comes back round, however many times we rotate — unlike a
      // cooldown, a rejected key would just burn a request each time.
      final handed = [for (var i = 0; i < 6; i++) r.nextKey()];
      expect(handed, everyElement(isNot('BBB')));
      expect(handed.toSet(), {'AAA', 'CCC'});
    });

    test('every key revoked is indistinguishable from having none', () {
      final r = ApiKeyRotator()..loadFromString('AAA\nBBB');
      r
        ..reportRevoked('AAA')
        ..reportRevoked('BBB');
      expect(r.nextKey(), isNull);
      expect(r.liveKeyCount, 0);
    });
  });

  // The query goes straight into a PostgREST filter expression, which is a
  // parsed mini-language, not a bound parameter: `,` `(` `)` `"` restructure
  // the filter, and `%` `_` `*` `\` are wildcards that silently widen it.
  group('SupabaseService.sanitizeFilterTerm', () {
    test('ordinary queries pass through untouched', () {
      expect(SupabaseService.sanitizeFilterTerm('lobster bowl'),
          'lobster bowl');
      expect(SupabaseService.sanitizeFilterTerm('  1698V  '), '1698V');
    });

    test('strips the characters that restructure an or() filter', () {
      // Without this, the term below closes the ilike and appends a filter
      // of the attacker's choosing to the same or() group.
      final term = SupabaseService.sanitizeFilterTerm(
          'x,id.gt.0,team_name.ilike.*');
      expect(term, isNot(contains(',')));
      expect(term, isNot(contains('*')));
      expect(term, isNot(contains('(')));
      expect(term, isNot(contains(')')));
      expect(term, isNot(contains('"')));
    });

    test('strips LIKE wildcards so a query matches only what was typed', () {
      for (final wildcard in ['%', '_', r'\']) {
        expect(SupabaseService.sanitizeFilterTerm('a${wildcard}b'),
            isNot(contains(wildcard)));
      }
    });

    test('a query of pure metacharacters collapses to empty', () {
      // Callers must short-circuit on this rather than run `ilike '%%'`,
      // which would return the whole table.
      expect(SupabaseService.sanitizeFilterTerm('%%%'), isEmpty);
      expect(SupabaseService.sanitizeFilterTerm('  ,,()  '), isEmpty);
    });
  });

  group('SkillsStanding', () {
    test('aggregates best driver + programming per team', () {
      final runs = [
        SkillRun.fromJson({
          'id': 1,
          'team': {'id': 10, 'name': '1698V'},
          'event': {'id': 1, 'name': 'E'},
          'type': 'driver',
          'score': 50,
          'attempts': 2,
        }),
        SkillRun.fromJson({
          'id': 2,
          'team': {'id': 10, 'name': '1698V'},
          'event': {'id': 1, 'name': 'E'},
          'type': 'programming',
          'score': 70,
          'attempts': 1,
        }),
        SkillRun.fromJson({
          'id': 3,
          'team': {'id': 10, 'name': '1698V'},
          'event': {'id': 1, 'name': 'E'},
          'type': 'driver',
          'score': 40,
          'attempts': 1,
        }),
      ];
      final standings = SkillsStanding.fromRuns(runs);
      expect(standings, hasLength(1));
      expect(standings.first.driverBest, 50);
      expect(standings.first.programmingBest, 70);
      expect(standings.first.combined, 120);
    });
  });

  group('Season.shortName', () {
    test('takes the game name after the colon', () {
      expect(
        const Season(id: 1, name: 'V5RC 2026-2027: Override').shortName,
        'Override',
      );
      expect(
        const Season(id: 2, name: 'VRC 2024-2025: High Stakes').shortName,
        'High Stakes',
      );
    });

    test('strips program/year noise when there is no colon', () {
      expect(
        const Season(id: 3, name: '2026-2027 VEX V5 Robotics Competition Override')
            .shortName,
        'Override',
      );
    });

    test('falls back to the full name when nothing usable remains', () {
      expect(const Season(id: 4, name: 'V5RC 2026-2027').shortName,
          'V5RC 2026-2027');
    });
  });

  group('Fuzzy.score', () {
    test('full phrase substring is a perfect match', () {
      expect(
        Fuzzy.score('lobster bowl',
            'Maine Lobster Bowl — V5RC Signature Event'),
        1,
      );
    });

    test('all tokens present out of order still match strongly', () {
      expect(
        Fuzzy.score('bowl lobster', 'Maine Lobster Bowl Signature Event'),
        greaterThanOrEqualTo(0.8),
      );
    });

    test('tolerates a one-letter typo', () {
      expect(
        Fuzzy.score('lobstr bowl', 'Maine Lobster Bowl Signature Event'),
        greaterThanOrEqualTo(0.7),
      );
    });

    test('unrelated text does not match', () {
      expect(Fuzzy.score('lobster bowl', 'Kalahari Classic HS Division'), 0);
      expect(Fuzzy.score('', 'anything'), 0);
    });
  });

  group('TrueSkill', () {
    test('gaussian helpers are sane', () {
      expect(TrueSkill.cdf(0), closeTo(0.5, 1e-6));
      expect(TrueSkill.cdf(1.96), closeTo(0.975, 1e-3));
      expect(TrueSkill.inverseCdf(0.975), closeTo(1.96, 1e-2));
    });

    test('new team starts at conservative 0 (mu 25, sigma 25/3)', () {
      const r = TrueSkillRating();
      expect(r.mu, 25);
      expect(r.conservative, closeTo(0, 1e-9));
    });

    test('winners gain mu, losers lose it, everyone gets more certain', () {
      const fresh = [TrueSkillRating(), TrueSkillRating()];
      final (winners, losers) = TrueSkill.rateTwoTeams(fresh, fresh);
      expect(winners.first.mu, greaterThan(25));
      expect(losers.first.mu, lessThan(25));
      expect(winners.first.sigma, lessThan(25 / 3));
      expect(losers.first.sigma, lessThan(25 / 3));
    });

    test('a draw between equals barely moves mu', () {
      const fresh = [TrueSkillRating(), TrueSkillRating()];
      final (a, b) = TrueSkill.rateTwoTeams(fresh, fresh, draw: true);
      expect(a.first.mu, closeTo(25, 0.01));
      expect(b.first.mu, closeTo(25, 0.01));
      expect(a.first.sigma, lessThan(25 / 3));
    });

    test('win probability favors the higher-rated alliance', () {
      const strong = [
        TrueSkillRating(mu: 30, sigma: 3),
        TrueSkillRating(mu: 29, sigma: 3),
      ];
      const weak = [
        TrueSkillRating(mu: 21, sigma: 3),
        TrueSkillRating(mu: 20, sigma: 3),
      ];
      expect(TrueSkill.winProbability(strong, weak), greaterThan(0.8));
      expect(TrueSkill.winProbability(weak, strong), lessThan(0.2));
      expect(TrueSkill.winProbability(strong, strong), closeTo(0.5, 1e-9));
    });
  });

  group('AdvancedStats (OPR/DPR/CCWM/EPA)', () {
    List<VexMatch> corpus() => [
          // Team 1 dominates every pairing; team 4 is weakest.
          _match(1, red: [1, 2], blue: [3, 4], redScore: 80, blueScore: 20),
          _match(2, red: [1, 3], blue: [2, 4], redScore: 70, blueScore: 35),
          _match(3, red: [1, 4], blue: [2, 3], redScore: 60, blueScore: 45),
          _match(4, red: [2, 3], blue: [1, 4], redScore: 40, blueScore: 65),
          _match(5, red: [3, 4], blue: [1, 2], redScore: 25, blueScore: 85),
        ];

    test('OPR attributes offense to the dominant team', () {
      final stats = AdvancedStats.compute(corpus());
      expect(stats.of(1).opr, greaterThan(stats.of(3).opr));
      expect(stats.of(1).opr, greaterThan(stats.of(4).opr));
    });

    test('CCWM is positive for the carry, negative for the anchor', () {
      final stats = AdvancedStats.compute(corpus());
      expect(stats.of(1).ccwm, greaterThan(0));
      expect(stats.of(4).ccwm, lessThan(stats.of(1).ccwm));
    });

    test('EPA converges toward true contribution ordering', () {
      final stats = AdvancedStats.compute(corpus());
      expect(stats.of(1).epa, greaterThan(stats.of(4).epa));
      expect(stats.of(1).matches, 5);
    });

    test('empty input yields empty stats', () {
      expect(AdvancedStats.compute(const []).byTeam, isEmpty);
    });
  });

  group('teamNamesKey', () {
    // The batch-name lookup is cached per key, so the key must identify the
    // SET of teams. When it depended on order, every re-sort of the skills
    // board re-fetched 100 names the app already had.
    test('is stable under reordering and duplicates', () {
      expect(teamNamesKey([3, 1, 2]), teamNamesKey([1, 2, 3]));
      expect(teamNamesKey([5, 5, 5]), teamNamesKey([5]));
    });

    test('drops unusable ids and stays empty when nothing is left', () {
      expect(teamNamesKey([0, -4, 7]), '7');
      expect(teamNamesKey(const <int>[]), isEmpty);
      expect(teamNamesKey([0]), isEmpty);
    });
  });

  group('qualification-only rating', () {
    // The defect this guards: rating practice scrimmages and hand-picked
    // elimination alliances is what made this board disagree with every
    // other VEX rating system below the very top. Both replay paths
    // (PredictionEngine's TrueSkill pass, AdvancedStats' OPR solve) must
    // ignore every round but 2.
    test('VexMatch.isQualification accepts only round 2', () {
      expect(_match(1, red: [1], blue: [2], round: 1).isQualification, isFalse);
      expect(_match(2, red: [1], blue: [2], round: 2).isQualification, isTrue);
      for (final elim in [3, 4, 5, 6]) {
        expect(
          _match(3, red: [1], blue: [2], round: elim).isQualification,
          isFalse,
          reason: 'round $elim is an elimination match',
        );
      }
    });

    test('practice and elimination results do not move ratings', () {
      // Identical blowouts, but every one is a non-qualification round —
      // so the engine must come out with nothing learned at all.
      final engine = PredictionEngine.build(matches: [
        _match(1, red: [1, 2], blue: [3, 4],
            redScore: 200, blueScore: 0, round: 1),
        _match(2, red: [1, 2], blue: [3, 4],
            redScore: 200, blueScore: 0, round: 3),
        _match(3, red: [1, 2], blue: [3, 4],
            redScore: 200, blueScore: 0, round: 5),
      ]);
      expect(engine.ratingOf(1), engine.ratingOf(3),
          reason: 'no qualification evidence exists, so 1 and 3 are equal');
      expect(engine.hasSignal, isFalse);
    });

    test('the same blowouts in quals DO move ratings', () {
      // Control for the test above: identical data, round 2, must learn.
      final engine = PredictionEngine.build(matches: [
        _match(1, red: [1, 2], blue: [3, 4], redScore: 200, blueScore: 0),
        _match(2, red: [1, 2], blue: [3, 4], redScore: 200, blueScore: 0),
        _match(3, red: [1, 2], blue: [3, 4], redScore: 200, blueScore: 0),
      ]);
      expect(engine.ratingOf(1), greaterThan(engine.ratingOf(3)));
    });

    test('AdvancedStats ignores non-qualification matches', () {
      final elimsOnly = AdvancedStats.compute([
        _match(1, red: [1, 2], blue: [3, 4],
            redScore: 150, blueScore: 10, round: 4),
      ]);
      expect(elimsOnly.of(1).opr, 0,
          reason: 'an elimination-only corpus yields no OPR');
    });
  });

  group('PredictionEngine', () {
    test('winners rate above losers and are favored in rematches', () {
      // Teams 1&2 beat 3&4 three times running.
      final engine = PredictionEngine.build(matches: [
        _match(1, red: [1, 2], blue: [3, 4], redScore: 80, blueScore: 40),
        _match(2, red: [3, 4], blue: [1, 2], redScore: 35, blueScore: 90),
        _match(3, red: [1, 2], blue: [3, 4], redScore: 70, blueScore: 30),
        _match(4, red: [5, 6], blue: [7, 8], redScore: 50, blueScore: 50),
      ]);
      expect(engine.ratingOf(1), greaterThan(engine.ratingOf(3)));
      final p = engine.redWinProbability(
        _match(9, red: [1, 2], blue: [3, 4]),
      );
      expect(p, isNotNull);
      expect(p!, greaterThan(0.6));
    });

    test('even matchup sits near 50%', () {
      final engine = PredictionEngine.build(matches: [
        _match(1, red: [1, 2], blue: [3, 4], redScore: 60, blueScore: 60),
        _match(2, red: [1, 3], blue: [2, 4], redScore: 55, blueScore: 55),
        _match(3, red: [1, 4], blue: [2, 3], redScore: 45, blueScore: 45),
        _match(4, red: [2, 3], blue: [1, 4], redScore: 50, blueScore: 50),
      ]);
      final p = engine.redWinProbability(
        _match(9, red: [1, 2], blue: [3, 4]),
      );
      expect(p, closeTo(0.5, 0.08));
    });

    test('projection promotes the stronger team over remaining schedule', () {
      final played = [
        _match(1, red: [1, 2], blue: [3, 4], redScore: 90, blueScore: 30),
        _match(2, red: [1, 3], blue: [2, 4], redScore: 85, blueScore: 40),
        _match(3, red: [1, 4], blue: [2, 3], redScore: 88, blueScore: 35),
        _match(4, red: [2, 4], blue: [1, 3], redScore: 30, blueScore: 80),
      ];
      // Team 1 has won everything but currently sits below team 2 on WPs;
      // it still has unplayed matches against weak opposition.
      final remaining = [
        _match(5, red: [1, 4], blue: [2, 3]),
        _match(6, red: [1, 3], blue: [2, 4]),
      ];
      final engine = PredictionEngine.build(matches: played);
      final projections = engine.projectQualification(
        matches: [...played, ...remaining],
        rankings: [
          _ranking(2, 1, 6),
          _ranking(1, 2, 6),
          _ranking(3, 3, 4),
          _ranking(4, 4, 2),
        ],
      );
      final first = projections.first;
      expect(first.teamId, 1);
      expect(first.projectedRank, 1);
      expect(first.expectedWp, greaterThan(6));
    });

    test('no signal without data', () {
      final engine = PredictionEngine.build(matches: const []);
      expect(engine.hasSignal, isFalse);
    });

    test('ranking stats create a favorite before any matches are scored', () {
      // No scored matches — only rankings stats (avg points, AP) exist.
      final engine = PredictionEngine.build(
        matches: const [],
        rankings: [
          _ranking(1, 1, 8,
              avgPoints: 95, wins: 4, ap: 24, sp: 200),
          _ranking(2, 2, 8,
              avgPoints: 90, wins: 4, ap: 20, sp: 180),
          _ranking(3, 7, 2,
              avgPoints: 45, wins: 1, losses: 3, ap: 4, sp: 90),
          _ranking(4, 8, 2,
              avgPoints: 40, wins: 1, losses: 3, ap: 2, sp: 80),
        ],
      );
      expect(engine.hasSignal, isTrue);
      final p = engine.redWinProbability(
        _match(9, red: [1, 2], blue: [3, 4]),
      );
      expect(p, isNotNull);
      expect(p!, greaterThan(0.6));
      // The stat layer fades once TrueSkill is confident: a low-sigma team
      // keeps almost none of the offset.
      expect(engine.ratingOf(1), greaterThan(engine.ratingOf(3)));
    });
  });

  test('greetings picks the right pool per hour', () {
    expect(
      Greetings.forNow(now: DateTime(2026, 1, 1, 8)),
      isNotEmpty,
    );
    expect(
      Greetings.forNow(now: DateTime(2026, 1, 1, 23)),
      isNotEmpty,
    );
  });
}
