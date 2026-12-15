import 'award.dart';
import 'event.dart';
import 'match.dart';
import 'ranking.dart';
import 'skill.dart';

/// The tracked team's last rank movement between two refreshes: "▲3 from
/// #8". Carried forward on every later snapshot until the rank moves again,
/// so the board shows the most recent move instead of flickering back to
/// nothing on the next quiet refresh.
class RankMove {
  final int from;
  final int to;
  final DateTime at;

  const RankMove({required this.from, required this.to, required this.at});

  /// Places gained (positive) or lost (negative).
  int get delta => from - to;
}

/// One tournament-mode refresh: everything live about an event, fetched
/// together so the UI and diff engine work off a consistent snapshot.
class LiveEventData {
  final VexEvent event;
  final int divisionId;

  /// The team Tournament Mode is tracking (0 when unknown).
  final int teamId;
  final List<Ranking> rankings;
  final List<VexMatch> matches;
  final List<SkillRun> skills;
  final List<Award> awards;

  /// When the app last CHECKED the server. Not the age of the data: the
  /// server's cache row may be older (see [changedAt]).
  final DateTime fetchedAt;

  /// When the content was last seen to differ from the snapshot before it
  /// — the honest "last change seen" time. Null until a change has been
  /// observed (the first snapshot can't say how old its data is).
  final DateTime? changedAt;

  /// The tracked team's latest rank move (null until it first moves).
  final RankMove? rankMove;
  final bool fromCache;

  LiveEventData({
    required this.event,
    required this.divisionId,
    this.teamId = 0,
    this.rankings = const [],
    this.matches = const [],
    this.skills = const [],
    this.awards = const [],
    required this.fetchedAt,
    this.changedAt,
    this.rankMove,
    this.fromCache = false,
  });

  /// A fingerprint of everything that can change between refreshes. Two
  /// snapshots with the same key hold the same data, so derived work (the
  /// prediction engine, the forecast) need not be redone.
  late final int contentKey = Object.hash(
    event.id,
    divisionId,
    Object.hashAll([
      for (final m in matches)
        Object.hash(
          m.round,
          m.instance,
          m.matchnum,
          m.scheduled,
          m.started,
          m.field,
          m.red?.score,
          m.blue?.score,
          m.scored,
          Object.hashAll([
            for (final a in m.alliances)
              for (final t in a.teams) t.team.id,
          ]),
        ),
    ]),
    Object.hashAll([
      for (final r in rankings)
        Object.hash(r.team.id, r.rank, r.wins, r.losses, r.ties, r.wp, r.ap,
            r.sp, r.averagePoints),
    ]),
    Object.hashAll([
      for (final s in skills) Object.hash(s.team.id, s.type, s.score),
    ]),
    Object.hashAll([
      for (final a in awards)
        Object.hash(a.id, Object.hashAll(a.teamWinners.map((w) => w.team.id))),
    ]),
  );

  Ranking? rankingFor(int teamId) {
    for (final r in rankings) {
      if (r.team.id == teamId) return r;
    }
    return null;
  }

  /// The current #1 seed. The API returns rankings in no guaranteed order
  /// (observed: last place first), so this is the minimum rank, never
  /// `rankings.first`. Unranked rows (rank 0) are ignored.
  Ranking? get topSeed => topSeedOf(rankings);

  static Ranking? topSeedOf(Iterable<Ranking> rankings) {
    Ranking? best;
    for (final r in rankings) {
      if (r.rank <= 0) continue;
      if (best == null || r.rank < best.rank) best = r;
    }
    return best;
  }

  /// An unplayed match this long past its slot is not "next": the event
  /// skipped it or never entered it (CLAUDE.md, session 24 (w)).
  static const pastDueLimit = Duration(hours: 12);

  /// Upcoming (unplayed) matches for a team, in play order.
  ///
  /// Play order is [VexMatch.chronological] — never the clock (a league
  /// replays matches on later nights, so times disagree with the order).
  /// Dropped: matches more than [pastDueLimit] past their slot, and matches
  /// of a stage the event has already moved past (practice matches are
  /// often never scored, so once a qualification match has been played or
  /// started they are no longer "next").
  List<VexMatch> upcomingFor(int teamId, {DateTime? now}) =>
      upcomingIn(matches, teamId, now: now ?? DateTime.now());

  VexMatch? nextMatchFor(int teamId, {DateTime? now}) {
    final up = upcomingFor(teamId, now: now);
    return up.isEmpty ? null : up.first;
  }

  /// [upcomingFor] over any match list (pure; used by the brief too).
  static List<VexMatch> upcomingIn(
    List<VexMatch> matches,
    int teamId, {
    required DateTime now,
  }) {
    // The furthest stage that has visibly begun.
    var reachedStage = -1;
    for (final m in matches) {
      if ((m.hasResult || m.started != null) && m.stageOrder > reachedStage) {
        reachedStage = m.stageOrder;
      }
    }
    return [
      for (final m in matches)
        if (m.involvesTeam(teamId) &&
            !m.hasResult &&
            m.stageOrder >= reachedStage &&
            !isStale(m, now))
          m,
    ]..sort(VexMatch.chronological);
  }

  /// Unplayed and more than [pastDueLimit] past its scheduled slot.
  static bool isStale(VexMatch m, DateTime now) {
    if (m.hasResult) return false;
    final at = m.scheduled;
    return at != null && now.difference(at) > pastDueLimit;
  }
}

/// Where the live loop stands, separately from the data it last produced:
/// whether a refresh is running, the last failure (cleared by the next
/// success) and when the next automatic refresh is due.
class TournamentStatus {
  final int? eventId;
  final bool refreshing;

  /// The last refresh's failure; null once a refresh succeeds.
  final Object? error;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;

  /// When the next automatic refresh will run (null = auto-refresh off).
  final DateTime? nextRefreshAt;

  const TournamentStatus({
    this.eventId,
    this.refreshing = false,
    this.error,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.nextRefreshAt,
  });

  static const idle = TournamentStatus();
}
