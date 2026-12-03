import 'dart:async';

import '../config/constants.dart';
import '../models/app_settings.dart';
import '../models/event.dart';
import '../models/live_event_data.dart';
import '../models/team.dart';
import '../utils/date_helpers.dart';
import '../utils/logger.dart';
import 'live_activity_service.dart';
import 'notification_service.dart';
import 'siri_snapshot_service.dart';
import 'supabase_service.dart';
import 'vex_api_service.dart';

/// Tournament mode: while active, polls the VEX API every minute (interval is
/// user-configurable) for a consistent live snapshot of the event, diffs it
/// against the previous one, and pushes the changes out through
/// notifications, the Dynamic Island Live Activity, and the Siri snapshot.
class TournamentModeService {
  final VexApiService api;
  final SupabaseService supabase;
  final NotificationService notifications;
  final LiveActivityService liveActivity;
  final SiriSnapshotService siri;

  TournamentModeService({
    required this.api,
    required this.supabase,
    required this.notifications,
    required this.liveActivity,
    required this.siri,
  });

  final _dataController = StreamController<LiveEventData>.broadcast();
  Stream<LiveEventData> get dataStream => _dataController.stream;

  Timer? _timer;
  LiveEventData? _previous;
  LiveEventData? get latest => _previous;

  VexEvent? _event;
  Team? _team;
  AppSettings _settings = const AppSettings();
  int _divisionId = 1;

  bool get isActive => _timer != null;
  VexEvent? get activeEvent => _event;
  DateTime? _nextRefreshAt;
  DateTime? get nextRefreshAt => _nextRefreshAt;

  /// Begin live tracking. Fires an immediate refresh, then repeats on the
  /// configured interval (when auto-refresh is enabled).
  Future<void> start({
    required VexEvent event,
    required Team team,
    required AppSettings settings,
    int? divisionId,
  }) async {
    await stop();
    _event = event;
    _team = team;
    _settings = settings;
    _divisionId = divisionId ?? await _locateTeamDivision(event, team);

    log.i('Tournament mode ON for ${event.name} (division $_divisionId)');

    if (settings.liveActivityModes.isNotEmpty) {
      await liveActivity.start(
        eventName: event.name,
        teamNumber: team.number,
        modes: settings.liveActivityModes,
      );
    }

    await refreshNow();

    if (settings.tournamentAutoRefresh) {
      final interval = Duration(
        seconds: settings.refreshIntervalSeconds > 0
            ? settings.refreshIntervalSeconds
            : AppConstants.tournamentRefreshDefault.inSeconds,
      );
      _timer = Timer.periodic(interval, (_) => refreshNow());
      _nextRefreshAt = DateTime.now().add(interval);
    }
  }

  /// Multi-division events (Worlds, big Signature events): find the division
  /// our team is actually competing in instead of assuming the first one.
  /// Probes each division's rankings, then match lists (rankings are empty
  /// before quals start). Falls back to the first division.
  Future<int> _locateTeamDivision(VexEvent event, Team team) async {
    if (event.divisions.length <= 1) {
      return event.divisions.isNotEmpty ? event.divisions.first.id : 1;
    }
    for (final d in event.divisions) {
      try {
        final rankings = await api.getDivisionRankings(event.id, d.id);
        if (rankings.any((r) => r.team.id == team.id)) {
          log.i('${team.number} located in division "${d.name}" (${d.id})');
          return d.id;
        }
        if (rankings.isEmpty) {
          final matches = await api.getDivisionMatches(event.id, d.id);
          if (matches.any((m) => m.involvesTeam(team.id))) {
            log.i('${team.number} located in division "${d.name}" '
                '(${d.id}) via match list');
            return d.id;
          }
        }
      } catch (e) {
        log.w('Division probe ${d.id} failed: $e');
      }
    }
    return event.divisions.first.id;
  }

  /// Push updated settings into a running session (e.g. user flips a Live
  /// Activity mode mid-tournament).
  void updateSettings(AppSettings settings) {
    _settings = settings;
  }

  Future<void> refreshNow() async {
    final event = _event;
    final team = _team;
    if (event == null || team == null) return;

    try {
      // One consistent snapshot: kick off all four fetches in parallel.
      final rankingsFuture = api.getDivisionRankings(event.id, _divisionId);
      final matchesFuture = api.getDivisionMatches(event.id, _divisionId);
      final skillsFuture = api.getEventSkills(event.id);
      final awardsFuture = api.getEventAwards(event.id);

      final snapshot = LiveEventData(
        event: event,
        divisionId: _divisionId,
        rankings: await rankingsFuture,
        matches: await matchesFuture,
        skills: await skillsFuture,
        awards: await awardsFuture,
        fetchedAt: DateTime.now(),
      );

      _diffAndNotify(_previous, snapshot, team);
      await _pushLiveSurfaces(snapshot, team);

      _previous = snapshot;
      _dataController.add(snapshot);
      if (_timer != null) {
        _nextRefreshAt = DateTime.now()
            .add(Duration(seconds: _settings.refreshIntervalSeconds));
      }

      // Best-effort cache write so a mid-event API outage degrades gracefully.
      unawaited(supabase.cacheJson(
        'live:${event.id}:$_divisionId',
        {
          'rankings': snapshot.rankings.map((r) => r.toJson()).toList(),
          'matches': snapshot.matches.map((m) => m.toJson()).toList(),
          'skills': snapshot.skills.map((s) => s.toJson()).toList(),
          'awards': snapshot.awards.map((a) => a.toJson()).toList(),
        },
        ttl: AppConstants.liveCacheTtl,
      ));
      unawaited(supabase.upsertMatches(snapshot.matches));
      unawaited(supabase.upsertSkills(snapshot.skills));
    } catch (e) {
      log.w('Tournament refresh failed: $e');
      // Keep the loop alive — the next tick may succeed. Surface staleness.
      final prev = _previous;
      if (prev != null) {
        _dataController.add(LiveEventData(
          event: prev.event,
          divisionId: prev.divisionId,
          rankings: prev.rankings,
          matches: prev.matches,
          skills: prev.skills,
          awards: prev.awards,
          fetchedAt: prev.fetchedAt,
          fromCache: true,
        ));
      }
    }
  }

  void _diffAndNotify(LiveEventData? old, LiveEventData fresh, Team team) {
    if (old == null || !_settings.notificationsEnabled) return;

    // Rank movement.
    final oldRank = old.rankingFor(team.id)?.rank;
    final newRank = fresh.rankingFor(team.id)?.rank;
    if (_settings.notifyRankChanges &&
        oldRank != null &&
        newRank != null &&
        oldRank != newRank) {
      final up = newRank < oldRank;
      notifications.show(
        up ? 'Moving up! 📈' : 'Rank change 📉',
        '${team.number} is now ranked #$newRank '
        '(${up ? '+' : ''}${oldRank - newRank} spots)',
      );
    }

    // Newly scored matches involving us.
    if (_settings.notifyMatchUpdates) {
      final oldScored = {
        for (final m in old.matches)
          if (m.hasResult) m.id: true,
      };
      for (final m in fresh.matches) {
        if (m.hasResult && !oldScored.containsKey(m.id) &&
            m.involvesTeam(team.id)) {
          final result = m.resultFor(team.id);
          final label = switch (result) {
            'W' => 'Win! 🎉',
            'L' => 'Tough one 😤',
            'T' => 'Tie 🤝',
            _ => 'Match scored',
          };
          notifications.show(
            '${m.name}: $label',
            'Red ${m.red?.score ?? '-'} — Blue ${m.blue?.score ?? '-'}',
          );
        }
      }
    }

    // New awards for us.
    if (_settings.notifyAwards) {
      final oldAwardIds = old.awards.map((a) => a.id).toSet();
      for (final a in fresh.awards) {
        if (!oldAwardIds.contains(a.id) && a.wonByTeam(team.id)) {
          notifications.show('Award! 🏆', '${team.number} won ${a.cleanTitle}');
        }
      }
    }
  }

  Future<void> _pushLiveSurfaces(LiveEventData fresh, Team team) async {
    final ranking = fresh.rankingFor(team.id);
    final next = fresh.nextMatchFor(team.id);
    final oldRank = _previous?.rankingFor(team.id)?.rank;
    final delta = (oldRank != null && ranking != null)
        ? oldRank - ranking.rank // positive = moved up
        : 0;

    await liveActivity.update(
      nextMatchName: next?.name,
      nextMatchTime: next?.scheduled ?? next?.started,
      nextMatchField: next?.field,
      rank: ranking?.rank,
      totalTeams: fresh.rankings.length,
      rankDelta: delta,
      record: ranking?.record,
    );

    final top = fresh.rankings.isNotEmpty ? fresh.rankings.first : null;
    await siri.update(
      teamNumber: team.number,
      eventName: fresh.event.name,
      nextMatchName: next?.name,
      nextMatchTime: (next?.scheduled ?? next?.started)?.toLocal(),
      nextMatchField: next?.field,
      rank: ranking?.rank,
      totalTeams: fresh.rankings.length,
      record: ranking?.record,
      topTeamNumber: top?.team.name,
      topTeamName: top != null ? 'rank 1 with ${top.wins} wins' : null,
    );
  }

  Future<void> stop() async {
    if (_timer != null) {
      log.i('Tournament mode OFF');
    }
    _timer?.cancel();
    _timer = null;
    _nextRefreshAt = null;
    _event = null;
    _team = null;
    _previous = null;
    await liveActivity.end();
  }

  void dispose() {
    _timer?.cancel();
    _dataController.close();
  }
}

// Local convenience so date helpers stay imported together with the service.
// (Used by UI code importing this file for countdown labels.)
String tournamentCountdownLabel(DateTime? nextRefreshAt) =>
    nextRefreshAt == null ? '' : DateHelpers.until(nextRefreshAt);
