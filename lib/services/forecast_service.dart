import 'dart:math';

import '../models/match.dart';
import '../models/id_info.dart';
import '../models/ranking.dart';
import '../utils/trueskill.dart';
import 'prediction_service.dart';

/// How a team's final qualification rank is distributed, from simulating every
/// remaining qualification match many times with the model's probabilities.
class RankOdds {
  /// P(finishing as the #1 seed).
  final double first;

  /// P(finishing inside the alliance-captain spots); 0 when the event is too
  /// small to have eliminations.
  final double captain;

  /// 10th-90th percentile of the final rank: "likely #best-#worst".
  final int likelyBest;
  final int likelyWorst;
  final double meanRank;

  const RankOdds({
    required this.first,
    required this.captain,
    required this.likelyBest,
    required this.likelyWorst,
    required this.meanRank,
  });
}

/// One team in an event forecast.
class ForecastTeam {
  final int teamId;
  final String number;
  final int? currentRank;
  final int projectedRank;

  /// Expected qualification win points at the end of qualifications.
  final double expectedWp;

  /// Effective rating (TrueSkill μ plus the stat layer) — what predictions use.
  final double rating;
  final double sigma;

  /// Simulated rank distribution (null before it is computed).
  final RankOdds? odds;

  const ForecastTeam({
    required this.teamId,
    required this.number,
    required this.currentRank,
    required this.projectedRank,
    required this.expectedWp,
    required this.rating,
    required this.sigma,
    this.odds,
  });

  ForecastTeam withOdds(RankOdds o) => ForecastTeam(
        teamId: teamId,
        number: number,
        currentRank: currentRank,
        projectedRank: projectedRank,
        expectedWp: expectedWp,
        rating: rating,
        sigma: sigma,
        odds: o,
      );

  /// Positive = projected to finish higher than they stand now.
  int? get rankChange =>
      currentRank == null ? null : currentRank! - projectedRank;
}

/// A projected elimination alliance: a captain and the partner they would
/// most plausibly pick.
class ForecastAlliance {
  final int seed; // 1-based
  final ForecastTeam captain;
  final ForecastTeam partner;

  /// Captain + partner effective ratings.
  final double strength;

  /// Chance this alliance wins the whole bracket / reaches the finals.
  final double titleOdds;
  final double finalsOdds;

  const ForecastAlliance({
    required this.seed,
    required this.captain,
    required this.partner,
    required this.strength,
    required this.titleOdds,
    required this.finalsOdds,
  });
}

class UpcomingMatch {
  final VexMatch match;
  final double redWinProbability;
  const UpcomingMatch(this.match, this.redWinProbability);
}

/// The model's track record at one event, from the server's frozen
/// pre-match predictions.
class ModelRecord {
  final int correct;
  final int total;
  const ModelRecord(this.correct, this.total);
  double get accuracy => total == 0 ? 0 : correct / total;

  /// [rows] are `{pre_red_win_prob, red_score, blue_score}`. Draws are skipped:
  /// a tie has no winner to be right about.
  factory ModelRecord.fromRows(Iterable<Map<String, dynamic>> rows) {
    var correct = 0, total = 0;
    for (final r in rows) {
      final p = (r['pre_red_win_prob'] as num?)?.toDouble();
      final rs = (r['red_score'] as num?)?.toInt();
      final bs = (r['blue_score'] as num?)?.toInt();
      if (p == null || rs == null || bs == null || rs == bs) continue;
      total++;
      if ((p > 0.5) == (rs > bs)) correct++;
    }
    return ModelRecord(correct, total);
  }
}

/// Everything the Forecast tab shows, computed from the same
/// [PredictionEngine] the match win-bars use — so a number here can never
/// disagree with a number there.
class EventForecast {
  final List<ForecastTeam> standings; // by projected rank
  final List<ForecastAlliance> alliances; // by seed
  final List<UpcomingMatch> upcoming;
  final int matchesPlayed;
  final int matchesTotal;

  /// How many alliance captains the simulation counted for [RankOdds.captain].
  final int captainSpots;

  /// Elimination matches (round 3+) already played — the alliances and
  /// bracket projected here then describe what was EXPECTED going in, not
  /// what is happening.
  final int eliminationsPlayed;

  /// False when the model knows next to nothing about this field — a schedule
  /// with no results and no skills leaves every team at the default rating, so
  /// "title odds" would only be the bracket's seeding in disguise. The tab then
  /// says so instead of presenting empty numbers as a forecast.
  final bool informative;

  /// True when no schedule is published yet: the registered teams are ranked
  /// by season form and the odds come from simulating random schedules of
  /// [assumedMatches] qualification matches per team.
  final bool preSchedule;
  final int assumedMatches;

  /// Teams with a season rating (pre-schedule mode); the rest are unknowns.
  final int ratedTeams;

  const EventForecast({
    required this.standings,
    required this.alliances,
    required this.upcoming,
    required this.matchesPlayed,
    required this.matchesTotal,
    this.eliminationsPlayed = 0,
    this.informative = true,
    this.captainSpots = 0,
    this.preSchedule = false,
    this.assumedMatches = 0,
    this.ratedTeams = 0,
  });

  ForecastAlliance? get favorite {
    if (alliances.isEmpty) return null;
    return alliances.reduce((a, b) => a.titleOdds >= b.titleOdds ? a : b);
  }

  /// A forecast needs a field to forecast.
  bool get isEmpty => standings.isEmpty;

  /// How many alliances an event of [teams] teams is projected to form. Real
  /// events vary (and small leagues often skip eliminations), so this is the
  /// common shape: a captain per four teams, at most eight.
  static int allianceCountFor(int teams) =>
      teams < 12 ? 0 : (teams ~/ 4).clamp(2, 8);

  /// Qualification matches each team usually plays: about 8 at a normal
  /// one-day event, fewer when a huge field shares the fields.
  static int typicalMatchesFor(int teams) => teams > 60 ? 7 : 8;

  /// Forecast for an event whose schedule isn't published: the registered
  /// [teams] ranked by season form (the engine must carry each team's season
  /// rating as a prior). Rank odds come from [sims] RANDOM schedules — each
  /// round shuffles the field into 2v2 matches — so no single imagined
  /// schedule's luck leaks into the ranking. Win probabilities use TrueSkill's
  /// closed form (the net's other inputs are all empty before the event).
  /// Seeded per event: a refresh shows the same numbers until form changes.
  static EventForecast buildPreSchedule({
    required PredictionEngine engine,
    required List<(int, String)> teams,
    required int eventId,
    required double beta,
    int? matchesPerTeam,
    int sims = 1000,
  }) {
    final n = teams.length;
    final rounds = matchesPerTeam ?? typicalMatchesFor(n);
    final ts = [
      for (final (id, _) in teams)
        TrueSkillRating(
            mu: engine.ratingOf(id), sigma: engine.trueSkillOf(id).sigma),
    ];
    final rated = [
      for (final (id, _) in teams)
        engine.trueSkillOf(id).sigma < TrueSkill.sigma0 - 1e-9,
    ].where((r) => r).length;
    if (n < 4) {
      return EventForecast(
        standings: const [],
        alliances: const [],
        upcoming: const [],
        matchesPlayed: 0,
        matchesTotal: 0,
        informative: false,
        preSchedule: true,
        assumedMatches: rounds,
        ratedTeams: rated,
      );
    }

    final rng = Random(eventId * 7919 + 17);
    final hist = List.generate(n, (_) => List<int>.filled(n, 0));
    final wpSum = List<double>.filled(n, 0);
    final wp = List<double>.filled(n, 0);
    final perm = List<int>.generate(n, (i) => i);
    final order = List<int>.generate(n, (i) => i);
    for (var s = 0; s < sims; s++) {
      wp.fillRange(0, n, 0);
      for (var r = 0; r < rounds; r++) {
        perm.shuffle(rng);
        for (var g = 0; g + 3 < n; g += 4) {
          final a = perm[g], b = perm[g + 1], c = perm[g + 2], d = perm[g + 3];
          final p = TrueSkill.winProbability([ts[a], ts[b]], [ts[c], ts[d]],
              beta: beta);
          if (rng.nextDouble() < p) {
            wp[a] += 2;
            wp[b] += 2;
          } else {
            wp[c] += 2;
            wp[d] += 2;
          }
        }
      }
      order.sort((x, y) {
        final c = wp[y].compareTo(wp[x]);
        return c != 0 ? c : ts[y].mu.compareTo(ts[x].mu);
      });
      for (var pos = 0; pos < n; pos++) {
        hist[order[pos]][pos]++;
        wpSum[order[pos]] += wp[order[pos]];
      }
    }

    final captainSpots = allianceCountFor(n);
    final odds = _oddsFromHistogram(hist, sims, captainSpots);
    final byMean = List<int>.generate(n, (i) => i)
      ..sort((x, y) {
        final c = odds[x].meanRank.compareTo(odds[y].meanRank);
        return c != 0 ? c : ts[y].mu.compareTo(ts[x].mu);
      });
    final standings = [
      for (final (rank, i) in byMean.indexed)
        ForecastTeam(
          teamId: teams[i].$1,
          number: teams[i].$2,
          currentRank: null,
          projectedRank: rank + 1,
          expectedWp: wpSum[i] / sims,
          rating: ts[i].mu,
          sigma: ts[i].sigma,
          odds: odds[i],
        ),
    ];

    final picks = _selectAlliances(standings, captainSpots);
    final bracket = _bracketOdds(
      picks,
      (a, b) => _pairWin(engine, eventId, a, b),
    );
    return EventForecast(
      standings: standings,
      alliances: [
        for (final (i, pr) in picks.indexed)
          ForecastAlliance(
            seed: i + 1,
            captain: pr.$1,
            partner: pr.$2,
            strength: pr.$1.rating + pr.$2.rating,
            titleOdds: bracket.title[i],
            finalsOdds: bracket.finals[i],
          ),
      ],
      upcoming: const [],
      matchesPlayed: 0,
      matchesTotal: 0,
      // Season form for at least 4 teams and a quarter of the field; below
      // that the ranking is mostly unknowns sitting at the default rating.
      // (Unknowns are flagged per row, so a partly-rated field still reads
      // honestly.)
      informative: rated >= 4 && rated >= 0.25 * n,
      captainSpots: captainSpots,
      preSchedule: true,
      assumedMatches: rounds,
      ratedTeams: rated,
    );
  }

  static List<RankOdds> _oddsFromHistogram(
      List<List<int>> hist, int runs, int captainSpots) {
    final n = hist.length;
    int percentile(List<int> h, double q) {
      final target = q * runs;
      var acc = 0;
      for (var pos = 0; pos < h.length; pos++) {
        acc += h[pos];
        if (acc >= target) return pos + 1;
      }
      return h.length;
    }

    return [
      for (var i = 0; i < n; i++)
        () {
          var captain = 0, weighted = 0;
          for (var pos = 0; pos < n; pos++) {
            if (pos < captainSpots) captain += hist[i][pos];
            weighted += (pos + 1) * hist[i][pos];
          }
          return RankOdds(
            first: hist[i][0] / runs,
            captain: captainSpots == 0 ? 0 : captain / runs,
            likelyBest: percentile(hist[i], 0.10),
            likelyWorst: percentile(hist[i], 0.90),
            meanRank: weighted / runs,
          );
        }(),
    ];
  }

  static EventForecast build({
    required PredictionEngine engine,
    required List<VexMatch> matches,
    required List<Ranking> rankings,
    required int eventId,
    int upcomingCount = 6,
  }) {
    // With rankings, the engine's own projection (identical to the "proj #"
    // labels elsewhere). Before the first result there are no rankings — only
    // a schedule — so project from the schedule instead.
    final projected = rankings.isNotEmpty
        ? engine.projectQualification(matches: matches, rankings: rankings)
        : _projectFromSchedule(engine, matches);
    final baseTeams = [
      for (final p in projected)
        ForecastTeam(
          teamId: p.teamId,
          number: p.teamNumber,
          currentRank: p.currentRank,
          projectedRank: p.projectedRank,
          expectedWp: p.expectedWp,
          rating: engine.ratingOf(p.teamId),
          sigma: engine.trueSkillOf(p.teamId).sigma,
        ),
    ]..sort((a, b) => a.projectedRank.compareTo(b.projectedRank));

    final captainSpots = allianceCountFor(baseTeams.length);
    final rankOdds = _simulateRanks(
      engine: engine,
      teams: baseTeams,
      matches: matches,
      rankings: rankings,
      captainSpots: captainSpots,
      seed: eventId * 7919 + matches.where((m) => m.hasResult).length,
    );
    final teams = [
      for (final t in baseTeams)
        rankOdds[t.teamId] == null ? t : t.withOdds(rankOdds[t.teamId]!),
    ];

    final played = matches.where((m) => m.hasResult).length;
    // Real signal = about ten results, or distinct ratings for most teams
    // (which only skills scores or results produce).
    final distinctRatings =
        teams.map((t) => (t.rating * 100).round()).toSet().length;
    final informative = teams.isNotEmpty &&
        (played >= 10 || distinctRatings >= 0.6 * teams.length);

    final picks = _selectAlliances(teams, allianceCountFor(teams.length));
    final odds = _bracketOdds(
      picks,
      (a, b) => _pairWin(engine, eventId, a, b),
    );
    final alliances = [
      for (final (i, pr) in picks.indexed)
        ForecastAlliance(
          seed: i + 1,
          captain: pr.$1,
          partner: pr.$2,
          strength: pr.$1.rating + pr.$2.rating,
          titleOdds: odds.title[i],
          finalsOdds: odds.finals[i],
        ),
    ];

    final unplayed = matches
        .where((m) =>
            !m.hasResult &&
            m.red != null &&
            m.blue != null &&
            m.red!.teams.isNotEmpty &&
            m.blue!.teams.isNotEmpty)
        .toList()
      ..sort((a, b) {
        final at = a.scheduled, bt = b.scheduled;
        if (at != null && bt != null) {
          final c = at.compareTo(bt);
          if (c != 0) return c;
        }
        if (at == null && bt != null) return 1;
        if (at != null && bt == null) return -1;
        final r = a.round.compareTo(b.round);
        return r != 0 ? r : a.matchnum.compareTo(b.matchnum);
      });
    final upcoming = <UpcomingMatch>[];
    for (final m in unplayed) {
      if (upcoming.length >= upcomingCount) break;
      final p = engine.redWinProbability(m);
      if (p != null) upcoming.add(UpcomingMatch(m, p));
    }

    return EventForecast(
      standings: teams,
      alliances: alliances,
      upcoming: upcoming,
      matchesPlayed: played,
      matchesTotal: matches.length,
      eliminationsPlayed:
          matches.where((m) => m.round >= 3 && m.hasResult).length,
      informative: informative,
      captainSpots: captainSpots,
    );
  }

  /// Plays every remaining qualification match [sims] times, each a Bernoulli
  /// draw with the model's own red-win probability (2 win points to the
  /// winner), then ranks by win points with rating as the tiebreak -- the same
  /// ordering the projection uses. Seeded, so a refresh shows the same odds
  /// until a new result actually changes them.
  static Map<int, RankOdds> _simulateRanks({
    required PredictionEngine engine,
    required List<ForecastTeam> teams,
    required List<VexMatch> matches,
    required List<Ranking> rankings,
    required int captainSpots,
    required int seed,
    int sims = 2000,
  }) {
    final n = teams.length;
    if (n == 0) return const {};
    final index = {for (final (i, t) in teams.indexed) t.teamId: i};
    final rating = [for (final t in teams) t.rating];

    // Win points already banked.
    final base = List<double>.filled(n, 0);
    if (rankings.isNotEmpty) {
      for (final r in rankings) {
        final i = index[r.team.id];
        if (i != null) base[i] = r.wp.toDouble();
      }
    } else {
      for (final m in matches) {
        if (m.round != 2 || !m.hasResult || m.red == null || m.blue == null) {
          continue;
        }
        final rs = m.red!.score ?? 0, bs = m.blue!.score ?? 0;
        for (final t in m.red!.teams) {
          final i = index[t.team.id];
          if (i != null) base[i] += rs > bs ? 2 : (rs == bs ? 1 : 0);
        }
        for (final t in m.blue!.teams) {
          final i = index[t.team.id];
          if (i != null) base[i] += bs > rs ? 2 : (rs == bs ? 1 : 0);
        }
      }
    }

    // Remaining qualification matches with the model's probability.
    final remaining = <(List<int>, List<int>, double)>[];
    for (final m in matches) {
      if (m.round != 2 || m.hasResult || m.red == null || m.blue == null) {
        continue;
      }
      final p = engine.redWinProbability(m);
      if (p == null) continue;
      final red = <int>[], blue = <int>[];
      for (final t in m.red!.teams) {
        final i = index[t.team.id];
        if (i != null) red.add(i);
      }
      for (final t in m.blue!.teams) {
        final i = index[t.team.id];
        if (i != null) blue.add(i);
      }
      remaining.add((red, blue, p));
    }

    final runs = remaining.isEmpty ? 1 : sims;
    final rng = Random(seed);
    final hist = List.generate(n, (_) => List<int>.filled(n, 0));
    final wp = List<double>.filled(n, 0);
    final order = List<int>.generate(n, (i) => i);
    for (var s = 0; s < runs; s++) {
      for (var i = 0; i < n; i++) {
        wp[i] = base[i];
      }
      for (final (red, blue, p) in remaining) {
        final winners = rng.nextDouble() < p ? red : blue;
        for (final i in winners) {
          wp[i] += 2;
        }
      }
      order.sort((a, b) {
        final c = wp[b].compareTo(wp[a]);
        return c != 0 ? c : rating[b].compareTo(rating[a]);
      });
      for (var pos = 0; pos < n; pos++) {
        hist[order[pos]][pos]++;
      }
    }

    int percentile(List<int> h, double q) {
      final target = q * runs;
      var acc = 0;
      for (var pos = 0; pos < h.length; pos++) {
        acc += h[pos];
        if (acc >= target) return pos + 1;
      }
      return h.length;
    }

    final out = <int, RankOdds>{};
    for (var i = 0; i < n; i++) {
      var captain = 0, weighted = 0;
      for (var pos = 0; pos < n; pos++) {
        if (pos < captainSpots) captain += hist[i][pos];
        weighted += (pos + 1) * hist[i][pos];
      }
      out[teams[i].teamId] = RankOdds(
        first: hist[i][0] / runs,
        captain: captainSpots == 0 ? 0 : captain / runs,
        likelyBest: percentile(hist[i], 0.10),
        likelyWorst: percentile(hist[i], 0.90),
        meanRank: weighted / runs,
      );
    }
    return out;
  }

  /// Expected final standings when there are no rankings yet: win points so
  /// far (2 per win, 1 per tie) plus 2·P(win) for every qualification match
  /// still to play — the same expectation the engine uses with rankings.
  static List<ProjectedStanding> _projectFromSchedule(
      PredictionEngine engine, List<VexMatch> matches) {
    final wp = <int, double>{};
    final number = <int, String>{};
    void add(Alliance a, double points) {
      for (final t in a.teams) {
        wp.update(t.team.id, (v) => v + points, ifAbsent: () => points);
        number[t.team.id] = t.team.name;
      }
    }

    for (final m in matches) {
      if (m.round != 2 || m.red == null || m.blue == null) continue;
      final red = m.red!, blue = m.blue!;
      if (m.hasResult) {
        final rs = red.score ?? 0, bs = blue.score ?? 0;
        add(red, rs > bs ? 2 : (rs == bs ? 1 : 0));
        add(blue, bs > rs ? 2 : (rs == bs ? 1 : 0));
      } else {
        final p = engine.redWinProbability(m);
        if (p == null) {
          add(red, 0);
          add(blue, 0);
        } else {
          add(red, 2 * p);
          add(blue, 2 * (1 - p));
        }
      }
    }
    final ids = wp.keys.toList()
      ..sort((a, b) {
        final c = wp[b]!.compareTo(wp[a]!);
        return c != 0 ? c : engine.ratingOf(b).compareTo(engine.ratingOf(a));
      });
    return [
      for (final (i, id) in ids.indexed)
        ProjectedStanding(
          teamId: id,
          teamNumber: number[id] ?? '',
          currentRank: null,
          expectedWp: wp[id]!,
          projectedRank: i + 1,
          rating: engine.ratingOf(id),
        ),
    ];
  }

  /// Captains in rank order; each takes the highest-rated team still free.
  /// A captain who has already been picked is skipped — the next team up the
  /// standings becomes captain, as at a real event.
  static List<(ForecastTeam, ForecastTeam)> _selectAlliances(
      List<ForecastTeam> byRank, int count) {
    if (count == 0) return const [];
    final free = [...byRank];
    final out = <(ForecastTeam, ForecastTeam)>[];
    for (var i = 0; i < count && free.length >= 2; i++) {
      final captain = free.removeAt(0);
      var best = 0;
      for (var j = 1; j < free.length; j++) {
        if (free[j].rating > free[best].rating) best = j;
      }
      out.add((captain, free.removeAt(best)));
    }
    return out;
  }

  /// P(alliance [a] beats [b]) in one match, from the real model — and
  /// symmetrised over red/blue so the colour a hypothetical match happens to
  /// give each side can't tilt the answer.
  static double _pairWin(PredictionEngine engine, int eventId,
      (ForecastTeam, ForecastTeam) a, (ForecastTeam, ForecastTeam) b) {
    VexMatch synth((ForecastTeam, ForecastTeam) red,
            (ForecastTeam, ForecastTeam) blue) =>
        VexMatch(
          id: -1,
          event: IdInfo(id: eventId, name: ''),
          division: const IdInfo(id: 0, name: ''),
          round: 6,
          instance: 1,
          matchnum: 1,
          scored: false,
          name: 'forecast',
          alliances: [
            Alliance(color: 'red', teams: [
              for (final t in [red.$1, red.$2])
                AllianceTeam(team: IdInfo(id: t.teamId, name: t.number)),
            ]),
            Alliance(color: 'blue', teams: [
              for (final t in [blue.$1, blue.$2])
                AllianceTeam(team: IdInfo(id: t.teamId, name: t.number)),
            ]),
          ],
        );
    final ab = engine.redWinProbability(synth(a, b));
    final ba = engine.redWinProbability(synth(b, a));
    if (ab == null || ba == null) return 0.5;
    return ((ab + (1 - ba)) / 2).clamp(0.0, 1.0);
  }

  /// Exact single-elimination odds (no sampling — so the numbers don't
  /// flicker between refreshes): quarterfinals 1v8 · 4v5 · 2v7 · 3v6, then the
  /// semifinals, then a best-of-three final. Missing seeds are byes.
  static ({List<double> title, List<double> finals}) _bracketOdds(
    List<(ForecastTeam, ForecastTeam)> alliances,
    double Function((ForecastTeam, ForecastTeam), (ForecastTeam, ForecastTeam))
        pairWin,
  ) {
    final n = alliances.length;
    if (n < 2) {
      return (title: List.filled(n, n == 1 ? 1.0 : 0.0), finals: List.filled(n, 0.0));
    }
    // p[i][j] for seeds that exist.
    final p = List.generate(n, (_) => List.filled(n, 0.5));
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        final w = pairWin(alliances[i], alliances[j]);
        p[i][j] = w;
        p[j][i] = 1 - w;
      }
    }
    double series(double w, {required bool bestOfThree}) =>
        bestOfThree ? w * w * (3 - 2 * w) : w;

    // A node's result: P(seed s wins the node) for each existing seed.
    List<double> leaf(int seedIndex) {
      final d = List.filled(n, 0.0);
      if (seedIndex < n) d[seedIndex] = 1;
      return d;
    }

    List<double> play(List<double> l, List<double> r, {required bool finals}) {
      final out = List.filled(n, 0.0);
      final absentL = 1 - l.fold(0.0, (a, b) => a + b);
      final absentR = 1 - r.fold(0.0, (a, b) => a + b);
      for (var i = 0; i < n; i++) {
        if (l[i] > 0) {
          var win = absentR; // opposite side empty: a bye
          for (var j = 0; j < n; j++) {
            if (r[j] > 0) {
              win += r[j] * series(p[i][j], bestOfThree: finals);
            }
          }
          out[i] += l[i] * win;
        }
        if (r[i] > 0) {
          var win = absentL;
          for (var j = 0; j < n; j++) {
            if (l[j] > 0) {
              win += l[j] * series(p[i][j], bestOfThree: finals);
            }
          }
          out[i] += r[i] * win;
        }
      }
      return out;
    }

    // Seeds are 0-based indexes: 1v8 = 0v7, 4v5 = 3v4, 2v7 = 1v6, 3v6 = 2v5.
    final q1 = play(leaf(0), leaf(7), finals: false);
    final q2 = play(leaf(3), leaf(4), finals: false);
    final q3 = play(leaf(1), leaf(6), finals: false);
    final q4 = play(leaf(2), leaf(5), finals: false);
    final s1 = play(q1, q2, finals: false);
    final s2 = play(q3, q4, finals: false);
    final champ = play(s1, s2, finals: true);
    return (title: champ, finals: [for (var i = 0; i < n; i++) s1[i] + s2[i]]);
  }
}
