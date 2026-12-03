import 'package:dio/dio.dart';

import '../config/constants.dart';
import '../config/env.dart';
import '../models/award.dart';
import '../models/event.dart';
import '../models/match.dart';
import '../models/paginated.dart';
import '../models/ranking.dart';
import '../models/season.dart';
import '../models/skill.dart';
import '../models/team.dart';
import '../utils/logger.dart';
import 'api_key_rotator.dart';
import 'feed_key.dart';
import 'server_feed.dart';

/// Thrown when the VEX API can't be reached or keeps rejecting us — the sync
/// layer catches this and falls back to the Supabase cache.
class VexApiException implements Exception {
  final String message;
  final int? statusCode;
  const VexApiException(this.message, {this.statusCode});

  @override
  String toString() => 'VexApiException($statusCode): $message';
}

/// Typed client for VEX data.
///
/// With a [feed] (the apps, always): every read is answered by the
/// MacServer's cache (`api_cache`), which the server keeps current — events
/// running today every minute, everything else every 5 minutes, misses on
/// request. The client never calls the VEX API itself. Only if the SERVER is
/// unreachable does it fall back to a direct call (keys on iOS, the proxy on
/// the web), so a MacServer outage degrades instead of blanking the app.
///
/// Without a feed (tools, tests): the VEX API directly, with key rotation.
class VexApiService {
  final ApiKeyRotator rotator;
  final ServerFeed? feed;

  /// How old a cached answer may be before a refresh is queued on read.
  final Duration feedStaleAfter;
  late final Dio _dio;

  VexApiService(
    this.rotator, {
    this.feed,
    this.feedStaleAfter = const Duration(minutes: 5),
  }) {
    _dio = Dio(
      BaseOptions(
        baseUrl: Env.vexApiBaseUrl,
        connectTimeout: AppConstants.apiTimeout,
        receiveTimeout: AppConstants.apiTimeout,
        headers: {'Accept': 'application/json'},
        // Let us handle non-200s ourselves instead of throwing mid-flight.
        validateStatus: (s) => s != null && s < 500,
      ),
    );
  }

  // ---- Core request plumbing ---------------------------------------------

  /// True when [Env.vexApiBaseUrl] is a same-origin path (the browser build's
  /// `/api/v2`): a server-side proxy owns the keys and injects the bearer
  /// token, so the client must send none — the bundled rotator only ever
  /// holds the `REPLACE_ME` placeholder there, and no key may reach a
  /// browser's network panel.
  static bool get proxied => Env.vexApiBaseUrl.startsWith('/');

  /// One GET with key rotation: on 401/429 the key is benched and the request
  /// retries with the next key (bounded, so a dead API fails fast).
  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final feed = this.feed;
    if (feed != null) {
      try {
        return await feed.read(feedKey(path, query),
            staleAfter: feedStaleAfter);
      } on FeedMiss catch (e) {
        throw VexApiException(e.message,
            statusCode: e.message.contains('404') ? 404 : 503);
      } on FeedUnreachable catch (e) {
        log.w('server feed unreachable ($e) — direct VEX API for $path');
      }
    }
    return _direct(path, query: query);
  }

  Future<Map<String, dynamic>> _direct(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (proxied) return _getViaProxy(path, query: query);
    final attempts = rotator.hasKeys ? rotator.keyCount.clamp(1, 5) : 1;
    Object? lastError;
    for (var attempt = 0; attempt < attempts; attempt++) {
      final key = rotator.nextKey();
      if (key == null) {
        throw const VexApiException(
          'No API keys available (all cooling down or none loaded)',
        );
      }
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          path,
          queryParameters: query,
          options: Options(headers: {'Authorization': 'Bearer $key'}),
        );
        final code = res.statusCode ?? 0;
        if (code == 200 && res.data != null) return res.data!;
        if (code == 429 || code == 401 || code == 403) {
          // 401 means the key itself is bad and will stay bad; 429/403 are
          // throttling and heal after a cooldown.
          if (code == 401) {
            rotator.reportRevoked(key);
          } else {
            rotator.reportRateLimited(key);
          }
          lastError = VexApiException('HTTP $code on $path', statusCode: code);
          continue; // rotate to the next key
        }
        throw VexApiException('HTTP $code on $path', statusCode: code);
      } on DioException catch (e) {
        // Network-level failure — no point burning through more keys.
        throw VexApiException('Network error on $path: ${e.message}');
      }
    }
    if (lastError is VexApiException) throw lastError;
    throw VexApiException('Request failed after rotation: $lastError');
  }

  /// Proxy mode: no Authorization header, no client-side rotation — the
  /// proxy rotates keys and turns an upstream Cloudflare IP block into a 503,
  /// which lands here as a network-level failure so the sync layer falls
  /// back to the cache exactly as it does on an outage.
  Future<Map<String, dynamic>> _getViaProxy(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    try {
      final res =
          await _dio.get<Map<String, dynamic>>(path, queryParameters: query);
      final code = res.statusCode ?? 0;
      if (code == 200 && res.data != null) return res.data!;
      throw VexApiException('HTTP $code on $path', statusCode: code);
    } on DioException catch (e) {
      throw VexApiException('Network error on $path: ${e.message}',
          statusCode: e.response?.statusCode);
    }
  }

  /// Walk every page of a list endpoint (up to [maxPages], default
  /// [AppConstants.maxPages]).
  Future<List<T>> _getAll<T>(
    String path,
    T Function(Map<String, dynamic>) parse, {
    Map<String, dynamic>? query,
    int? maxPages,
  }) async {
    // The feed caches a list endpoint as one entry holding every page.
    final feed = this.feed;
    if (feed != null) {
      try {
        final body = await feed.read(feedKey(path, query),
            staleAfter: feedStaleAfter);
        return [
          for (final item in (body['data'] as List? ?? const []))
            if (item is Map<String, dynamic>) parse(item),
        ];
      } on FeedMiss catch (e) {
        throw VexApiException(e.message,
            statusCode: e.message.contains('404') ? 404 : 503);
      } on FeedUnreachable catch (e) {
        log.w('server feed unreachable ($e) — direct VEX API for $path');
      }
    }
    final results = <T>[];
    var page = 1;
    while (page <= (maxPages ?? AppConstants.maxPages)) {
      final json = await _direct(path, query: {
        ...?query,
        'page': page,
        'per_page': AppConstants.perPageMax,
      });
      final chunk = Paginated<T>.fromJson(json, parse);
      results.addAll(chunk.data);
      if (!chunk.meta.hasMore) break;
      page++;
    }
    return results;
  }

  // ---- Events -------------------------------------------------------------

  Future<VexEvent> getEvent(int eventId) async =>
      VexEvent.fromJson(await _get('/events/$eventId'));

  Future<List<VexEvent>> getEventsBySku(String sku) =>
      _getAll('/events', VexEvent.fromJson, query: {'sku[]': sku});

  /// Events of a season, optionally filtered by level
  /// ("World" / "Signature" / "National" / "Regional" / "State" / "Other").
  /// A whole unfiltered season can exceed the default page cap — pass
  /// [maxPages] when indexing.
  Future<List<VexEvent>> getSeasonEvents(
    int seasonId, {
    String? level,
    int? maxPages,
  }) =>
      _getAll(
        '/events',
        VexEvent.fromJson,
        query: {
          'season[]': seasonId,
          'level[]': ?level,
        },
        maxPages: maxPages,
      );

  Future<List<Team>> getEventTeams(int eventId) =>
      _getAll('/events/$eventId/teams', Team.fromJson);

  Future<List<SkillRun>> getEventSkills(int eventId) =>
      _getAll('/events/$eventId/skills', SkillRun.fromJson);

  Future<List<Award>> getEventAwards(int eventId) =>
      _getAll('/events/$eventId/awards', Award.fromJson);

  Future<List<VexMatch>> getDivisionMatches(int eventId, int divisionId) =>
      _getAll(
        '/events/$eventId/divisions/$divisionId/matches',
        VexMatch.fromJson,
      );

  Future<List<Ranking>> getDivisionRankings(int eventId, int divisionId) =>
      _getAll(
        '/events/$eventId/divisions/$divisionId/rankings',
        Ranking.fromJson,
      );

  // ---- Teams ---------------------------------------------------------------

  Future<Team?> getTeamByNumber(String number, {int? programId}) async {
    final teams = await _getAll('/teams', Team.fromJson, query: {
      'number[]': number.trim().toUpperCase(),
      'program[]': ?programId,
    });
    return teams.isEmpty ? null : teams.first;
  }

  Future<Team> getTeam(int teamId) async =>
      Team.fromJson(await _get('/teams/$teamId'));

  /// Many teams in one shot via the `id[]` filter — 250 per request (the
  /// API's page cap), so a 100-row leaderboard costs ONE request instead of
  /// 100. Used to put real team names on the global boards, which the
  /// rankings/skills endpoints only identify by number.
  Future<List<Team>> getTeamsByIds(Iterable<int> ids) async {
    final unique = ids.where((id) => id > 0).toSet().toList();
    if (unique.isEmpty) return const [];
    final teams = <Team>[];
    for (var i = 0; i < unique.length; i += AppConstants.perPageMax) {
      final end = (i + AppConstants.perPageMax).clamp(0, unique.length);
      teams.addAll(
        await _getAll('/teams', Team.fromJson, query: {
          'id[]': unique.sublist(i, end),
        }),
      );
    }
    return teams;
  }

  Future<List<VexEvent>> getTeamEvents(int teamId, {int? seasonId}) =>
      _getAll('/teams/$teamId/events', VexEvent.fromJson, query: {
        'season[]': ?seasonId,
      });

  Future<List<VexMatch>> getTeamMatches(int teamId, {int? eventId}) =>
      _getAll('/teams/$teamId/matches', VexMatch.fromJson, query: {
        'event[]': ?eventId,
      });

  Future<List<Ranking>> getTeamRankings(int teamId, {int? eventId}) =>
      _getAll('/teams/$teamId/rankings', Ranking.fromJson, query: {
        'event[]': ?eventId,
      });

  Future<List<SkillRun>> getTeamSkills(int teamId, {int? seasonId}) =>
      _getAll('/teams/$teamId/skills', SkillRun.fromJson, query: {
        'season[]': ?seasonId,
      });

  Future<List<Award>> getTeamAwards(int teamId, {int? seasonId}) =>
      _getAll('/teams/$teamId/awards', Award.fromJson, query: {
        'season[]': ?seasonId,
      });

  // ---- Seasons --------------------------------------------------------------

  Future<List<Season>> getActiveSeasons({int? programId}) =>
      _getAll('/seasons', Season.fromJson, query: {
        'active': true,
        'program[]': ?programId,
      });

  /// Every season of a program, past and present. Pass [teamId] to narrow to
  /// seasons in which that team was actually active.
  Future<List<Season>> getSeasons({int? programId, int? teamId}) =>
      _getAll('/seasons', Season.fromJson, query: {
        'program[]': ?programId,
        'team[]': ?teamId,
      });

  /// Quick reachability probe used by the connection-status indicator.
  Future<bool> ping() async {
    final feed = this.feed;
    if (feed != null) return feed.ping();
    try {
      await _get('/programs', query: {'per_page': 1});
      return true;
    } catch (e) {
      log.w('VEX API ping failed: $e');
      return false;
    }
  }
}
