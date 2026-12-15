import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import '../models/live_event_data.dart';
import '../models/team.dart';
import '../services/prediction_service.dart';
import '../services/tournament_brief.dart';
import '../services/tournament_mode_service.dart';
import '../utils/logger.dart';
import 'app_providers.dart';
import 'data_providers.dart';
import 'leaderboard_providers.dart';
import 'settings_provider.dart';

/// Is tournament mode currently running, and for which event?
final tournamentActiveProvider = StateProvider<VexEvent?>((ref) => null);

/// [service]'s snapshots for [eventId] only, seeded with its latest one.
///
/// Subscribes before reading the seed, so an emission can't fall between
/// the two; filters by event so a session that just ended can never paint
/// its last snapshot under the next event's name.
Stream<LiveEventData> _snapshotsFor(
    TournamentModeService service, int eventId) {
  late final StreamController<LiveEventData> out;
  StreamSubscription<LiveEventData>? sub;
  bool matches(LiveEventData d) => d.event.id == eventId;
  out = StreamController<LiveEventData>(
    onListen: () {
      sub = service.dataStream.where(matches).listen(out.add);
      final latest = service.latest;
      if (latest != null && matches(latest)) out.add(latest);
    },
    onCancel: () => sub?.cancel(),
  );
  return out.stream;
}

/// Latest live snapshot of one event. A family keyed by event id: a
/// provider that merely re-subscribed when the event changed would keep its
/// previous value while loading (Riverpod carries it over), and so showed
/// the last event's board until the new one's first refresh.
final tournamentDataProvider = StreamProvider.autoDispose
    .family<LiveEventData, int>((ref, eventId) {
  final service = ref.watch(tournamentModeServiceProvider);
  return _snapshotsFor(service, eventId);
});

/// Refresh state: running, last error, next automatic refresh.
final tournamentStatusProvider =
    StreamProvider<TournamentStatus>((ref) async* {
  final service = ref.watch(tournamentModeServiceProvider);
  yield service.status;
  yield* service.statusStream;
});

/// The live snapshot, re-published only when its CONTENT changes (or the
/// event does). A refresh that brought nothing new changes nothing here, so
/// everything derived from it stays put.
final _tournamentContentProvider =
    Provider.autoDispose.family<LiveEventData?, int>((ref, eventId) {
  ref.watch(tournamentDataProvider(eventId)
      .select((a) => a.valueOrNull?.contentKey));
  return ref.read(tournamentDataProvider(eventId)).valueOrNull;
});

/// The prediction engine for the live snapshot, built ONCE per distinct
/// snapshot (a TrueSkill replay plus an OPR ridge solve) and shared by the
/// brief, the projection and the Matches tab's odds.
final tournamentEngineProvider =
    Provider.autoDispose.family<PredictionEngine?, int>((ref, eventId) {
  final data = ref.watch(_tournamentContentProvider(eventId));
  if (data == null) return null;
  final priors = ref.watch(eventPriorsProvider(eventId)).valueOrNull;
  return PredictionEngine.build(
    matches: data.matches,
    skills: data.skills,
    rankings: data.rankings,
    priorRatings: priors?.$1 ?? const {},
    priorPlayed: priors?.$2 ?? const {},
    params: ref.watch(engineParamsProvider),
    net: ref.watch(learnedNetProvider),
  );
});

/// The brief for the tracked team (next match, pace, odds, projection,
/// picks), computed once per distinct snapshot alongside the engine.
final tournamentBriefProvider =
    Provider.autoDispose.family<TournamentBrief?, int>((ref, eventId) {
  final data = ref.watch(_tournamentContentProvider(eventId));
  final engine = ref.watch(tournamentEngineProvider(eventId));
  if (data == null || engine == null || data.teamId == 0) return null;
  return TournamentBrief.build(
    data: data,
    teamId: data.teamId,
    engine: engine,
    now: DateTime.now(),
  );
});

/// Start/stop facade used by the UI.
class TournamentController {
  final Ref _ref;
  TournamentController(this._ref);

  Future<bool> start(VexEvent event) async {
    Team? team;
    try {
      team = (await _ref.read(myTeamProvider.future))?.data;
    } catch (e) {
      // A failed team lookup reads like "no team": the gate then shows its
      // "set your team number" message with a retry.
      log.w('Tournament mode: team lookup failed: $e');
      team = null;
    }
    if (team == null) return false;

    final settings = _ref.read(settingsProvider);
    if (settings.notificationsEnabled) {
      final notifications = _ref.read(notificationServiceProvider);
      await notifications.init();
      await notifications.requestPermission();
    }

    // Live from here on (the shell's LIVE banner); the board itself is keyed
    // by event id and picks up the first snapshot whenever it lands.
    _ref.read(tournamentActiveProvider.notifier).state = event;
    await _ref.read(tournamentModeServiceProvider).start(
          event: event,
          team: team,
          settings: settings,
        );
    return true;
  }

  Future<void> stop() async {
    _ref.read(tournamentActiveProvider.notifier).state = null;
    await _ref.read(tournamentModeServiceProvider).stop();
  }

  Future<void> refreshNow() =>
      _ref.read(tournamentModeServiceProvider).refreshNow();
}

final tournamentControllerProvider =
    Provider<TournamentController>(TournamentController.new);
