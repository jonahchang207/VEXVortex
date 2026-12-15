import 'dart:async';

import '../config/constants.dart';
import '../models/app_settings.dart';
import '../models/event.dart';
import '../models/live_event_data.dart';
import '../models/match.dart';
import '../models/team.dart';
import '../utils/logger.dart';
import 'live_activity_service.dart';
import 'notification_service.dart';
import 'siri_snapshot_service.dart';
import 'supabase_service.dart';
import 'tournament_brief.dart';
import 'vex_api_service.dart';

/// Tournament mode: while active, polls the server every minute (interval is
/// user-configurable) for a consistent live snapshot of the event, diffs it
/// against the previous one, and pushes the changes out through
/// notifications, the Dynamic Island Live Activity, and the Siri snapshot.
///
/// Concurrency rules (each one was a real defect):
///  * refreshes never overlap — a call while one is running joins it, so
///    two diffs can never run against the same previous snapshot;
///  * the previous snapshot is committed right after the diff, before any
///    awaited side effect, so a failing push can't make it re-notify;
///  * every session has a generation number; `stop()` (or a new `start()`)
///    bumps it, and any await that resumes into an older generation stops
///    there, so no timer is armed for a session that has ended;
///  * the next automatic refresh is a one-shot timer re-armed when each
///    refresh finishes (success or failure), so `nextRefreshAt` is exact.
class TournamentModeService {
  final VexApiService api;
  final SupabaseService supabase;
  final NotificationService notifications;
  final LiveActivityService liveActivity;
  final SiriSnapshotService siri;

  /// The clock, injectable for tests.
  final DateTime Function() _now;

  TournamentModeService({
    required this.api,
    required this.supabase,
    required this.notifications,
    required this.liveActivity,
    required this.siri,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final _dataController = StreamController<LiveEventData>.broadcast();
  final _statusController = StreamController<TournamentStatus>.broadcast();

  /// Every successful snapshot. Failures go to [statusStream] instead.
  Stream<LiveEventData> get dataStream => _dataController.stream;
  Stream<TournamentStatus> get statusStream => _statusController.stream;

  Timer? _timer;
  LiveEventData? _previous;
  LiveEventData? get latest => _previous;

  VexEvent? _event;
  Team? _team;
  AppSettings _settings = const AppSettings();
  int _divisionId = 1;

  /// Whether the tracked team has been seen in [_divisionId]; while false
  /// the division is re-probed (multi-division events post rankings and
  /// matches late, so the first probe often finds nothing).
  bool _divisionConfirmed = false;
  DateTime? _lastProbeAt;
  static const _reprobeEvery = Duration(minutes: 3);

  /// Session generation: bumped by start() and stop().
  int _gen = 0;
  Future<void>? _inFlight;

  NoticeMemory _memory = NoticeMemory();
  TournamentStatus _status = TournamentStatus.idle;
  TournamentStatus get status => _status;

  bool get isActive => _event != null;
  VexEvent? get activeEvent => _event;
  DateTime? get nextRefreshAt => _status.nextRefreshAt;

  Duration get _interval => Duration(
        seconds: _settings.refreshIntervalSeconds > 0
            ? _settings.refreshIntervalSeconds
            : AppConstants.tournamentRefreshDefault.inSeconds,
      );

  void _setStatus(TournamentStatus s) {
    _status = s;
    if (!_statusController.isClosed) _statusController.add(s);
  }

  /// Begin live tracking. Fires an immediate refresh, then repeats on the
  /// configured interval (when auto-refresh is enabled).
  Future<void> start({
    required VexEvent event,
    required Team team,
    required AppSettings settings,
    int? divisionId,
  }) async {
    _teardown();
    final gen = ++_gen;
    _event = event;
    _team = team;
    _settings = settings;
    _memory = NoticeMemory();
    _divisionId = divisionId ??
        (event.divisions.isNotEmpty ? event.divisions.first.id : 1);
    _divisionConfirmed = divisionId != null || event.divisions.length <= 1;
    _setStatus(TournamentStatus(eventId: event.id, refreshing: true));

    // Close whatever a previous session left on the Dynamic Island.
    await liveActivity.end();
    if (gen != _gen) return;

    if (!_divisionConfirmed) {
      final located = await _locateTeamDivision(event, team);
      if (gen != _gen) return;
      if (located != null) {
        _divisionId = located;
        _divisionConfirmed = true;
      }
      _lastProbeAt = _now();
    }

    log.i('Tournament mode ON for ${event.name} (division $_divisionId)');

    // _settings, not the argument: updateSettings may have run meanwhile.
    if (_settings.liveActivityModes.isNotEmpty) {
      await liveActivity.start(
        eventName: event.name,
        teamNumber: team.number,
        modes: _settings.liveActivityModes,
      );
      if (gen != _gen) {
        // Stopped while the activity was starting: don't leave it up.
        if (_event == null) await liveActivity.end();
        return;
      }
    }

    await refreshNow();
  }

  /// Multi-division events (Worlds, big Signature events): find the division
  /// our team is actually competing in instead of assuming the first one.
  /// Probes each division's rankings, then match lists (rankings are empty
  /// before quals start). Null when the team is in none of them yet.
  Future<int?> _locateTeamDivision(VexEvent event, Team team) async {
    if (event.divisions.length <= 1) {
      return event.divisions.isNotEmpty ? event.divisions.first.id : 1;
    }
    final found = await Future.wait([
      for (final d in event.divisions)
        () async {
          try {
            final rankings = await api.getDivisionRankings(event.id, d.id);
            if (rankings.any((r) => r.team.id == team.id)) return true;
            final matches = await api.getDivisionMatches(event.id, d.id);
            return matches.any((m) => m.involvesTeam(team.id));
          } catch (e) {
            log.w('Division probe ${d.id} failed: $e');
            return false;
          }
        }(),
    ]);
    for (final (i, hit) in found.indexed) {
      if (hit) {
        final d = event.divisions[i];
        log.i('${team.number} located in division "${d.name}" (${d.id})');
        return d.id;
      }
    }
    return null;
  }

  /// Push updated settings into a running session (e.g. the user changes
  /// the interval or flips a Live Activity mode mid-tournament).
  void updateSettings(AppSettings settings) {
    final old = _settings;
    _settings = settings;
    final event = _event, team = _team;
    if (event == null || team == null) return;

    if (old.tournamentAutoRefresh != settings.tournamentAutoRefresh ||
        old.refreshIntervalSeconds != settings.refreshIntervalSeconds) {
      _arm(_gen);
    }

    final oldModes = old.liveActivityModes, modes = settings.liveActivityModes;
    final modesChanged = oldModes.length != modes.length ||
        !oldModes.containsAll(modes);
    if (modesChanged) {
      final gen = _gen;
      unawaited(() async {
        try {
          if (modes.isEmpty) {
            await liveActivity.end();
            return;
          }
          // start() restarts an existing activity with the new modes.
          await liveActivity.start(
            eventName: event.name,
            teamNumber: team.number,
            modes: modes,
          );
          final snap = _previous;
          if (gen == _gen && snap != null) {
            await _pushLiveSurfaces(snap, team);
          }
        } catch (e) {
          log.w('Live Activity mode change failed: $e');
        }
      }());
    }
  }

  /// (Re)schedule the next automatic refresh one interval from now, or
  /// clear it when auto-refresh is off.
  void _arm(int gen) {
    _timer?.cancel();
    _timer = null;
    if (gen != _gen || _event == null) return;
    DateTime? next;
    if (_settings.tournamentAutoRefresh) {
      final interval = _interval;
      _timer = Timer(interval, () {
        if (gen == _gen) unawaited(refreshNow());
      });
      next = _now().add(interval);
    }
    _setStatus(TournamentStatus(
      eventId: _status.eventId,
      refreshing: _status.refreshing,
      error: _status.error,
      lastAttemptAt: _status.lastAttemptAt,
      lastSuccessAt: _status.lastSuccessAt,
      nextRefreshAt: next,
    ));
  }

  /// Refresh now. Concurrent calls (the button while the timer fires, or
  /// while a slow server read is still waiting) join the one in flight.
  Future<void> refreshNow() {
    final running = _inFlight;
    if (running != null) return running;
    if (_event == null || _team == null) return Future.value();
    final done = Completer<void>();
    _inFlight = done.future;
    _refresh(_gen).whenComplete(() {
      // A stop()/start() meanwhile may have begun another session's refresh.
      if (identical(_inFlight, done.future)) _inFlight = null;
      done.complete();
    });
    return done.future;
  }

  Future<void> _refresh(int gen) async {
    final event = _event;
    final team = _team;
    if (event == null || team == null) return;
    _timer?.cancel();
    _setStatus(TournamentStatus(
      eventId: event.id,
      refreshing: true,
      error: _status.error,
      lastAttemptAt: _now(),
      lastSuccessAt: _status.lastSuccessAt,
      nextRefreshAt: _status.nextRefreshAt,
    ));
    Object? failure;
    try {
      await _reprobeIfNeeded(event, team, gen);
      if (gen != _gen) return;
      final division = _divisionId;

      // One consistent snapshot: all four fetches in parallel.
      final rankingsF = api.getDivisionRankings(event.id, division);
      final matchesF = api.getDivisionMatches(event.id, division);
      final skillsF = api.getEventSkills(event.id);
      final awardsF = api.getEventAwards(event.id);
      await Future.wait([rankingsF, matchesF, skillsF, awardsF]);
      if (gen != _gen) return;

      final now = _now();
      // A snapshot from another division is not "before" this one: don't
      // diff across a division switch (it would notify every difference).
      final prev =
          _previous?.divisionId == division ? _previous : null;
      final fresh = LiveEventData(
        event: event,
        divisionId: division,
        teamId: team.id,
        rankings: await rankingsF,
        matches: await matchesF,
        skills: await skillsF,
        awards: await awardsF,
        fetchedAt: now,
      );
      final snapshot = LiveEventData(
        event: event,
        divisionId: division,
        teamId: team.id,
        rankings: fresh.rankings,
        matches: fresh.matches,
        skills: fresh.skills,
        awards: fresh.awards,
        fetchedAt: now,
        changedAt: prev == null
            ? null
            : prev.contentKey == fresh.contentKey
                ? prev.changedAt
                : now,
        rankMove: _rankMove(prev, fresh, team.id, now),
      );
      if (!_divisionConfirmed && _teamIn(snapshot, team.id)) {
        _divisionConfirmed = true;
      }

      // Diff, then commit immediately: nothing awaited sits between them.
      final notices = liveNotices(
        old: prev,
        fresh: snapshot,
        teamId: team.id,
        teamNumber: team.number,
        settings: _settings,
        memory: _memory,
      );
      _previous = snapshot;
      _dataController.add(snapshot);
      for (final n in notices) {
        unawaited(notifications.show(n.title, n.body, id: n.id));
      }

      // Platform pushes are best-effort; a failure here must not undo the
      // commit above (it used to, and re-notified every cycle).
      try {
        await _pushLiveSurfaces(snapshot, team);
      } catch (e) {
        log.w('Live surfaces push failed: $e');
      }
      // No client cache write-through: the server's cache tables are
      // read-only for app clients (the server keeps them fresh).
    } catch (e) {
      failure = e;
      log.w('Tournament refresh failed: $e');
    } finally {
      if (gen == _gen) {
        _setStatus(TournamentStatus(
          eventId: event.id,
          refreshing: false,
          error: failure,
          lastAttemptAt: _status.lastAttemptAt,
          lastSuccessAt: failure == null ? _now() : _status.lastSuccessAt,
          nextRefreshAt: _status.nextRefreshAt,
        ));
        _arm(gen);
      }
    }
  }

  static bool _teamIn(LiveEventData d, int teamId) =>
      d.rankingFor(teamId) != null ||
      d.matches.any((m) => m.involvesTeam(teamId));

  /// While the team hasn't been found in its division, look again — but at
  /// most every few minutes (a probe costs a request per division).
  Future<void> _reprobeIfNeeded(VexEvent event, Team team, int gen) async {
    if (_divisionConfirmed || event.divisions.length <= 1) return;
    final last = _lastProbeAt;
    if (last != null && _now().difference(last) < _reprobeEvery) return;
    _lastProbeAt = _now();
    final located = await _locateTeamDivision(event, team);
    if (gen != _gen || located == null) return;
    if (located != _divisionId) {
      log.i('Tournament mode: switching to division $located');
      _divisionId = located;
    }
    _divisionConfirmed = true;
  }

  static RankMove? _rankMove(
      LiveEventData? prev, LiveEventData fresh, int teamId, DateTime now) {
    final before = prev?.rankingFor(teamId)?.rank;
    final after = fresh.rankingFor(teamId)?.rank;
    if (before != null &&
        after != null &&
        before > 0 &&
        after > 0 &&
        before != after) {
      return RankMove(from: before, to: after, at: now);
    }
    return prev?.rankMove;
  }

  Future<void> _pushLiveSurfaces(LiveEventData fresh, Team team) async {
    final now = _now();
    final ranking = fresh.rankingFor(team.id);
    final next = fresh.nextMatchFor(team.id, now: now);
    // The Dynamic Island counts down to when the match will likely start:
    // its slot plus how late the division is running.
    final eta = next == null ? null : SchedulePace.of(fresh.matches).eta(next);

    await liveActivity.update(
      nextMatchName: next?.name,
      nextMatchTime: eta ?? next?.scheduled,
      nextMatchField: next?.field,
      rank: ranking?.rank,
      totalTeams: fresh.rankings.length,
      rankDelta: fresh.rankMove?.delta ?? 0,
      record: ranking?.record,
    );

    final top = fresh.topSeed;
    await siri.update(
      teamNumber: team.number,
      eventName: fresh.event.name,
      nextMatchName: next?.name,
      nextMatchTime: (eta ?? next?.scheduled)?.toLocal(),
      nextMatchField: next?.field,
      rank: ranking?.rank,
      totalTeams: fresh.rankings.length,
      record: ranking?.record,
      // A ranking's team reference carries the team NUMBER in `name`
      // ("1698V"); the team's own name isn't part of a ranking row.
      topTeamNumber: top?.team.name,
      topTeamName: null,
    );
  }

  /// Synchronous part of stopping: no timer, no state, older awaits void.
  void _teardown() {
    _gen++;
    _timer?.cancel();
    _timer = null;
    _event = null;
    _team = null;
    _previous = null;
    _inFlight = null;
    _divisionConfirmed = false;
    _lastProbeAt = null;
    _setStatus(TournamentStatus.idle);
  }

  Future<void> stop() async {
    if (_event != null) log.i('Tournament mode OFF');
    _teardown();
    await liveActivity.end();
  }

  void dispose() {
    _teardown();
    _dataController.close();
    _statusController.close();
  }
}

/// One notification the diff decided to send. [id] is stable per subject,
/// so a repeat replaces the banner instead of stacking a duplicate.
class LiveNotice {
  final int id;
  final String title;
  final String body;

  const LiveNotice(this.id, this.title, this.body);

  @override
  String toString() => 'LiveNotice($title — $body)';
}

/// What a session has already told the user, so a notice is sent once.
class NoticeMemory {
  /// Match keys (see [matchKey]) and award ids already announced.
  final Set<String> sent = {};

  /// The rank last announced (or first seen). Rank notices fire when the
  /// rank has moved at least [rankThreshold] places from it, so ±1 jitter
  /// as other teams play never buzzes a phone.
  int? rankBaseline;
}

/// Moves smaller than this are jitter, not news.
const rankThreshold = 2;

/// A match's identity across schedule regenerations: event software can
/// reissue a schedule with brand-new match ids (CLAUDE.md session 24 (p)),
/// but round / instance / match number stay put.
String matchKey(VexMatch m) =>
    'match:${m.division.id}:${m.round}:${m.instance}:${m.matchnum}';

/// The notifications one refresh should send (pure; [memory] records what
/// has been sent). Nothing is sent on a session's first snapshot.
List<LiveNotice> liveNotices({
  required LiveEventData? old,
  required LiveEventData fresh,
  required int teamId,
  required String teamNumber,
  required AppSettings settings,
  required NoticeMemory memory,
}) {
  final out = <LiveNotice>[];
  final enabled = settings.notificationsEnabled;

  // ---- Rank: only a real move (>= 2 places from the last announced) -----
  final rank = fresh.rankingFor(teamId)?.rank;
  if (rank != null && rank > 0) {
    final base = memory.rankBaseline;
    if (base == null || old == null || !enabled || !settings.notifyRankChanges) {
      memory.rankBaseline = rank;
    } else if ((rank - base).abs() >= rankThreshold) {
      final up = rank < base;
      final places = (rank - base).abs();
      out.add(LiveNotice(
        'rank:$teamId'.hashCode & 0x7fffffff,
        up ? 'Up to #$rank' : 'Down to #$rank',
        '$teamNumber ${up ? 'climbed' : 'dropped'} $places places '
            '(was #$base) of ${fresh.rankings.length}.',
      ));
      memory.rankBaseline = rank;
    }
  }

  if (old == null) {
    // First snapshot: remember what is already played, announce nothing.
    for (final m in fresh.matches) {
      if (m.hasResult) memory.sent.add(matchKey(m));
    }
    for (final a in fresh.awards) {
      if (a.wonByTeam(teamId)) memory.sent.add('award:${a.id}:$teamId');
    }
    return out;
  }
  if (!enabled) return out;

  // ---- My matches that just got a result (false -> true) ----------------
  if (settings.notifyMatchUpdates) {
    final before = <String, bool>{
      for (final m in old.matches) matchKey(m): m.hasResult,
    };
    for (final m in fresh.matches) {
      final key = matchKey(m);
      if (!m.hasResult ||
          before[key] != false ||
          !m.involvesTeam(teamId) ||
          !memory.sent.add(key)) {
        continue;
      }
      final result = m.resultFor(teamId);
      final label = switch (result) {
        'W' => 'Win',
        'L' => 'Loss',
        'T' => 'Tie',
        _ => 'Scored',
      };
      out.add(LiveNotice(
        key.hashCode & 0x7fffffff,
        '${m.shortCode}: $label',
        'Red ${m.red?.score ?? '-'} – Blue ${m.blue?.score ?? '-'}',
      ));
    }
  }

  // ---- Awards for us -----------------------------------------------------
  if (settings.notifyAwards) {
    // Keyed by award AND winner: the award list exists before the ceremony
    // with no winners, so an award id alone was "seen" long before it was
    // ours.
    for (final a in fresh.awards) {
      final key = 'award:${a.id}:$teamId';
      if (a.wonByTeam(teamId) && memory.sent.add(key)) {
        out.add(LiveNotice(key.hashCode & 0x7fffffff, 'Award',
            '$teamNumber won ${a.cleanTitle}'));
      }
    }
  }
  return out;
}
