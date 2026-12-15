import 'dart:math' as math;

import '../models/live_event_data.dart';
import '../models/match.dart';
import '../models/skill.dart';
import 'advanced_stats.dart';
import 'forecast_service.dart';
import 'prediction_service.dart';

/// Everything Tournament Mode's board says about the tracked team, computed
/// ONCE per live snapshot (pure Dart, no Flutter, no clock reads — the caller
/// passes `now`), so the screen never rebuilds the prediction engine or the
/// forecast on a repaint.
///
/// Sources, all already on the device:
///  * the snapshot ([LiveEventData]) — schedule, results, rankings, skills;
///  * [PredictionEngine] — TrueSkill + stat layer + net win probabilities;
///  * [AdvancedStats] — this event's qualification OPR / CCWM;
///  * [EventForecast] — projected standings, rank odds, projected alliances;
///  * [SkillsStanding] — the event's skills board.
class TournamentBrief {
  final int teamId;

  /// The tracked team's next match in play order, or null.
  final VexMatch? next;

  /// Unplayed matches in the same stage still to be played before [next].
  final int? matchesAhead;

  final SchedulePace pace;

  /// When [next] is likely to start: its slot plus the division's delay.
  final DateTime? nextEta;

  /// The four teams of [next], with the model's read on each.
  final MatchBrief? brief;

  /// The tracked team's next few matches with win odds.
  final List<MyMatchOutlook> upcoming;

  /// Remaining qualification matches and the win points the model expects
  /// from them (2 per expected win).
  final int remainingQuals;
  final double remainingExpectedWp;

  /// True when the engine has enough data for its numbers to mean anything.
  final bool predictive;

  /// The tracked team had qualification matches and has played them all.
  final bool qualsComplete;

  final ProjectionOutlook? projection;
  final SkillsOutlook? skills;
  final AllianceOutlook? alliance;
  final EventForecast? forecast;

  const TournamentBrief({
    required this.teamId,
    required this.next,
    required this.matchesAhead,
    required this.pace,
    required this.nextEta,
    required this.brief,
    required this.upcoming,
    required this.remainingQuals,
    required this.remainingExpectedWp,
    required this.predictive,
    required this.qualsComplete,
    required this.projection,
    required this.skills,
    required this.alliance,
    required this.forecast,
  });

  static TournamentBrief build({
    required LiveEventData data,
    required int teamId,
    required PredictionEngine engine,
    required DateTime now,
    int upcomingCount = 4,
    AdvancedStats? stats,
  }) {
    final matches = data.matches;
    final predictive = engine.hasSignal;
    double? myWin(VexMatch m) {
      if (!predictive) return null;
      final p = engine.redWinProbability(m);
      if (p == null) return null;
      final color = m.allianceOf(teamId);
      return color == 'red' ? p : (color == 'blue' ? 1 - p : null);
    }

    final pace = SchedulePace.of(matches);
    final mine = LiveEventData.upcomingIn(matches, teamId, now: now);
    final next = mine.isEmpty ? null : mine.first;
    final adv = stats ?? AdvancedStats.compute(matches);

    // ---- My remaining matches ------------------------------------------
    final upcoming = <MyMatchOutlook>[];
    var remainingQuals = 0;
    var remainingWp = 0.0;
    for (final m in mine) {
      final p = myWin(m);
      if (m.isQualification) {
        remainingQuals++;
        if (p != null) remainingWp += 2 * p;
      }
      if (upcoming.length < upcomingCount) {
        upcoming.add(MyMatchOutlook(
          match: m,
          myColor: m.allianceOf(teamId),
          winProbability: p,
          expectedWp: m.isQualification && p != null ? 2 * p : null,
          eta: pace.eta(m),
          teamId: teamId,
        ));
      }
    }
    final hadQuals =
        matches.any((m) => m.isQualification && m.involvesTeam(teamId));
    final qualsComplete = hadQuals && remainingQuals == 0;

    // ---- Brief for the next match ----------------------------------------
    MatchBrief? brief;
    if (next != null) {
      final color = next.allianceOf(teamId);
      BriefTeam row(int id, String number, String side) {
        final r = data.rankingFor(id);
        final a = adv.byTeam[id];
        final ts = engine.trueSkillOf(id);
        return BriefTeam(
          teamId: id,
          number: number,
          color: side,
          isMe: id == teamId,
          isPartner: id != teamId && side == color,
          rank: r != null && r.rank > 0 ? r.rank : null,
          record: r?.record,
          trueSkill: ts.conservative,
          opr: a != null && a.matches > 0 ? a.opr : null,
          ccwm: a != null && a.matches > 0 ? a.ccwm : null,
        );
      }

      List<BriefTeam> side(Alliance? a, String c) => [
            for (final t in a?.teams ?? const <AllianceTeam>[])
              row(t.team.id, t.team.name, c),
          ]..sort((x, y) => (y.isMe ? 1 : 0).compareTo(x.isMe ? 1 : 0));
      final red = side(next.red, 'red'), blue = side(next.blue, 'blue');
      brief = MatchBrief(
        match: next,
        myColor: color,
        winProbability: myWin(next),
        mine: color == 'blue' ? blue : red,
        opponents: color == 'blue' ? red : blue,
      );
    }

    // ---- Projection, from one forecast -----------------------------------
    EventForecast? forecast;
    if (predictive && matches.isNotEmpty) {
      final f = EventForecast.build(
        engine: engine,
        matches: matches,
        rankings: data.rankings,
        eventId: data.event.id,
        upcomingCount: 0,
      );
      if (f.informative && !f.isEmpty) forecast = f;
    }
    ProjectionOutlook? projection;
    AllianceOutlook? alliance;
    if (forecast != null) {
      final me = forecast.standings.where((t) => t.teamId == teamId);
      if (me.isNotEmpty) {
        final t = me.first;
        projection = ProjectionOutlook(
          currentRank: data.rankingFor(teamId)?.rank,
          projectedRank: t.projectedRank,
          fieldSize: forecast.standings.length,
          odds: t.odds,
          captainSpots: forecast.captainSpots,
          expectedFinalWp: t.expectedWp,
        );
      }
      alliance = AllianceOutlook.of(
        forecast: forecast,
        stats: adv,
        teamId: teamId,
        rankOf: (id) {
          final r = data.rankingFor(id)?.rank;
          return r != null && r > 0 ? r : null;
        },
      );
    }

    // ---- Skills at this event --------------------------------------------
    SkillsOutlook? skills;
    final board = SkillsStanding.fromRuns(data.skills);
    for (final (i, s) in board.indexed) {
      if (s.team.id == teamId) {
        skills = SkillsOutlook(rank: i + 1, of: board.length, standing: s);
        break;
      }
    }

    return TournamentBrief(
      teamId: teamId,
      next: next,
      matchesAhead:
          next == null ? null : countMatchesAhead(matches, next, now: now),
      pace: pace,
      nextEta: next == null ? null : pace.eta(next),
      brief: brief,
      upcoming: upcoming,
      remainingQuals: remainingQuals,
      remainingExpectedWp: remainingWp,
      predictive: predictive,
      qualsComplete: qualsComplete,
      projection: projection,
      skills: skills,
      alliance: alliance,
      forecast: forecast,
    );
  }

  /// How many matches will be played before [target]: unplayed matches of
  /// the same stage that sit, in play order, after the last match with a
  /// result and before [target]. Matches skipped earlier in the day (no
  /// result while later ones have one) and long-stale ones don't count.
  static int countMatchesAhead(
    List<VexMatch> matches,
    VexMatch target, {
    required DateTime now,
  }) {
    final before = [
      for (final m in matches)
        if (m.stageOrder == target.stageOrder &&
            VexMatch.chronological(m, target) < 0)
          m,
    ]..sort(VexMatch.chronological);
    var lastPlayed = -1;
    for (final (i, m) in before.indexed) {
      if (m.hasResult) lastPlayed = i;
    }
    var ahead = 0;
    for (final m in before.skip(lastPlayed + 1)) {
      if (!m.hasResult && !LiveEventData.isStale(m, now)) ahead++;
    }
    return ahead;
  }
}

/// How far behind (or ahead of) its schedule the division is running: the
/// median of (started − scheduled) over the last few played qualification
/// matches. A median, so one long field fault doesn't swing it.
class SchedulePace {
  /// Positive = running late.
  final Duration delay;

  /// How many matches the median is taken over (0 = unknown).
  final int sample;

  const SchedulePace({this.delay = Duration.zero, this.sample = 0});

  static const unknown = SchedulePace();

  /// Within this of the schedule reads as ON TIME.
  static const onTimeBand = Duration(minutes: 2);

  /// Gaps beyond this are a match replayed on another day (leagues), not a
  /// late running field, and are left out.
  static const outlier = Duration(hours: 3);

  bool get known => sample > 0;
  bool get onTime => known && delay.abs() < onTimeBand;
  bool get late => known && !onTime && delay > Duration.zero;

  /// Whole minutes, rounded.
  int get minutes => (delay.inSeconds / 60).round();

  /// RUNNING +12 MIN · ON TIME · AHEAD 3 MIN · (unknown) NO PACE YET.
  String get label {
    if (!known) return 'NO PACE YET';
    if (onTime) return 'ON TIME';
    final m = minutes.abs();
    return delay > Duration.zero ? 'RUNNING +$m MIN' : 'AHEAD $m MIN';
  }

  /// [m]'s likely start: its slot shifted by the current delay.
  DateTime? eta(VexMatch m) {
    final at = m.scheduled;
    if (at == null) return null;
    return known ? at.add(delay) : at;
  }

  static SchedulePace of(List<VexMatch> matches, {int window = 5}) {
    final timed = [
      for (final m in matches)
        if (m.isQualification &&
            m.hasResult &&
            m.started != null &&
            m.scheduled != null &&
            m.started!.difference(m.scheduled!).abs() <= outlier)
          m,
    ]..sort(VexMatch.chronological);
    if (timed.isEmpty) return unknown;
    final recent = timed.sublist(math.max(0, timed.length - window));
    final gaps = [
      for (final m in recent) m.started!.difference(m.scheduled!).inSeconds,
    ]..sort();
    final mid = gaps.length ~/ 2;
    final median = gaps.length.isOdd
        ? gaps[mid].toDouble()
        : (gaps[mid - 1] + gaps[mid]) / 2;
    return SchedulePace(
      delay: Duration(seconds: median.round()),
      sample: recent.length,
    );
  }
}

/// One team in a match brief.
class BriefTeam {
  final int teamId;
  final String number;
  final String color; // 'red' | 'blue'
  final bool isMe;
  final bool isPartner;
  final int? rank;
  final String? record;

  /// TrueSkill conservative estimate (μ − 3σ) from the engine.
  final double trueSkill;
  final double? opr;
  final double? ccwm;

  const BriefTeam({
    required this.teamId,
    required this.number,
    required this.color,
    required this.isMe,
    required this.isPartner,
    required this.rank,
    required this.record,
    required this.trueSkill,
    required this.opr,
    required this.ccwm,
  });
}

/// The tracked team's next match: both alliances and the model's call.
class MatchBrief {
  final VexMatch match;
  final String? myColor;

  /// P(my alliance wins), or null before the model has signal.
  final double? winProbability;
  final List<BriefTeam> mine;
  final List<BriefTeam> opponents;

  const MatchBrief({
    required this.match,
    required this.myColor,
    required this.winProbability,
    required this.mine,
    required this.opponents,
  });
}

/// One of the tracked team's upcoming matches.
class MyMatchOutlook {
  final VexMatch match;
  final String? myColor;
  final double? winProbability;

  /// 2 × P(win) for a qualification match; null for eliminations.
  final double? expectedWp;
  final DateTime? eta;
  final int teamId;

  const MyMatchOutlook({
    required this.match,
    required this.myColor,
    required this.winProbability,
    required this.expectedWp,
    required this.eta,
    required this.teamId,
  });

  /// Partner team numbers (my alliance minus me).
  List<String> get partners => [
        for (final a in match.alliances)
          if (a.color == myColor)
            for (final t in a.teams)
              if (t.team.id != teamId) t.team.name,
      ];

  /// Opponent team numbers.
  List<String> get opponents => [
        for (final a in match.alliances)
          if (a.color != myColor)
            for (final t in a.teams) t.team.name,
      ];
}

/// Where the tracked team is projected to finish qualifications.
class ProjectionOutlook {
  final int? currentRank;
  final int projectedRank;
  final int fieldSize;
  final RankOdds? odds;
  final int captainSpots;
  final double expectedFinalWp;

  const ProjectionOutlook({
    required this.currentRank,
    required this.projectedRank,
    required this.fieldSize,
    required this.odds,
    required this.captainSpots,
    required this.expectedFinalWp,
  });
}

/// The tracked team on this event's skills board.
class SkillsOutlook {
  final int rank;
  final int of;
  final SkillsStanding standing;

  const SkillsOutlook({
    required this.rank,
    required this.of,
    required this.standing,
  });
}

/// A team on the PICKS board: not a projected captain, ranked by strength.
class PickCandidate {
  final int teamId;
  final String number;
  final int? rank;
  final int projectedRank;
  final double rating;
  final double? opr;

  /// Composite of rating and OPR z-scores (higher = stronger pick).
  final double score;
  final bool isMe;

  const PickCandidate({
    required this.teamId,
    required this.number,
    required this.rank,
    required this.projectedRank,
    required this.rating,
    required this.opr,
    required this.score,
    required this.isMe,
  });
}

/// Alliance-selection outlook: the projected captains (from the forecast)
/// and the strongest teams left for them to pick.
class AllianceOutlook {
  final List<ForecastAlliance> alliances;
  final List<PickCandidate> bestAvailable;

  /// The projected alliance the tracked team is in, if any.
  final ForecastAlliance? mine;

  /// The tracked team's place on the full available board (1-based), when
  /// it is not a projected captain.
  final int? myPickRank;
  final int teamId;

  const AllianceOutlook({
    required this.alliances,
    required this.bestAvailable,
    required this.mine,
    required this.myPickRank,
    required this.teamId,
  });

  bool get iAmCaptain => mine != null && mine!.captain.teamId == teamId;

  /// The projected captain likely to pick the tracked team.
  ForecastAlliance? get pickedBy =>
      mine != null && mine!.partner.teamId == teamId ? mine : null;

  static AllianceOutlook? of({
    required EventForecast forecast,
    required AdvancedStats stats,
    required int teamId,
    required int? Function(int teamId) rankOf,
    int boardSize = 8,
  }) {
    if (forecast.alliances.isEmpty) return null;
    final captains = {for (final a in forecast.alliances) a.captain.teamId};
    final pool = [
      for (final t in forecast.standings)
        if (!captains.contains(t.teamId)) t,
    ];
    if (pool.isEmpty) return null;

    double? oprOf(int id) {
      final s = stats.byTeam[id];
      return s != null && s.matches > 0 ? s.opr : null;
    }

    Map<int, double> z(Map<int, double> raw) {
      if (raw.length < 2) return const {};
      final mean = raw.values.reduce((a, b) => a + b) / raw.length;
      var v = 0.0;
      for (final x in raw.values) {
        v += (x - mean) * (x - mean);
      }
      final sd = math.sqrt(v / raw.length);
      if (sd < 1e-9) return const {};
      return {for (final e in raw.entries) e.key: (e.value - mean) / sd};
    }

    // z-scored across the whole field, so a pick's number means the same
    // thing whoever has already been taken.
    final zRating = z({for (final t in forecast.standings) t.teamId: t.rating});
    final zOpr = z({
      for (final t in forecast.standings)
        if (oprOf(t.teamId) != null) t.teamId: oprOf(t.teamId)!,
    });
    final ranked = [
      for (final t in pool)
        PickCandidate(
          teamId: t.teamId,
          number: t.number,
          rank: rankOf(t.teamId),
          projectedRank: t.projectedRank,
          rating: t.rating,
          opr: oprOf(t.teamId),
          score: (zRating[t.teamId] ?? 0) + (zOpr[t.teamId] ?? 0),
          isMe: t.teamId == teamId,
        ),
    ]..sort((a, b) {
        final c = b.score.compareTo(a.score);
        return c != 0 ? c : b.rating.compareTo(a.rating);
      });

    ForecastAlliance? mine;
    for (final a in forecast.alliances) {
      if (a.captain.teamId == teamId || a.partner.teamId == teamId) mine = a;
    }
    final myIndex = ranked.indexWhere((c) => c.isMe);
    return AllianceOutlook(
      alliances: forecast.alliances,
      bestAvailable: ranked.take(boardSize).toList(growable: false),
      mine: mine,
      myPickRank: myIndex < 0 ? null : myIndex + 1,
      teamId: teamId,
    );
  }
}

/// What the lead panel says about the next match right now.
enum NextMatchState {
  /// Started and not yet scored: it is being played.
  onField,

  /// Two or fewer matches ahead, or due within [NextMatchClock.queueWindow].
  queueNow,

  /// Its time has passed but it hasn't started.
  due,

  upcoming;

  /// Lit states take the amber lamp (on field / about to be).
  bool get lit => this == onField || this == queueNow;

  String get label => switch (this) {
        onField => 'ON FIELD',
        queueNow => 'QUEUE NOW',
        due => 'DUE',
        upcoming => 'UPCOMING',
      };
}

/// The time-dependent half of the brief, evaluated by the screen's ticking
/// leaf at minute resolution (pure, so it is testable).
abstract final class NextMatchClock {
  /// Queue up when the match is this close.
  static const queueWindow = Duration(minutes: 10);

  /// Queue up with this many matches (or fewer) still ahead.
  static const queueAhead = 2;

  static NextMatchState state({
    required VexMatch match,
    required int? matchesAhead,
    required DateTime? eta,
    required DateTime now,
  }) {
    if (match.started != null && !match.hasResult) {
      return NextMatchState.onField;
    }
    final left = eta?.difference(now);
    if ((matchesAhead != null && matchesAhead <= queueAhead) ||
        (left != null && !left.isNegative && left <= queueWindow)) {
      return NextMatchState.queueNow;
    }
    if (left != null && left.isNegative) return NextMatchState.due;
    return NextMatchState.upcoming;
  }

  /// The countdown on the flaps, at minute resolution so a cell flips at
  /// most once a minute: `12` MIN under an hour (rounded up, so it never
  /// reads 0 before the match), `1:05` HR:MIN from an hour, `DUE` once the
  /// time has passed, `TBD` with no time.
  static ({String value, String unit}) countdown(DateTime? eta, DateTime now) {
    if (eta == null) return (value: 'TBD', unit: 'NO TIME YET');
    final left = eta.difference(now);
    if (left <= Duration.zero) return (value: 'DUE', unit: 'PAST ITS SLOT');
    final minutes = (left.inSeconds / 60).ceil();
    if (minutes < 60) return (value: '$minutes', unit: 'MIN');
    final h = minutes ~/ 60, m = minutes % 60;
    return (value: '$h:${m.toString().padLeft(2, '0')}', unit: 'HR:MIN');
  }
}
