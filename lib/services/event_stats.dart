import 'dart:math';

import '../models/id_info.dart';
import '../models/match.dart';
import '../models/ranking.dart';
import '../models/skill.dart';
import '../utils/trueskill.dart';
import 'advanced_stats.dart';
import 'forecast_service.dart';

/// Pure table assembly for the event and team pages: the numbers the app
/// already computes (OPR/DPR/CCWM, TrueSkill, rank odds, skills) turned into
/// sortable rows, plus upset detection and the at-a-glance summary.
///
/// No Flutter, no I/O: every function here takes data and returns data, so
/// it is unit-tested directly (`test/event_stats_test.dart`).

// ─────────────────────────────── sorting ───────────────────────────────

/// Sorts [rows] by [key], best first: high values first when [higherIsBetter],
/// low values first otherwise. [reversed] flips that. Rows whose key is null
/// always sink to the bottom (in either direction) — a team with no data is
/// never "best" or "worst", just unknown. Ties fall back to [tiebreak]
/// ascending (usually the official rank), so the order is total and a
/// re-sort never shuffles equal rows.
List<T> sortRowsBy<T>(
  Iterable<T> rows,
  double? Function(T) key, {
  required bool higherIsBetter,
  bool reversed = false,
  required int Function(T) tiebreak,
}) {
  final descending = higherIsBetter != reversed;
  final out = rows.toList();
  out.sort((a, b) {
    final ka = key(a), kb = key(b);
    if (ka == null || kb == null) {
      if (ka == null && kb == null) return tiebreak(a).compareTo(tiebreak(b));
      return ka == null ? 1 : -1;
    }
    final c = descending ? kb.compareTo(ka) : ka.compareTo(kb);
    return c != 0 ? c : tiebreak(a).compareTo(tiebreak(b));
  });
  return out;
}

/// Mean/standard-deviation z-scores of [raw] (empty when fewer than two
/// values or no spread).
Map<int, double> _zScores(Map<int, double> raw) {
  if (raw.length < 2) return const {};
  final values = raw.values.toList(growable: false);
  final mean = values.reduce((a, b) => a + b) / values.length;
  var variance = 0.0;
  for (final v in values) {
    variance += (v - mean) * (v - mean);
  }
  final std = sqrt(variance / values.length);
  if (std < 1e-9) return const {};
  return {for (final e in raw.entries) e.key: (e.value - mean) / std};
}

// ───────────────────────────── rankings board ─────────────────────────────

/// Columns of the event Rankings board that can order it.
enum RankingSort {
  rank('#', higherIsBetter: false),
  record('W-L-T', higherIsBetter: true),
  wp('WP', higherIsBetter: true),
  ap('AP', higherIsBetter: true),
  sp('SP', higherIsBetter: true),
  winPct('WIN%', higherIsBetter: true),
  avgPoints('AVG', higherIsBetter: true),
  highScore('HIGH', higherIsBetter: true),
  totalPoints('TOTAL', higherIsBetter: true),
  opr('OPR', higherIsBetter: true),
  // Points allowed: lower is better defence.
  dpr('DPR', higherIsBetter: false),
  ccwm('CCWM', higherIsBetter: true),
  trueSkill('TS', higherIsBetter: true),
  projected('PROJ', higherIsBetter: false);

  final String label;
  final bool higherIsBetter;
  const RankingSort(this.label, {required this.higherIsBetter});
}

/// One team on the event Rankings board: the official ranking plus what the
/// app computes from the same division's matches.
class RankingRow {
  final Ranking ranking;

  /// OPR/DPR/CCWM from this division's qualification results; null before the
  /// team has a scored qualification match.
  final TeamAdvancedStats? advanced;

  /// The prediction engine's pure TrueSkill rating (season form carried in,
  /// then this event's results).
  final TrueSkillRating? trueSkill;
  final int? projectedRank;

  const RankingRow({
    required this.ranking,
    this.advanced,
    this.trueSkill,
    this.projectedRank,
  });

  int get teamId => ranking.team.id;
  int get rank => ranking.rank;
  int get played => ranking.wins + ranking.losses + ranking.ties;

  /// Wins (ties count half) over matches played; null before any.
  double? get winPct =>
      played == 0 ? null : (ranking.wins + 0.5 * ranking.ties) / played;

  double? get opr => advanced?.opr;
  double? get dpr => advanced?.dpr;
  double? get ccwm => advanced?.ccwm;
  double? get trueSkillScore => trueSkill?.conservative;

  double? get averagePoints {
    if (ranking.averagePoints != null) return ranking.averagePoints;
    final total = ranking.totalPoints;
    return total == null || played == 0 ? null : total / played;
  }

  double? valueOf(RankingSort sort) => switch (sort) {
        RankingSort.rank => rank > 0 ? rank.toDouble() : null,
        // Record orders by win% (what W-L-T actually ranks on), then rank.
        RankingSort.record => winPct,
        RankingSort.wp => ranking.wp.toDouble(),
        RankingSort.ap => ranking.ap.toDouble(),
        RankingSort.sp => ranking.sp.toDouble(),
        RankingSort.winPct => winPct,
        RankingSort.avgPoints => averagePoints,
        RankingSort.highScore => ranking.highScore?.toDouble(),
        RankingSort.totalPoints => ranking.totalPoints?.toDouble(),
        RankingSort.opr => opr,
        RankingSort.dpr => dpr,
        RankingSort.ccwm => ccwm,
        RankingSort.trueSkill => trueSkillScore,
        RankingSort.projected => projectedRank?.toDouble(),
      };

  /// Assembles the board from a division's rankings and what was computed
  /// from its matches. Rows come back in official rank order.
  static List<RankingRow> assemble({
    required List<Ranking> rankings,
    required AdvancedStats advanced,
    Map<int, TrueSkillRating> trueSkill = const {},
    Map<int, int> projected = const {},
  }) {
    final rows = [
      for (final r in rankings)
        RankingRow(
          ranking: r,
          advanced: (advanced.byTeam[r.team.id]?.matches ?? 0) > 0
              ? advanced.byTeam[r.team.id]
              : null,
          trueSkill: trueSkill[r.team.id],
          projectedRank: projected[r.team.id],
        ),
    ];
    return sort(rows, RankingSort.rank);
  }

  /// [rows] ordered by [by], best first unless [reversed].
  static List<RankingRow> sort(
    Iterable<RankingRow> rows,
    RankingSort by, {
    bool reversed = false,
  }) =>
      sortRowsBy<RankingRow>(
        rows,
        (r) => r.valueOf(by),
        higherIsBetter: by.higherIsBetter,
        reversed: reversed,
        tiebreak: (r) => r.rank > 0 ? r.rank : 1 << 20,
      );
}

// ─────────────────────────────── columns ───────────────────────────────

/// A numeric column of a wide board: its width and how much it matters when
/// the board has to drop columns to fit.
class BoardColumn<S> {
  final S id;
  final String label;
  final double width;

  /// Lower = kept longer as the board narrows.
  final int priority;

  const BoardColumn(this.id, this.label, this.width, this.priority);
}

/// The columns that fit in [available] px after [fixed] px of always-shown
/// content, chosen by priority but returned in [columns]' own (display)
/// order. Header and rows call this with the same inputs, so they agree.
List<BoardColumn<S>> fitColumns<S>(
  List<BoardColumn<S>> columns,
  double available, {
  double fixed = 0,
}) {
  var room = available - fixed;
  final keep = <S>{};
  final byPriority = [...columns]
    ..sort((a, b) => a.priority.compareTo(b.priority));
  for (final c in byPriority) {
    if (c.width <= room) {
      keep.add(c.id);
      room -= c.width;
    }
  }
  return [for (final c in columns) if (keep.contains(c.id)) c];
}

// ─────────────────────────────── upsets ───────────────────────────────

/// P(red wins) for every match, from TrueSkill ratings that have seen only
/// the qualification results played BEFORE that match: chronological replay,
/// predict, then learn. Nothing after a match can leak into its odds.
///
/// [priors] are ratings carried into the event (strictly pre-event, e.g. the
/// server's `event_priors`); teams without one start at the default. This is
/// TrueSkill alone — no skills prior or stat layer — so it is a plainer model
/// than the one behind the live win bars, and is labelled that way.
Map<int, double> preMatchTrueSkillOdds(
  Iterable<VexMatch> matches, {
  Map<int, TrueSkillRating> priors = const {},
  double beta = TrueSkill.beta,
  double tau = TrueSkill.tau,
}) {
  final ratings = Map<int, TrueSkillRating>.of(priors);
  final ordered = matches
      .where((m) =>
          m.hasResult &&
          m.red != null &&
          m.blue != null &&
          m.red!.teams.isNotEmpty &&
          m.blue!.teams.isNotEmpty &&
          m.red!.score != null &&
          m.blue!.score != null)
      .toList()
    ..sort(VexMatch.chronological);
  final out = <int, double>{};
  for (final m in ordered) {
    List<TrueSkillRating> of(Alliance a) => [
          for (final t in a.teams) ratings[t.team.id] ?? const TrueSkillRating(),
        ];
    final red = of(m.red!), blue = of(m.blue!);
    out[m.id] = TrueSkill.winProbability(red, blue, beta: beta);
    // Learn from qualification results only (see VexMatch.isQualification).
    if (!m.isQualification) continue;
    final rs = m.red!.score!, bs = m.blue!.score!;
    final (winners, losers) = rs >= bs
        ? TrueSkill.rateTwoTeams(red, blue, draw: rs == bs, beta: beta, tau: tau)
        : TrueSkill.rateTwoTeams(blue, red, beta: beta, tau: tau);
    final newRed = rs >= bs ? winners : losers;
    final newBlue = rs >= bs ? losers : winners;
    for (final (i, t) in m.red!.teams.indexed) {
      ratings[t.team.id] = newRed[i];
    }
    for (final (i, t) in m.blue!.teams.indexed) {
      ratings[t.team.id] = newBlue[i];
    }
  }
  return out;
}

/// Finished, decided matches whose winner had a pre-match chance below
/// [threshold], mapped to that chance. [preRedWin] must hold PRE-match
/// probabilities (match id → P(red wins)); a match without one is skipped
/// rather than guessed. Ties are never upsets.
Map<int, double> findUpsets(
  Iterable<VexMatch> matches,
  Map<int, double> preRedWin, {
  double threshold = 0.35,
}) {
  final out = <int, double>{};
  for (final m in matches) {
    if (!m.hasResult) continue;
    final p = preRedWin[m.id];
    final rs = m.red?.score, bs = m.blue?.score;
    if (p == null || rs == null || bs == null || rs == bs) continue;
    final winner = rs > bs ? p : 1 - p;
    if (winner < threshold) out[m.id] = winner;
  }
  return out;
}

// ─────────────────────────────── glance ───────────────────────────────

/// Played / total matches of one stage of the event.
class RoundProgress {
  final String label;
  final int played;
  final int total;
  const RoundProgress(this.label, this.played, this.total);
}

/// Where the season board draws its lines: the rating of the #100 team and
/// of the team at the top-10% line (conservative TrueSkill, μ−3σ).
class SeasonCutoffs {
  /// Teams on the season board.
  final int total;
  final double? top100;
  final double? topTenth;

  const SeasonCutoffs({required this.total, this.top100, this.topTenth});

  /// The board rank at the top-10% line (at least 1).
  static int tenthRank(int total) => max(1, (total * 0.1).round());
}

/// How tough an event's field is, from the registered teams' season
/// ratings: how many of the season's top 100 and top 10% are entered, and
/// the average rating of the eight strongest (roughly the captains).
class FieldStrength {
  /// Registered teams with a season rating.
  final int rated;
  final int top100;
  final int topTenth;
  final double top8Average;

  const FieldStrength({
    required this.rated,
    required this.top100,
    required this.topTenth,
    required this.top8Average,
  });

  /// Null for a field with fewer than four rated teams: too thin to say.
  static FieldStrength? of(
    Iterable<TrueSkillRating> field,
    SeasonCutoffs cutoffs,
  ) {
    final c = [for (final r in field) r.conservative]
      ..sort((a, b) => b.compareTo(a));
    if (c.length < 4) return null;
    int atLeast(double? line) =>
        line == null ? 0 : c.where((v) => v >= line).length;
    final top8 = c.take(8).toList();
    return FieldStrength(
      rated: c.length,
      top100: atLeast(cutoffs.top100),
      topTenth: atLeast(cutoffs.topTenth),
      top8Average: top8.reduce((a, b) => a + b) / top8.length,
    );
  }
}

/// The event's at-a-glance numbers beyond the schedule count.
class EventGlance {
  /// Highest alliance score in any played match.
  final int? highScore;

  /// Mean score of the winning alliance over decided matches.
  final double? averageWinningScore;
  final SkillsStanding? skillsLeader;

  /// Unplayed matches the model calls within 40–60%.
  final int tossUps;

  /// Every stage in play order (practice, quals, R16…F).
  final List<RoundProgress> rounds;

  const EventGlance({
    this.highScore,
    this.averageWinningScore,
    this.skillsLeader,
    this.tossUps = 0,
    this.rounds = const [],
  });

  static const tossUpMargin = 0.1;

  static bool isTossUp(double? p) =>
      p != null && (p - 0.5).abs() < tossUpMargin;

  static EventGlance compute({
    required List<VexMatch> matches,
    List<SkillRun> skills = const [],
    List<Ranking> rankings = const [],
    double? Function(VexMatch)? redWinProbability,
  }) {
    int? high;
    var winSum = 0.0;
    var decided = 0;
    var tossUps = 0;
    final ordered = [...matches]..sort(VexMatch.chronological);
    final rounds = <int, (String, int, int)>{};
    for (final m in ordered) {
      final prev = rounds[m.round];
      rounds[m.round] = (
        m.roundLabel,
        (prev?.$2 ?? 0) + (m.hasResult ? 1 : 0),
        (prev?.$3 ?? 0) + 1,
      );
      if (m.hasResult) {
        final rs = m.red?.score, bs = m.blue?.score;
        if (rs == null || bs == null) continue;
        final top = max(rs, bs);
        if (high == null || top > high) high = top;
        if (rs != bs) {
          winSum += top;
          decided++;
        }
      } else if (redWinProbability != null &&
          isTossUp(redWinProbability(m))) {
        tossUps++;
      }
    }
    // Rankings carry each team's high score too (useful before match scores
    // are mirrored).
    for (final r in rankings) {
      final h = r.highScore;
      if (h != null && (high == null || h > high)) high = h;
    }
    final standings = SkillsStanding.fromRuns(skills);
    return EventGlance(
      highScore: high,
      averageWinningScore: decided == 0 ? null : winSum / decided,
      skillsLeader: standings.isEmpty || standings.first.combined <= 0
          ? null
          : standings.first,
      tossUps: tossUps,
      rounds: [
        for (final r in rounds.values) RoundProgress(r.$1, r.$2, r.$3),
      ],
    );
  }
}

// ─────────────────────────────── picks ───────────────────────────────

/// Columns of the alliance-selection (PICKS) board.
enum PickSort {
  score('PICK', higherIsBetter: true),
  rating('RATING', higherIsBetter: true),
  opr('OPR', higherIsBetter: true),
  ccwm('CCWM', higherIsBetter: true),
  skills('SKILLS', higherIsBetter: true),
  captain('CAPT%', higherIsBetter: true),
  expectedWp('xWP', higherIsBetter: true),
  projected('PROJ', higherIsBetter: false);

  final String label;
  final bool higherIsBetter;
  const PickSort(this.label, {required this.higherIsBetter});
}

/// One team on the PICKS board: everything a scout weighs, side by side.
class PickRow {
  final int teamId;
  final String number;
  final int projectedRank;
  final double expectedWp;

  /// The engine's effective rating (TrueSkill μ + stat layer).
  final double rating;

  /// P(finishing in a captain spot) from the rank simulation; null when the
  /// forecast has no simulation.
  final double? captainOdds;
  final double? opr;
  final double? ccwm;
  final int? skillsCombined;
  final int? skillsRank;

  /// 0–100: the share of the field this team out-scores on the blended pick
  /// value (rating, CCWM, OPR, skills).
  final double score;

  const PickRow({
    required this.teamId,
    required this.number,
    required this.projectedRank,
    required this.expectedWp,
    required this.rating,
    required this.score,
    this.captainOdds,
    this.opr,
    this.ccwm,
    this.skillsCombined,
    this.skillsRank,
  });

  double? valueOf(PickSort sort) => switch (sort) {
        PickSort.score => score,
        PickSort.rating => rating,
        PickSort.opr => opr,
        PickSort.ccwm => ccwm,
        PickSort.skills => skillsCombined?.toDouble(),
        PickSort.captain => captainOdds,
        PickSort.expectedWp => expectedWp,
        PickSort.projected => projectedRank.toDouble(),
      };

  /// Weights of the blended pick value: the model's rating leads (it already
  /// folds in results, skills and the stat layer), CCWM adds what a partner
  /// does to the margin, OPR raw offence, and skills what the robot can do
  /// alone. Missing values sit at the field average.
  static const wRating = 0.40, wCcwm = 0.25, wOpr = 0.15, wSkills = 0.20;

  static List<PickRow> build({
    required EventForecast forecast,
    required AdvancedStats advanced,
    List<SkillsStanding> skills = const [],
  }) {
    final teams = forecast.standings;
    if (teams.isEmpty) return const [];
    final skillsByTeam = <int, (int, int)>{
      for (final (i, s) in skills.indexed)
        if (s.combined > 0) s.team.id: (s.combined, i + 1),
    };
    TeamAdvancedStats? adv(int id) {
      final a = advanced.byTeam[id];
      return a == null || a.matches == 0 ? null : a;
    }

    final zRating = _zScores({for (final t in teams) t.teamId: t.rating});
    final zCcwm = _zScores({
      for (final t in teams)
        if (adv(t.teamId) case final a?) t.teamId: a.ccwm,
    });
    final zOpr = _zScores({
      for (final t in teams)
        if (adv(t.teamId) case final a?) t.teamId: a.opr,
    });
    final zSkills = _zScores({
      for (final t in teams)
        if (skillsByTeam[t.teamId] case final s?) t.teamId: s.$1.toDouble(),
    });
    final blend = {
      for (final t in teams)
        t.teamId: wRating * (zRating[t.teamId] ?? 0) +
            wCcwm * (zCcwm[t.teamId] ?? 0) +
            wOpr * (zOpr[t.teamId] ?? 0) +
            wSkills * (zSkills[t.teamId] ?? 0),
    };
    final values = blend.values.toList();
    double percentile(double v) {
      if (values.length < 2) return 100;
      final below = values.where((x) => x < v - 1e-12).length;
      return 100 * below / (values.length - 1);
    }

    final rows = [
      for (final t in teams)
        PickRow(
          teamId: t.teamId,
          number: t.number,
          projectedRank: t.projectedRank,
          expectedWp: t.expectedWp,
          rating: t.rating,
          captainOdds: t.odds?.captain,
          opr: adv(t.teamId)?.opr,
          ccwm: adv(t.teamId)?.ccwm,
          skillsCombined: skillsByTeam[t.teamId]?.$1,
          skillsRank: skillsByTeam[t.teamId]?.$2,
          score: percentile(blend[t.teamId]!),
        ),
    ];
    return sort(rows, PickSort.score);
  }

  static List<PickRow> sort(
    Iterable<PickRow> rows,
    PickSort by, {
    bool reversed = false,
  }) =>
      sortRowsBy<PickRow>(
        rows,
        (r) => r.valueOf(by),
        higherIsBetter: by.higherIsBetter,
        reversed: reversed,
        tiebreak: (r) => r.projectedRank,
      );
}

// ─────────────────────────────── team page ───────────────────────────────

/// A team's best combined skills score of a season: the best driver plus the
/// best programming run at ONE event (that is how skills are ranked).
class SeasonBestSkills {
  final IdInfo event;
  final int driver;
  final int programming;
  const SeasonBestSkills(this.event, this.driver, this.programming);
  int get combined => driver + programming;

  static SeasonBestSkills? of(Iterable<SkillRun> runs) {
    final byEvent = <int, (IdInfo, int, int)>{};
    for (final r in runs) {
      final prev = byEvent[r.event.id] ?? (r.event, 0, 0);
      byEvent[r.event.id] = (
        prev.$1,
        r.type == 'driver' ? max(prev.$2, r.score) : prev.$2,
        r.type == 'programming' ? max(prev.$3, r.score) : prev.$3,
      );
    }
    SeasonBestSkills? best;
    for (final e in byEvent.values) {
      final s = SeasonBestSkills(e.$1, e.$2, e.$3);
      if (s.combined <= 0) continue;
      if (best == null ||
          s.combined > best.combined ||
          (s.combined == best.combined && s.programming > best.programming)) {
        best = s;
      }
    }
    return best;
  }
}

/// A team's ranking row per event (its first division's, if several).
Map<int, Ranking> rankingsByEvent(Iterable<Ranking> rankings) {
  final out = <int, Ranking>{};
  for (final r in rankings) {
    if (r.event.id == 0) continue;
    out.putIfAbsent(r.event.id, () => r);
  }
  return out;
}

/// 1-based rank of every team in [field] by conservative rating (ties share
/// the better rank).
Map<int, int> fieldRanks(Map<int, TrueSkillRating> field) {
  final out = <int, int>{};
  final scores = field.map((k, v) => MapEntry(k, v.conservative));
  for (final e in scores.entries) {
    out[e.key] = 1 + scores.values.where((v) => v > e.value).length;
  }
  return out;
}

/// Where one team stands in an event forecast: its projected standing and,
/// if it makes a projected alliance, that alliance (its title odds).
class TeamForecastView {
  final ForecastTeam team;
  final ForecastAlliance? alliance;
  final int fieldSize;
  final bool preSchedule;

  const TeamForecastView({
    required this.team,
    required this.fieldSize,
    this.alliance,
    this.preSchedule = false,
  });

  /// Captain or partner, when in a projected alliance.
  bool get isCaptain => alliance?.captain.teamId == team.teamId;

  static TeamForecastView? of(EventForecast forecast, int teamId) {
    final team =
        forecast.standings.where((t) => t.teamId == teamId).firstOrNull;
    if (team == null) return null;
    final alliance = forecast.alliances
        .where((a) =>
            a.captain.teamId == teamId || a.partner.teamId == teamId)
        .firstOrNull;
    return TeamForecastView(
      team: team,
      alliance: alliance,
      fieldSize: forecast.standings.length,
      preSchedule: forecast.preSchedule,
    );
  }
}

/// One team's OPR/DPR/CCWM at one event, with where its OPR and CCWM rank
/// among that event's teams.
class TeamEventAdvanced {
  final TeamAdvancedStats stats;
  final int oprRank;
  final int ccwmRank;
  final int teams;

  const TeamEventAdvanced({
    required this.stats,
    required this.oprRank,
    required this.ccwmRank,
    required this.teams,
  });

  static TeamEventAdvanced? of(AdvancedStats all, int teamId) {
    final mine = all.byTeam[teamId];
    if (mine == null || mine.matches == 0) return null;
    final rated = all.byTeam.values.where((s) => s.matches > 0).toList();
    return TeamEventAdvanced(
      stats: mine,
      oprRank: 1 + rated.where((s) => s.opr > mine.opr).length,
      ccwmRank: 1 + rated.where((s) => s.ccwm > mine.ccwm).length,
      teams: rated.length,
    );
  }
}
