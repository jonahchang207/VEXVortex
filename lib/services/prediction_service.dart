import 'dart:math';

import '../models/match.dart';
import '../models/ranking.dart';
import '../models/skill.dart';
import '../utils/nn.dart';
import '../utils/trueskill.dart';
import 'advanced_stats.dart';
import 'engine_params.dart';

/// On-device prediction engine — no network, no model download.
///
/// Built on Microsoft TrueSkill (see `utils/trueskill.dart`), the same
/// rating system the VRC data-analysis sites run server-side. Each team is
/// seeded with a skills-based prior, then every scored match updates its
/// Gaussian rating in play order. The engine answers two questions:
///
///  1. [redWinProbability] — Bayesian win probability for any unplayed match.
///  2. [projectQualification] — expected final qualification standings:
///     current Win Points plus expected WPs from every remaining qual match,
///     ties broken by rating.
///
/// Season awareness: pass [priorMatches] (e.g. this season's matches from
/// other events) and they are rated first, so teams arrive at an event with
/// their current-season form instead of a blank slate — or, cheaper, pass
/// [priorRatings]/[priorPlayed] precomputed from those matches.
///
/// Every available stat feeds the model: TrueSkill from match results,
/// skills scores (prior), and a stat layer built from rankings — average
/// match points, autonomous points, SP, and strength of schedule (mean
/// TrueSkill of opponents actually faced). The stat layer is
/// uncertainty-weighted: it matters most early (σ high) and fades as real
/// match evidence accumulates.
class PredictionEngine {
  final Map<int, TrueSkillRating> _ratings;
  final Map<int, double> _statOffset;
  final int _scoredMatches;
  final EngineParams _params;

  /// Individual z-scored components, kept alongside the collapsed
  /// [_statOffset]: the linear blend only needs their weighted sum, but the
  /// net takes them apart so it can learn how they interact.
  final Map<int, double> _zEpa;
  final Map<int, double> _zCcwm;
  final Map<int, double> _zSos;
  final Map<int, double> _zPrior;
  final Map<int, int> _played;
  final MatchNet _net;

  // Positional: private, one call site, and named params would have to be
  // spelled `_zEpa:` to double as initializing formals.
  PredictionEngine._(
    this._ratings,
    this._statOffset,
    this._scoredMatches,
    this._params,
    this._zEpa,
    this._zCcwm,
    this._zSos,
    this._zPrior,
    this._played,
    this._net,
  );

  factory PredictionEngine.build({
    required List<VexMatch> matches,
    List<SkillRun> skills = const [],
    List<Ranking> rankings = const [],
    List<VexMatch> priorMatches = const [],
    Map<int, TrueSkillRating> priorRatings = const {},
    Map<int, int> priorPlayed = const {},
    EngineParams params = EngineParams.defaults,
    MatchNet? net,
  }) {
    final ratings = <int, TrueSkillRating>{};
    final priorZ = <int, double>{};
    final played = <int, int>{};

    // --- Skills prior: combined-score z-score shifts the starting μ. ---
    final standings = SkillsStanding.fromRuns(skills);
    if (standings.length >= 2) {
      final combined =
          standings.map((s) => s.combined.toDouble()).toList(growable: false);
      final mean = combined.reduce((a, b) => a + b) / combined.length;
      var variance = 0.0;
      for (final c in combined) {
        variance += (c - mean) * (c - mean);
      }
      final std = variance <= 0 ? 0.0 : sqrt(variance / combined.length);
      for (final s in standings) {
        final z = std < 1e-6 ? 0.0 : (s.combined - mean) / std;
        // Prior weight is learned: seeded by the offline backtest, refined
        // on-device by ModelTuner as the match corpus grows.
        priorZ[s.team.id] = z.clamp(-2.5, 2.5);
        ratings[s.team.id] = TrueSkillRating(
            mu: TrueSkill.mu0 + z.clamp(-2.5, 2.5) * params.priorScale);
      }
    }

    // --- Season form carried in from earlier events (precomputed). ---
    // The cheap form of [priorMatches]: ratings and match counts a server has
    // already accumulated from this season's earlier events, so the engine
    // need not replay (and re-solve OPR over) the whole season. A team's
    // season rating supersedes its skills-based starting point — real match
    // evidence beats a proxy — while the skills z-score stays a feature.
    for (final e in priorRatings.entries) {
      ratings[e.key] = e.value;
    }
    for (final e in priorPlayed.entries) {
      if (e.value > 0) played[e.key] = e.value;
    }

    // --- TrueSkill pass: season prior matches first, then this event. ---
    // Opponents faced are collected for the strength-of-schedule feature.
    final opponentsFaced = <int, List<int>>{};
    var count = 0;
    for (final source in [priorMatches, matches]) {
      final scored = source
          .where((m) =>
              // Quals only — see VexMatch.isQualification. Hand-picked elim
              // alliances would be counted as independent evidence.
              m.isQualification &&
              m.hasResult &&
              m.red != null &&
              m.blue != null &&
              m.red!.score != null &&
              m.blue!.score != null &&
              m.red!.teams.isNotEmpty &&
              m.blue!.teams.isNotEmpty)
          .toList()
        ..sort((a, b) {
          final at = a.started ?? a.scheduled;
          final bt = b.started ?? b.scheduled;
          if (at != null && bt != null) return at.compareTo(bt);
          return a.id.compareTo(b.id);
        });

      for (final m in scored) {
        final red = m.red!, blue = m.blue!;
        final rs = red.score!, bs = blue.score!;
        List<TrueSkillRating> of(Alliance a) => [
              for (final t in a.teams)
                ratings[t.team.id] ?? const TrueSkillRating(),
            ];
        final redRatings = of(red);
        final blueRatings = of(blue);

        final (List<TrueSkillRating> upA, List<TrueSkillRating> upB) =
            rs >= bs
                ? TrueSkill.rateTwoTeams(redRatings, blueRatings,
                    draw: rs == bs, beta: params.beta, tau: params.tau)
                : TrueSkill.rateTwoTeams(blueRatings, redRatings,
                    beta: params.beta, tau: params.tau);
        final newRed = rs >= bs ? upA : upB;
        final newBlue = rs >= bs ? upB : upA;

        for (final (i, t) in red.teams.indexed) {
          ratings[t.team.id] = newRed[i];
          played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
          opponentsFaced
              .putIfAbsent(t.team.id, () => [])
              .addAll(blue.teams.map((o) => o.team.id));
        }
        for (final (i, t) in blue.teams.indexed) {
          ratings[t.team.id] = newBlue[i];
          played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
          opponentsFaced
              .putIfAbsent(t.team.id, () => [])
              .addAll(red.teams.map((o) => o.team.id));
        }
        count++;
      }
    }

    // --- Stat layer: rankings + schedule strength, z-scored across the
    // field and blended into an uncertainty-weighted μ offset. ---
    for (final r in rankings) {
      ratings.putIfAbsent(r.team.id, () => const TrueSkillRating());
    }

    Map<int, double> zScores(Map<int, double> raw) {
      if (raw.length < 2) return const {};
      final values = raw.values.toList(growable: false);
      final mean = values.reduce((a, b) => a + b) / values.length;
      var variance = 0.0;
      for (final v in values) {
        variance += (v - mean) * (v - mean);
      }
      final std = sqrt(variance / values.length);
      if (std < 1e-9) return const {};
      return {
        for (final e in raw.entries)
          e.key: ((e.value - mean) / std).clamp(-2.5, 2.5),
      };
    }

    final avgPts = <int, double>{};
    final apRate = <int, double>{};
    final spRate = <int, double>{};
    for (final r in rankings) {
      final plays = r.wins + r.losses + r.ties;
      if (plays <= 0) continue;
      final avg = r.averagePoints ??
          (r.totalPoints != null ? r.totalPoints! / plays : null);
      if (avg != null) avgPts[r.team.id] = avg;
      apRate[r.team.id] = r.ap / plays;
      spRate[r.team.id] = r.sp / plays;
    }
    final sos = <int, double>{
      for (final e in opponentsFaced.entries)
        if (e.value.isNotEmpty)
          e.key: e.value
                  .map((id) =>
                      (ratings[id] ?? const TrueSkillRating()).mu)
                  .reduce((a, b) => a + b) /
              e.value.length,
    };

    // In-house OPR/DPR/CCWM + EPA (see advanced_stats.dart) join the layer.
    final adv = AdvancedStats.compute([...priorMatches, ...matches]);
    final epaMap = <int, double>{
      for (final e in adv.byTeam.entries)
        if (e.value.matches > 0) e.key: e.value.epa,
    };
    final ccwmMap = <int, double>{
      for (final e in adv.byTeam.entries)
        if (e.value.matches > 0) e.key: e.value.ccwm,
    };

    final zAvg = zScores(avgPts);
    final zAp = zScores(apRate);
    final zSp = zScores(spRate);
    final zSos = zScores(sos);
    final zEpa = zScores(epaMap);
    final zCcwm = zScores(ccwmMap);
    // Offense signals (avgPts/EPA/CCWM) overlap, so each carries a modest
    // weight; combined they still cap near one match-win of influence.
    final statOffset = <int, double>{
      for (final id in ratings.keys)
        id: 0.7 * (zAvg[id] ?? 0) +
            0.9 * (zEpa[id] ?? 0) +
            0.5 * (zCcwm[id] ?? 0) +
            0.6 * (zAp[id] ?? 0) +
            0.4 * (zSp[id] ?? 0) +
            0.5 * (zSos[id] ?? 0),
    };

    return PredictionEngine._(
      ratings,
      statOffset,
      count,
      params,
      zEpa,
      zCcwm,
      zSos,
      priorZ,
      played,
      net ?? MatchNet.active(),
    );
  }

  /// True when there's enough data for predictions to mean anything.
  bool get hasSignal => _scoredMatches >= 4 || _ratings.length >= 4;

  /// Effective rating: TrueSkill μ plus the stat layer, weighted by how
  /// uncertain TrueSkill still is ((σ/σ₀)² → 1 for a fresh team, → 0 as
  /// match evidence accumulates and TrueSkill earns the final word).
  TrueSkillRating _effective(int teamId) {
    final r = _ratings[teamId] ?? const TrueSkillRating();
    final offset = _statOffset[teamId] ?? 0;
    if (offset == 0) return r;
    final trust =
        (r.sigma * r.sigma) / (TrueSkill.sigma0 * TrueSkill.sigma0);
    return TrueSkillRating(mu: r.mu + trust * offset, sigma: r.sigma);
  }

  /// Blended skill estimate (comparisons/tiebreaks). 25 = unknown team.
  double ratingOf(int teamId) => _effective(teamId).mu;

  /// Pure TrueSkill rating, for display (μ ± σ, conservative score).
  TrueSkillRating trueSkillOf(int teamId) =>
      _ratings[teamId] ?? const TrueSkillRating();

  /// P(red alliance wins), or null when either alliance is unknown.
  ///
  /// TrueSkill's closed-form probability is computed first and then handed to
  /// [MatchNet] as its anchor, so the net only ever adjusts a number that was
  /// already defensible. With the shipped baseline weights the adjustment is
  /// exactly zero (see `test/nn_test.dart`) — the net is on the live path
  /// regardless, so a wiring mistake surfaces now rather than on the day
  /// trained weights land.
  double? redWinProbability(VexMatch m) {
    final built = featuresFor(m);
    return built == null
        ? null
        : _net.predict(built.features, built.anchorLogit);
  }

  /// The exact input [MatchNet] sees for [m], or null when either alliance is
  /// unknown.
  ///
  /// Exposed so the on-device tuner and the offline trainer generate their
  /// training rows through the very code that serves predictions. Everything
  /// that learns from a match and everything that predicts one now shares a
  /// single definition — a training set built by a parallel implementation
  /// is the classic source of a model that scores well offline and
  /// underperforms in the app, and it fails silently.
  ({List<double> features, double anchorLogit})? featuresFor(VexMatch m) {
    final red = m.red, blue = m.blue;
    if (red == null ||
        blue == null ||
        red.teams.isEmpty ||
        blue.teams.isEmpty) {
      return null;
    }
    List<TrueSkillRating> of(Alliance a) =>
        [for (final t in a.teams) _effective(t.team.id)];
    final redRatings = of(red), blueRatings = of(blue);
    final analytic =
        TrueSkill.winProbability(redRatings, blueRatings, beta: _params.beta);

    double sumVar(List<TrueSkillRating> rs) =>
        rs.fold(0.0, (s, r) => s + r.sigma * r.sigma);
    int minPlayed(Alliance a) => a.teams
        .map((t) => _played[t.team.id] ?? 0)
        .fold(1 << 30, (s, v) => v < s ? v : s);
    double spread(Map<int, double> z) =>
        red.teams.fold(0.0, (s, t) => s + (z[t.team.id] ?? 0)) -
        blue.teams.fold(0.0, (s, t) => s + (z[t.team.id] ?? 0));

    return MatchFeatures.build(
      analyticProb: analytic,
      varRed: sumVar(redRatings),
      varBlue: sumVar(blueRatings),
      playedRed: minPlayed(red),
      playedBlue: minPlayed(blue),
      beta: _params.beta,
      allianceCount: red.teams.length + blue.teams.length,
      dStat: red.teams.fold(0.0, (s, t) => s + (_statOffset[t.team.id] ?? 0)) -
          blue.teams.fold(0.0, (s, t) => s + (_statOffset[t.team.id] ?? 0)),
      dEpa: spread(_zEpa),
      dCcwm: spread(_zCcwm),
      dPrior: spread(_zPrior),
      dSos: spread(_zSos),
    );
  }

  /// Expected final qualification standings.
  List<ProjectedStanding> projectQualification({
    required List<VexMatch> matches,
    required List<Ranking> rankings,
  }) {
    if (rankings.isEmpty) return const [];

    final expectedWp = <int, double>{
      for (final r in rankings) r.team.id: r.wp.toDouble(),
    };
    for (final m in matches) {
      if (m.hasResult || m.round != 2) continue; // remaining quals only
      final p = redWinProbability(m);
      if (p == null) continue;
      for (final t in m.red!.teams) {
        expectedWp.update(t.team.id, (v) => v + 2 * p, ifAbsent: () => 2 * p);
      }
      for (final t in m.blue!.teams) {
        expectedWp.update(t.team.id, (v) => v + 2 * (1 - p),
            ifAbsent: () => 2 * (1 - p));
      }
    }

    final entries = rankings
        .map((r) => (r, expectedWp[r.team.id] ?? r.wp.toDouble()))
        .toList()
      ..sort((a, b) {
        final c = b.$2.compareTo(a.$2);
        if (c != 0) return c;
        return ratingOf(b.$1.team.id).compareTo(ratingOf(a.$1.team.id));
      });

    return [
      for (final (i, e) in entries.indexed)
        ProjectedStanding(
          teamId: e.$1.team.id,
          teamNumber: e.$1.team.name,
          currentRank: e.$1.rank,
          expectedWp: e.$2,
          projectedRank: i + 1,
          rating: ratingOf(e.$1.team.id),
        ),
    ];
  }

  /// Convenience: projected rank per team id.
  Map<int, int> projectedRankByTeam({
    required List<VexMatch> matches,
    required List<Ranking> rankings,
  }) =>
      {
        for (final p
            in projectQualification(matches: matches, rankings: rankings))
          p.teamId: p.projectedRank,
      };
}

class ProjectedStanding {
  final int teamId;
  final String teamNumber;
  final int? currentRank;
  final double expectedWp;
  final int projectedRank;
  final double rating;

  const ProjectedStanding({
    required this.teamId,
    required this.teamNumber,
    required this.currentRank,
    required this.expectedWp,
    required this.projectedRank,
    required this.rating,
  });
}
