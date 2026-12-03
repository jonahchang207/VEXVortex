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

/// Every V5RC season, newest first — synced from the VEX API and written
/// through to the Supabase `seasons` table (with concatenated display names).
final seasonsProvider = FutureProvider<List<Season>>((ref) async {
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  try {
    final result = await sync.fetchWithFallback<List<Season>>(
      cacheKey: 'seasons:v5rc:all',
      remote: () => api.getSeasons(programId: AppConstants.v5rcProgramId),
      encode: (seasons) => encodeList(seasons, (s) => s.toJson()),
      decode: (json) => decodeList(json, Season.fromJson),
      alsoWriteTyped: (seasons) =>
          ref.read(supabaseServiceProvider).upsertSeasons(seasons),
    );
    final seasons = [...result.data]..sort((a, b) {
        final ay = a.yearsStart ?? a.start?.year ?? 0;
        final by = b.yearsStart ?? b.start?.year ?? 0;
        if (ay != by) return by.compareTo(ay);
        return b.id.compareTo(a.id);
      });
    return seasons;
  } catch (_) {
    return const [];
  }
});

/// Active V5RC season (first active season for the program).
final activeSeasonProvider = FutureProvider<Season?>((ref) async {
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  try {
    final result = await sync.fetchWithFallback<List<Season>>(
      cacheKey: 'seasons:active:v5rc',
      remote: () => api.getActiveSeasons(programId: AppConstants.v5rcProgramId),
      encode: (seasons) => encodeList(seasons, (s) => s.toJson()),
      decode: (json) => decodeList(json, Season.fromJson),
    );
    return result.data.isEmpty ? null : result.data.first;
  } catch (_) {
    return null;
  }
});

/// The user's team, resolved from the team number in Settings.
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
        if (team == null) {
          throw Exception('Team $number not found');
        }
        return team;
      },
      encode: (t) => t.toJson(),
      decode: Team.fromJson,
      alsoWriteTyped: (t) =>
          ref.read(supabaseServiceProvider).upsertTeams([t]),
    );
  } catch (_) {
    return null;
  }
});

/// All events the team is registered for in the active season.
final myEventsProvider =
    FutureProvider<SyncResult<List<VexEvent>>?>((ref) async {
  final teamResult = await ref.watch(myTeamProvider.future);
  final team = teamResult?.data;
  if (team == null) return null;
  final season = await ref.watch(activeSeasonProvider.future);

  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  try {
    return await sync.fetchWithFallback<List<VexEvent>>(
      cacheKey: 'team:${team.id}:events:${season?.id ?? 'all'}',
      remote: () => api.getTeamEvents(team.id, seasonId: season?.id),
      encode: (events) => encodeList(events, (e) => e.toJson()),
      decode: (json) => decodeList(json, VexEvent.fromJson),
      alsoWriteTyped: (events) =>
          ref.read(supabaseServiceProvider).upsertEvents(events),
    );
  } catch (_) {
    return null;
  }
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
/// time a search runs, cached for the session, and written through to the
/// Supabase events mirror so fuzzy search works offline next launch.
final eventIndexProvider = FutureProvider<List<VexEvent>>((ref) async {
  final seasons = await ref.watch(seasonsProvider.future);
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  final all = <int, VexEvent>{};
  // Newest 3 seasons ≈ current + last year (+ the just-announced one during
  // the summer overlap).
  for (final season in seasons.take(3)) {
    try {
      final result = await sync.fetchWithFallback<List<VexEvent>>(
        cacheKey: 'events:index:${season.id}',
        remote: () => api.getSeasonEvents(season.id, maxPages: 20),
        encode: (events) => encodeList(events, (e) => e.toJson()),
        decode: (json) => decodeList(json, VexEvent.fromJson),
        alsoWriteTyped: (events) =>
            ref.read(supabaseServiceProvider).upsertEvents(events),
      );
      for (final e in result.data) {
        all[e.id] = e;
      }
    } catch (e) {
      log.w('Event index load failed for season ${season.id}: $e');
    }
  }
  log.i('Event index ready: ${all.length} events across '
      '${seasons.take(3).length} seasons');
  return all.values.toList(growable: false);
});

/// Upcoming Signature-class events for the active season (search idle state).
final signatureEventsProvider = FutureProvider<List<VexEvent>>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return const [];
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);
  try {
    final result = await sync.fetchWithFallback<List<VexEvent>>(
      cacheKey: 'events:signature:${season.id}',
      remote: () => api.getSeasonEvents(season.id, level: 'Signature'),
      encode: (events) => encodeList(events, (e) => e.toJson()),
      decode: (json) => decodeList(json, VexEvent.fromJson),
      alsoWriteTyped: (events) =>
          ref.read(supabaseServiceProvider).upsertEvents(events),
    );
    final upcoming = result.data.where((e) => !e.isPast).toList()
      ..sort((a, b) {
        final at = a.start, bt = b.start;
        if (at == null || bt == null) return at == null ? 1 : -1;
        return at.compareTo(bt);
      });
    return upcoming;
  } catch (_) {
    return const [];
  }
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
    return ref.watch(seasonsProvider.future);
  }
  seasons = [...seasons]..sort((a, b) {
      final ay = a.yearsStart ?? a.start?.year ?? 0;
      final by = b.yearsStart ?? b.start?.year ?? 0;
      if (ay != by) return by.compareTo(ay);
      return b.id.compareTo(a.id);
    });
  return seasons;
});

/// The team's season ranking history (used on home / event detail).
final myRankingsProvider =
    FutureProvider<List<Ranking>>((ref) async {
  final teamResult = await ref.watch(myTeamProvider.future);
  final team = teamResult?.data;
  if (team == null) return const [];
  final api = ref.watch(vexApiProvider);
  try {
    return await api.getTeamRankings(team.id);
  } catch (_) {
    return const [];
  }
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
