import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/constants.dart';
import '../models/event.dart';
import '../models/ranking.dart';
import '../models/season.dart';
import '../models/team.dart';
import '../services/data_sync_service.dart';
import '../services/forecast_service.dart' show ModelRecord;
import '../utils/logger.dart';
import '../utils/trueskill.dart';
import 'app_providers.dart';
import 'settings_provider.dart';

/// Seasons newest first: by starting year, then by id. The API and the mirror
/// both return them in no promised order, so every "pick a season" decision
/// sorts first.
List<Season> newestSeasonFirst(Iterable<Season> seasons) => [...seasons]
  ..sort((a, b) {
    final ay = a.yearsStart ?? a.start?.year ?? 0;
    final by = b.yearsStart ?? b.start?.year ?? 0;
    if (ay != by) return by.compareTo(ay);
    return b.id.compareTo(a.id);
  });

/// Start-time order for event lists: earliest first, undated events last.
/// A total order (equal starts and two undated events fall back to id), so a
/// sort never depends on the input order.
int compareEventStart(VexEvent a, VexEvent b) {
  final at = a.start, bt = b.start;
  if (at == null || bt == null) {
    if (at == null && bt == null) return a.id.compareTo(b.id);
    return at == null ? 1 : -1;
  }
  final c = at.compareTo(bt);
  return c != 0 ? c : a.id.compareTo(b.id);
}

/// Every V5RC season, newest first — synced from the VEX API (the Supabase
/// cache serves it when the API is down). A genuine failure is an error, not
/// an empty list: an empty list would be cached for the whole session.
final seasonsProvider = FutureProvider<List<Season>>((ref) async {
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  final result = await sync.fetchWithFallback<List<Season>>(
    cacheKey: 'seasons:v5rc:all',
    remote: () => api.getSeasons(programId: AppConstants.v5rcProgramId),
    decode: (json) => decodeList(json, Season.fromJson),
  );
  return newestSeasonFirst(result.data);
});

/// Active V5RC season: the newest one the API marks active (two can overlap
/// in the summer). Null only when the program genuinely has none.
final activeSeasonProvider = FutureProvider<Season?>((ref) async {
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  final result = await sync.fetchWithFallback<List<Season>>(
    cacheKey: 'seasons:active:v5rc',
    remote: () => api.getActiveSeasons(programId: AppConstants.v5rcProgramId),
    decode: (json) => decodeList(json, Season.fromJson),
  );
  final seasons = newestSeasonFirst(result.data);
  return seasons.isEmpty ? null : seasons.first;
});

/// The typed "no such team" answer, as opposed to a failed request.
class _TeamNotFound implements Exception {
  final String number;
  const _TeamNotFound(this.number);

  @override
  String toString() => 'Team $number not found';
}

/// The user's team, resolved from the team number in Settings. Null for no
/// number set or a number that doesn't exist; a failed request is an error.
final myTeamProvider = FutureProvider<SyncResult<Team>?>((ref) async {
  final number = ref.watch(settingsProvider.select((s) => s.teamNumber));
  if (number.isEmpty) return null;
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  try {
    return await sync.fetchWithFallback<Team>(
      cacheKey: 'team:number:$number',
      remote: () async {
        final team = await api.getTeamByNumber(
          number,
          programId: AppConstants.v5rcProgramId,
        );
        if (team == null) throw _TeamNotFound(number);
        return team;
      },
      decode: Team.fromJson,
    );
  } on _TeamNotFound {
    return null;
  }
});

/// All events the team is registered for in the active season. Null when no
/// team is set; a failed request is an error.
final myEventsProvider =
    FutureProvider<SyncResult<List<VexEvent>>?>((ref) async {
  final teamResult = await ref.watch(myTeamProvider.future);
  final team = teamResult?.data;
  if (team == null) return null;
  final season = await ref.watch(activeSeasonProvider.future);

  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  return sync.fetchWithFallback<List<VexEvent>>(
    cacheKey: 'team:${team.id}:events:${season?.id ?? 'all'}',
    remote: () => api.getTeamEvents(team.id, seasonId: season?.id),
    decode: (json) => decodeList(json, VexEvent.fromJson),
  );
});

/// The next competition: today's event if one is running, otherwise the
/// soonest upcoming one.
final nextEventProvider = Provider<AsyncValue<VexEvent?>>((ref) {
  final eventsAsync = ref.watch(myEventsProvider);
  return eventsAsync.whenData((result) {
    final events = result?.data ?? const <VexEvent>[];
    if (events.isEmpty) return null;

    final today = events.where((e) => e.isToday).toList();
    if (today.isNotEmpty) return today.first;

    final upcoming = events.where((e) => e.isUpcoming).toList()
      ..sort((a, b) => a.start!.compareTo(b.start!));
    return upcoming.isEmpty ? null : upcoming.first;
  });
});

/// In-memory event index for intelligent search: every V5RC event from the
/// newest few seasons (current + the previous ones). Loaded lazily the first
/// time a search runs and cached for the session, so fuzzy search works from
/// the Supabase mirror even when the API is down.
///
/// One season failing leaves the others in the index; every season failing is
/// an error, not an empty index cached for the session.
final eventIndexProvider = FutureProvider<List<VexEvent>>((ref) async {
  final seasons = await ref.watch(seasonsProvider.future);
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  final all = <int, VexEvent>{};
  Object? lastError;
  StackTrace? lastStack;
  var failed = 0;
  // Newest 3 seasons ≈ current + last year (+ the just-announced one during
  // the summer overlap).
  final recent = seasons.take(3).toList();
  for (final season in recent) {
    try {
      final result = await sync.fetchWithFallback<List<VexEvent>>(
        cacheKey: 'events:index:${season.id}',
        remote: () => api.getSeasonEvents(season.id, maxPages: 20),
        decode: (json) => decodeList(json, VexEvent.fromJson),
      );
      for (final e in result.data) {
        all[e.id] = e;
      }
    } catch (e, st) {
      failed++;
      lastError = e;
      lastStack = st;
      log.w('Event index load failed for season ${season.id}: $e');
    }
  }
  if (recent.isNotEmpty && failed == recent.length) {
    Error.throwWithStackTrace(lastError!, lastStack!);
  }
  log.i('Event index ready: ${all.length} events across '
      '${recent.length} seasons');
  return all.values.toList(growable: false);
});

/// Upcoming Signature-class events for the active season (search idle state).
/// Empty only when there is no active season or none are upcoming; a failed
/// request is an error.
final signatureEventsProvider = FutureProvider<List<VexEvent>>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return const [];
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  final result = await sync.fetchWithFallback<List<VexEvent>>(
    cacheKey: 'events:signature:${season.id}',
    remote: () => api.getSeasonEvents(season.id, level: 'Signature'),
    decode: (json) => decodeList(json, VexEvent.fromJson),
  );
  return result.data.where((e) => !e.isPast).toList()
    ..sort(compareEventStart);
});

/// Seasons a specific team actually competed in, newest first. Falls back to
/// the full season list if the filtered call fails or returns nothing (a
/// brand-new team should still get a picker).
final teamSeasonsProvider =
    FutureProvider.family<List<Season>, int>((ref, teamId) async {
  final api = ref.watch(vexApiProvider);
  List<Season> seasons = const [];
  try {
    seasons = await api.getSeasons(
      programId: AppConstants.v5rcProgramId,
      teamId: teamId,
    );
  } catch (_) {
    // fall through to the full list
  }
  if (seasons.isEmpty) {
    try {
      return await ref.watch(seasonsProvider.future);
    } catch (e) {
      // The picker is secondary to the team page, which renders without it;
      // seasonsProvider itself still reports the failure.
      log.w('Season list unavailable for team $teamId: $e');
      return const [];
    }
  }
  seasons = newestSeasonFirst(seasons);
  return seasons;
});

/// The team's season ranking history (used on home / event detail). Empty
/// when no team is set; a failed request is an error.
final myRankingsProvider =
    FutureProvider<List<Ranking>>((ref) async {
  final teamResult = await ref.watch(myTeamProvider.future);
  final team = teamResult?.data;
  if (team == null) return const [];
  return ref.watch(vexApiProvider).getTeamRankings(team.id);
});

/// The model's record at one event (server-side frozen pre-match picks).
/// Null while the server has nothing for it — the Forecast tab then simply
/// omits the chip.
final eventModelRecordProvider =
    FutureProvider.family<ModelRecord?, int>((ref, eventId) async {
  return ref.watch(supabaseServiceProvider).getEventModelRecord(eventId);
});

/// Season form carried into an event (see SupabaseService.getEventPriors).
/// Empty while loading or unavailable — predictions are then event-only.
final eventPriorsProvider = FutureProvider.family<
    (Map<int, TrueSkillRating>, Map<int, int>), int>((ref, eventId) async {
  return ref.watch(supabaseServiceProvider).getEventPriors(eventId);
});
