import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/constants.dart';
import '../models/event.dart';
import '../models/favorite.dart';
import '../models/scout_note.dart';
import '../models/match.dart';
import '../models/season.dart';
import '../models/skill.dart';
import '../models/team.dart';
import '../services/forecast_service.dart' show ModelRecord;
import 'event_stats.dart' show SeasonCutoffs;
import '../services/season_records.dart';
import '../utils/date_helpers.dart';
import '../utils/trueskill.dart';
import '../utils/logger.dart';

/// A cache read: the payload plus when it was written.
class CachedPayload {
  final Map<String, dynamic> data;
  final DateTime? updatedAt;
  const CachedPayload(this.data, this.updatedAt);
}

/// Supabase-backed cache + fuzzy search.
///
/// The generic JSONB `robotevents_cache` table is the workhorse (id → payload
/// with TTL). Typed tables (`events`, `teams`, `team_skills`, `event_matches`)
/// are written best-effort so the fuzzy name search and season leaderboards
/// have queryable rows. All writes are fire-and-forget: an RLS denial or
/// network failure degrades to "no cache", never to a crash.
class SupabaseService {
  SupabaseClient get _client => Supabase.instance.client;

  final bool enabled;

  /// Whether client-side cache write-through is attempted at all.
  ///
  /// On the MacServer every cache table is read-only for anon/authenticated
  /// (writes return `42501` by design — the server's own resync keeps them
  /// fresh), so the writes are skipped outright — on the web and on the
  /// phone alike — instead of costing a request and a warning each.
  /// User-owned writes (favorites, shared nets) are unaffected.
  final bool writesEnabled;

  SupabaseService({this.enabled = true, this.writesEnabled = false});

  bool get _canWriteCache => enabled && writesEnabled;

  // ---- Generic JSON cache (robotevents_cache) -----------------------------

  Future<void> cacheJson(
    String id,
    Map<String, dynamic> data, {
    Duration ttl = AppConstants.cacheTtl,
  }) async {
    if (!_canWriteCache) return;
    try {
      await _client.from('robotevents_cache').upsert({
        'id': id,
        'data': data,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'expires_at': DateTime.now().toUtc().add(ttl).toIso8601String(),
      });
    } catch (e) {
      log.w('cacheJson($id) failed: $e');
    }
  }

  /// Returns the cached payload even when expired — during a full API outage,
  /// stale data with an honest timestamp beats no data.
  Future<CachedPayload?> getCachedJson(String id) async {
    if (!enabled) return null;
    try {
      final row = await _client
          .from('robotevents_cache')
          .select('data, updated_at')
          .eq('id', id)
          .maybeSingle();
      if (row == null) return null;
      final data = row['data'];
      final parsed = data is Map<String, dynamic>
          ? data
          : jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
      return CachedPayload(parsed, DateHelpers.tryParse(row['updated_at']));
    } catch (e) {
      log.w('getCachedJson($id) failed: $e');
      return null;
    }
  }

  Future<DateTime?> getLastUpdatedTime(String id) async =>
      (await getCachedJson(id))?.updatedAt;

  // ---- Typed write-through --------------------------------------------------

  /// Upsert in chunks — season-index writes can be thousands of rows, and a
  /// single multi-MB request is where PostgREST/network failures live.
  ///
  /// Note that each chunk is one statement: if any row in it is rejected, the
  /// whole chunk is lost. That is how `team_skills` stayed empty for months
  /// (see [_logWriteFailure]).
  Future<void> _chunkedUpsert(
    String table,
    List<Map<String, dynamic>> rows, {
    int chunkSize = 500,
  }) async {
    for (var i = 0; i < rows.length; i += chunkSize) {
      final chunk = rows.sublist(
          i, i + chunkSize > rows.length ? rows.length : i + chunkSize);
      await _client.from(table).upsert(chunk);
    }
  }

  /// Report a failed cache write with the diagnosis the error actually
  /// supports.
  ///
  /// The old message ended every failure with "(check RLS policies)". That
  /// guess was wrong and expensive: `team_skills` writes were failing on a
  /// foreign key the whole time, and two sessions were spent re-checking RLS
  /// policies that had never been the problem. Postgres already says which
  /// class of failure it is — pass it on instead of guessing.
  void _logWriteFailure(String table, Object error) {
    final text = error.toString();
    final hint = switch (error) {
      PostgrestException(code: '23503') =>
        'foreign key — a referenced row is not cached yet. This whole batch '
            'was rejected; run docs/SUPABASE_FIX_CACHE_FKS.sql',
      PostgrestException(code: '23502') => 'a NOT NULL column was sent null',
      PostgrestException(code: '23505' || '23514') => 'constraint violation',
      PostgrestException(code: '42501') => 'denied by RLS — run '
          'docs/SUPABASE_POLICIES.sql',
      PostgrestException(code: '42P01') => 'table does not exist',
      _ => text.contains('SocketException') || text.contains('ClientException')
          ? 'network unreachable'
          : 'unrecognised failure',
    };
    log.w('cache write to $table failed: $hint · $error');
  }

  Future<void> upsertEvents(List<VexEvent> events) async {
    if (!_canWriteCache || events.isEmpty) return;
    try {
      await _chunkedUpsert(
          'events', events.map((e) => e.toSupabaseRow()).toList());
    } catch (e) {
      _logWriteFailure('events', e);
    }
  }

  Future<void> upsertSeasons(List<Season> seasons) async {
    if (!_canWriteCache || seasons.isEmpty) return;
    try {
      await _client
          .from('seasons')
          .upsert(seasons.map((s) => s.toSupabaseRow()).toList());
    } catch (e) {
      _logWriteFailure('seasons', e);
    }
  }

  Future<void> upsertTeams(List<Team> teams) async {
    if (!_canWriteCache || teams.isEmpty) return;
    try {
      await _chunkedUpsert(
          'teams', teams.map((t) => t.toSupabaseRow()).toList());
    } catch (e) {
      _logWriteFailure('teams', e);
    }
  }

  Future<void> upsertSkills(List<SkillRun> runs) async {
    if (!_canWriteCache || runs.isEmpty) return;
    try {
      await _chunkedUpsert(
          'team_skills', runs.map((r) => r.toSupabaseRow()).toList());
    } catch (e) {
      _logWriteFailure('team_skills', e);
    }
  }

  Future<void> upsertMatches(List<VexMatch> matches) async {
    if (!_canWriteCache || matches.isEmpty) return;
    try {
      await _chunkedUpsert(
          'event_matches', matches.map((m) => m.toSupabaseRow()).toList());
    } catch (e) {
      _logWriteFailure('event_matches', e);
    }
  }

  // ---- Fuzzy search (the VEX API has no free-text search) -------------------

  /// Make a user-typed query safe to interpolate into a PostgREST filter.
  ///
  /// Two separate hazards, both live: PostgREST parses `or(...)` as a
  /// comma-separated filter expression, so a query containing `,`, `(`, `)`
  /// or `"` can rewrite the filter server-side and read rows the caller
  /// never asked for; and `%`, `_`, `*` and `\` are LIKE/PostgREST wildcards,
  /// so an unescaped query silently matches far more than the user typed
  /// (`%` alone matches the entire table). Both classes are neutralised to
  /// spaces, which `ilike` then treats as literal characters to match.
  ///
  /// Returns an empty string when nothing usable survives — callers must
  /// treat that as "no results" rather than issuing a bare `%%` scan.
  static String sanitizeFilterTerm(String query) => query
      .replaceAll(RegExp(r'[\\%_*,()"]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  Future<List<VexEvent>> searchEventsByName(String query,
      {int limit = 25}) async {
    final term = sanitizeFilterTerm(query);
    if (!enabled || term.isEmpty) return const [];
    try {
      final rows = await _client
          .from('events')
          .select()
          .ilike('name', '%$term%')
          .order('start', ascending: false)
          .limit(limit);
      return rows
          .whereType<Map<String, dynamic>>()
          .map(VexEvent.fromSupabaseRow)
          .toList(growable: false);
    } catch (e) {
      log.w('searchEventsByName failed: $e');
      return const [];
    }
  }

  Future<List<Team>> searchTeams(String query, {int limit = 25}) async {
    final term = sanitizeFilterTerm(query);
    if (!enabled || term.isEmpty) return const [];
    try {
      final rows = await _client
          .from('teams')
          .select()
          .or('number.ilike.%$term%,team_name.ilike.%$term%')
          .limit(limit);
      return rows
          .whereType<Map<String, dynamic>>()
          .map(Team.fromSupabaseRow)
          .toList(growable: false);
    } catch (e) {
      log.w('searchTeams failed: $e');
      return const [];
    }
  }

  // ---- Per-user favorites (requires a signed-in session; RLS scopes rows
  // ---- to auth.uid()) --------------------------------------------------------

  String? get _userId => _client.auth.currentUser?.id;

  Future<List<Favorite>> getFavorites() async {
    if (!enabled || _userId == null) return const [];
    try {
      final rows = await _client
          .from('user_favorites')
          .select()
          .order('created_at', ascending: false);
      return rows
          .whereType<Map<String, dynamic>>()
          .map(Favorite.fromRow)
          .toList(growable: false);
    } catch (e) {
      log.w('getFavorites failed: $e');
      return const [];
    }
  }

  Future<bool> addFavorite(
      String kind, int refId, Map<String, dynamic> data) async {
    final uid = _userId;
    if (!enabled || uid == null) return false;
    try {
      await _client.from('user_favorites').upsert({
        'user_id': uid,
        'kind': kind,
        'ref_id': refId,
        'data': data,
      });
      return true;
    } catch (e) {
      log.w('addFavorite failed: $e');
      return false;
    }
  }

  Future<bool> removeFavorite(String kind, int refId) async {
    final uid = _userId;
    if (!enabled || uid == null) return false;
    try {
      await _client
          .from('user_favorites')
          .delete()
          .eq('user_id', uid)
          .eq('kind', kind)
          .eq('ref_id', refId);
      return true;
    } catch (e) {
      log.w('removeFavorite failed: $e');
      return false;
    }
  }

  // ---- Scouting groups and notes (signed-in members only; RLS checks
  // ---- membership, see deploy/migrations/0002_scouting.sql) -----------------

  String? get userId => _userId;

  /// The groups the signed-in user belongs to.
  Future<List<ScoutGroup>> getScoutGroups() async {
    if (!enabled || _userId == null) return const [];
    try {
      final rows = await _client
          .from('scout_groups')
          .select('id,name,join_code')
          .order('created_at');
      return rows
          .whereType<Map<String, dynamic>>()
          .map(ScoutGroup.fromRow)
          .toList(growable: false);
    } catch (e) {
      log.w('getScoutGroups failed: $e');
      return const [];
    }
  }

  /// Creates a group (the caller is its first member). Throws with the
  /// server's message when it fails, for the caller to show.
  Future<ScoutGroup> createScoutGroup(String name) async {
    final rows = await _client.rpc('create_scout_group', params: {'p_name': name});
    return ScoutGroup.fromRow((rows as List).first as Map<String, dynamic>);
  }

  /// Joins the group with [code]. Throws "no group with that code" etc.
  Future<ScoutGroup> joinScoutGroup(String code) async {
    final rows = await _client.rpc('join_scout_group', params: {'p_code': code});
    return ScoutGroup.fromRow((rows as List).first as Map<String, dynamic>);
  }

  Future<bool> leaveScoutGroup(String groupId) async {
    final uid = _userId;
    if (!enabled || uid == null) return false;
    try {
      await _client
          .from('scout_group_members')
          .delete()
          .eq('group_id', groupId)
          .eq('user_id', uid);
      return true;
    } catch (e) {
      log.w('leaveScoutGroup failed: $e');
      return false;
    }
  }

  /// Every note in a group, newest first (a team's scouts write hundreds,
  /// not thousands, in a season; one read serves every board).
  Future<List<ScoutNote>> getScoutNotes(String groupId) async {
    if (!enabled || _userId == null) return const [];
    try {
      final rows = await _selectAll(() => _client
          .from('scout_notes')
          .select()
          .eq('group_id', groupId)
          .order('updated_at', ascending: false));
      return rows.map(ScoutNote.fromRow).toList(growable: false);
    } catch (e) {
      log.w('getScoutNotes failed: $e');
      return const [];
    }
  }

  /// Inserts a new note (a local or unsaved id) or updates the author's own
  /// note; returns the stored row, or null on failure.
  Future<ScoutNote?> saveScoutNote(String groupId, ScoutNote note) async {
    if (!enabled || _userId == null) return null;
    try {
      final row = note.toRow(groupId);
      final saved = note.id.isEmpty || note.isLocal
          ? await _client.from('scout_notes').insert(row).select().single()
          : await _client
              .from('scout_notes')
              .update(row)
              .eq('id', note.id)
              .select()
              .single();
      return ScoutNote.fromRow(saved);
    } catch (e) {
      log.w('saveScoutNote failed: $e');
      return null;
    }
  }

  Future<bool> deleteScoutNote(String id) async {
    if (!enabled || _userId == null) return false;
    try {
      await _client.from('scout_notes').delete().eq('id', id);
      return true;
    } catch (e) {
      log.w('deleteScoutNote failed: $e');
      return false;
    }
  }

  /// Precomputed TrueSkill rows for a season (written by
  /// `tool/push_trueskill.dart`). Empty when the table is missing or unfed.
  ///
  /// A season can hold >12k rated teams, so this is a top-[limit] cut — and
  /// it has to be cut by the same key the board ranks on. Ranking is by the
  /// conservative score (mu - 3*sigma); ordering by `mu` instead dropped
  /// high-sigma teams that belonged on the board and kept low-sigma ones
  /// that didn't. `conservative` is a stored generated column (see
  /// `docs/SUPABASE_TRUESKILL.sql`); projects that haven't re-run that
  /// migration yet fall back to `mu` rather than losing the board entirely.
  ///
  /// The board shows [AppConstants.leaderboardLimit] teams, so that is all it
  /// asks the server for: one request of 100 rows instead of three pages of
  /// 3,000 that were then thrown away.
  Future<List<Map<String, dynamic>>> getPrecomputedTrueSkill(
    int seasonId, {
    int limit = AppConstants.leaderboardLimit,
  }) async {
    if (!enabled) return const [];
    // Paged: PostgREST's max-rows (1000 on the MacServer) silently cut the
    // old single `.limit(3000)` request to 1000 rows — the board header read
    // "top 1000 teams" for a 1,994-team season. A limit above that still
    // pages. The team_id tiebreak keeps page boundaries stable.
    Future<List<Map<String, dynamic>>> query(String orderBy) => _selectAll(
          () => _client
              .from('trueskill_ratings')
              .select()
              .eq('season_id', seasonId)
              .order(orderBy, ascending: false)
              .order('team_id', ascending: true),
          pageSize: limit.clamp(1, 1000),
          max: limit,
        );

    try {
      return await query('conservative');
    } catch (e) {
      log.w('getPrecomputedTrueSkill: no `conservative` column ($e) — '
          're-run docs/SUPABASE_TRUESKILL.sql; falling back to mu');
      try {
        return await query('mu');
      } catch (e2) {
        log.w('getPrecomputedTrueSkill failed: $e2');
        return const [];
      }
    }
  }

  /// Every cached match of a season (joined through `events.season_id`),
  /// oldest first — the corpus for the local TrueSkill leaderboard. Grows as
  /// events are browsed / tournament mode runs.
  ///
  /// Two plain queries, not an embed: the MacServer schema deliberately has
  /// no foreign keys between cache tables, and PostgREST can only embed
  /// (`events!inner(season_id)`) along a foreign key — the old one-query form
  /// failed there with `PGRST200` and the corpus silently came back empty.
  Future<List<VexMatch>> getSeasonMatches(int seasonId,
      {int limit = 8000}) async {
    if (!enabled) return const [];
    try {
      final eventIds = (await _selectAll(
        () => _client.from('events').select('id').eq('season_id', seasonId),
      ))
          .map((r) => (r['id'] as num?)?.toInt())
          .whereType<int>()
          .toList(growable: false);
      if (eventIds.isEmpty) return const [];
      final rows = <Map<String, dynamic>>[];
      // `in.(…)` lists travel in the URL; keep each one comfortably short.
      for (var i = 0; i < eventIds.length && rows.length < limit; i += 150) {
        final chunk = eventIds.sublist(
            i, i + 150 > eventIds.length ? eventIds.length : i + 150);
        rows.addAll(await _selectAll(
          () => _client
              .from('event_matches')
              .select()
              .inFilter('event_id', chunk)
              .order('id', ascending: true),
          max: limit - rows.length,
        ));
      }
      final matches = rows.map(VexMatch.fromSupabaseRow).toList()
        ..sort((a, b) {
          final at = a.scheduled, bt = b.scheduled;
          if (at == null || bt == null) {
            return at == null ? (bt == null ? 0 : 1) : -1;
          }
          return at.compareTo(bt);
        });
      return matches;
    } catch (e) {
      log.w('getSeasonMatches failed: $e');
      return const [];
    }
  }

  /// PostgREST caps a response at the server's `max-rows` (1000 on a stock
  /// Supabase), so anything that can exceed it is read in pages.
  Future<List<Map<String, dynamic>>> _selectAll(
    PostgrestTransformBuilder<PostgrestList> Function() query, {
    int pageSize = 1000,
    int max = 1 << 30,
  }) async {
    final out = <Map<String, dynamic>>[];
    for (var from = 0; out.length < max; from += pageSize) {
      final page = await query().range(from, from + pageSize - 1);
      out.addAll(page.whereType<Map<String, dynamic>>());
      if (page.length < pageSize) break;
    }
    return out.length > max ? out.sublist(0, max) : out;
  }

  // ---- Typed reads (the web build's primary source for history) -------------
  //
  // The MacServer now mirrors the whole VEX database, so for anything that is
  // not happening live, the browser reads it here first and only falls back
  // to the VEX API proxy when a table has nothing for the request (the
  // resync may still be filling it). Every method returns null/empty on any
  // failure — the caller then simply asks the API.

  Future<List<Season>> getSeasonsTyped({int? programId}) async {
    if (!enabled) return const [];
    try {
      var q = _client.from('seasons').select();
      if (programId != null) q = q.eq('program_id', programId);
      final rows = await q.order('id', ascending: false);
      return rows
          .whereType<Map<String, dynamic>>()
          .map(Season.fromSupabaseRow)
          .toList(growable: false);
    } catch (e) {
      log.w('getSeasonsTyped failed: $e');
      return const [];
    }
  }

  Future<Team?> getTeamById(int id) async {
    if (!enabled) return null;
    try {
      final row =
          await _client.from('teams').select().eq('id', id).maybeSingle();
      return row == null ? null : Team.fromSupabaseRow(row);
    } catch (e) {
      log.w('getTeamById failed: $e');
      return null;
    }
  }

  Future<Team?> getTeamByNumber(String number, {int? programId}) async {
    final n = sanitizeFilterTerm(number).toUpperCase();
    if (!enabled || n.isEmpty) return null;
    try {
      var q = _client.from('teams').select().eq('number', n);
      if (programId != null) q = q.eq('program_id', programId);
      final rows = await q.limit(1);
      final list = rows.whereType<Map<String, dynamic>>().toList();
      return list.isEmpty ? null : Team.fromSupabaseRow(list.first);
    } catch (e) {
      log.w('getTeamByNumber failed: $e');
      return null;
    }
  }

  Future<List<Team>> getTeamsByIds(Iterable<int> ids) async {
    final unique = ids.where((id) => id > 0).toSet().toList();
    if (!enabled || unique.isEmpty) return const [];
    try {
      final teams = <Team>[];
      for (var i = 0; i < unique.length; i += 150) {
        final chunk = unique.sublist(
            i, i + 150 > unique.length ? unique.length : i + 150);
        final rows =
            await _client.from('teams').select().inFilter('id', chunk);
        teams.addAll(rows
            .whereType<Map<String, dynamic>>()
            .map(Team.fromSupabaseRow));
      }
      return teams;
    } catch (e) {
      log.w('getTeamsByIds failed: $e');
      return const [];
    }
  }

  /// How the model has done at one event, scored on the server's FROZEN
  /// pre-match predictions (`match_predictions.pre_red_win_prob`) for decisive
  /// qualification matches. Null when the server has none (yet).
  Future<ModelRecord?> getEventModelRecord(int eventId) async {
    if (!enabled) return null;
    try {
      final rows = await _client
          .from('match_predictions')
          .select('pre_red_win_prob,red_score,blue_score')
          .eq('event_id', eventId)
          .eq('played', true)
          .eq('round', 2)
          .not('pre_red_win_prob', 'is', null);
      final record =
          ModelRecord.fromRows(rows.whereType<Map<String, dynamic>>());
      return record.total == 0 ? null : record;
    } catch (e) {
      log.w('getEventModelRecord failed: $e');
      return null;
    }
  }

  /// The highest-scoring played matches this season, qualification (round 2)
  /// or elimination (round > 2). PostgREST can't take the max of two columns,
  /// so this asks for the top few by each alliance's score; the caller picks
  /// the best of them.
  Future<List<RecordMatch>> getTopScoringMatches(
      {required bool elimination, int limit = 3}) async {
    if (!enabled) return const [];
    try {
      final out = <RecordMatch>[];
      for (final col in const ['red_score', 'blue_score']) {
        var q = _client
            .from('match_predictions')
            .select(
                'match_id,event_id,round,red_teams,blue_teams,red_score,blue_score,pre_red_win_prob')
            .eq('played', true);
        q = elimination ? q.gt('round', 2) : q.eq('round', 2);
        final rows = await q.order(col, ascending: false).limit(limit);
        for (final r in rows.whereType<Map<String, dynamic>>()) {
          final m = RecordMatch.fromRow(r);
          if (m != null) out.add(m);
        }
      }
      return out;
    } catch (e) {
      log.w('getTopScoringMatches failed: $e');
      return const [];
    }
  }

  /// Played qualification matches with the most lopsided frozen pre-match odds
  /// (the [limit] lowest and the [limit] highest `pre_red_win_prob`). Whichever
  /// side was the underdog and still won is an upset; the caller decides.
  Future<List<RecordMatch>> getUpsetCandidates({int limit = 40}) async {
    if (!enabled) return const [];
    try {
      final out = <RecordMatch>[];
      for (final ascending in const [true, false]) {
        final rows = await _client
            .from('match_predictions')
            .select(
                'match_id,event_id,round,red_teams,blue_teams,red_score,blue_score,pre_red_win_prob')
            .eq('played', true)
            .eq('round', 2)
            .not('pre_red_win_prob', 'is', null)
            .order('pre_red_win_prob', ascending: ascending)
            .limit(limit);
        for (final r in rows.whereType<Map<String, dynamic>>()) {
          final m = RecordMatch.fromRow(r);
          if (m != null) out.add(m);
        }
      }
      return out;
    } catch (e) {
      log.w('getUpsetCandidates failed: $e');
      return const [];
    }
  }

  /// Each team's season form as of [eventId] — TrueSkill rating and match
  /// count from this season's events that had already finished (written by the
  /// server's predictor). Fed to `PredictionEngine.build(priorRatings:,
  /// priorPlayed:)`; empty when the server has none, and the engine then falls
  /// back to event-only predictions exactly as before.
  Future<(Map<int, TrueSkillRating>, Map<int, int>)> getEventPriors(
      int eventId) async {
    if (!enabled) return (const <int, TrueSkillRating>{}, const <int, int>{});
    try {
      final rows = await _client
          .from('event_priors')
          .select('team_id,mu,sigma,played')
          .eq('event_id', eventId);
      final ratings = <int, TrueSkillRating>{};
      final played = <int, int>{};
      for (final r in rows.whereType<Map<String, dynamic>>()) {
        final id = (r['team_id'] as num?)?.toInt();
        final mu = (r['mu'] as num?)?.toDouble();
        final sigma = (r['sigma'] as num?)?.toDouble();
        if (id == null || mu == null || sigma == null) continue;
        ratings[id] = TrueSkillRating(mu: mu, sigma: sigma);
        played[id] = (r['played'] as num?)?.toInt() ?? 0;
      }
      return (ratings, played);
    } catch (e) {
      log.w('getEventPriors failed: $e');
      return (const <int, TrueSkillRating>{}, const <int, int>{});
    }
  }

  /// A team's season TrueSkill from the leaderboard plus its board rank (by
  /// conservative score) and how many teams the season has rated. Rating null
  /// when the team is not on the board; rank null when the count fails.
  Future<(TrueSkillRating?, int, int?, int)> getTeamSeasonRating(
      int seasonId, int teamId) async {
    if (!enabled) return (null, 0, null, 0);
    try {
      final row = await _client
          .from('trueskill_ratings')
          .select('mu,sigma,played')
          .eq('season_id', seasonId)
          .eq('team_id', teamId)
          .maybeSingle();
      if (row == null) return (null, 0, null, 0);
      final rating = TrueSkillRating(
        mu: (row['mu'] as num).toDouble(),
        sigma: (row['sigma'] as num).toDouble(),
      );
      final played = (row['played'] as num?)?.toInt() ?? 0;
      try {
        final ahead = await _client
            .from('trueskill_ratings')
            .select('team_id')
            .eq('season_id', seasonId)
            .gt('conservative', rating.conservative)
            .limit(1)
            .count(CountOption.exact);
        final total = await _client
            .from('trueskill_ratings')
            .select('team_id')
            .eq('season_id', seasonId)
            .limit(1)
            .count(CountOption.exact);
        return (rating, played, ahead.count + 1, total.count);
      } catch (e) {
        log.w('getTeamSeasonRating rank failed: $e');
        return (rating, played, null, 0);
      }
    } catch (e) {
      log.w('getTeamSeasonRating failed: $e');
      return (null, 0, null, 0);
    }
  }

  /// The season board's lines (see [SeasonCutoffs]): its size and the
  /// conservative rating at rank 100 and at the top-10% line. Null when the
  /// board can't be read.
  Future<SeasonCutoffs?> getSeasonCutoffs(int seasonId) async {
    if (!enabled) return null;
    try {
      final count = await _client
          .from('trueskill_ratings')
          .select('team_id')
          .eq('season_id', seasonId)
          .limit(1)
          .count(CountOption.exact);
      final total = count.count;
      if (total == 0) return null;
      Future<double?> at(int rank) async {
        if (rank > total) return null;
        final rows = await _client
            .from('trueskill_ratings')
            .select('conservative')
            .eq('season_id', seasonId)
            .order('conservative', ascending: false)
            .range(rank - 1, rank - 1);
        final v = rows.isEmpty ? null : rows.first['conservative'];
        return v is num ? v.toDouble() : null;
      }

      final (top100, tenth) = await (
        at(100),
        at(SeasonCutoffs.tenthRank(total)),
      ).wait;
      return SeasonCutoffs(total: total, top100: top100, topTenth: tenth);
    } catch (e) {
      log.w('getSeasonCutoffs failed: $e');
      return null;
    }
  }

  /// The rating one team carried into each of [eventIds] (`event_priors`).
  Future<Map<int, (TrueSkillRating, int)>> getTeamPriors(
      int teamId, Iterable<int> eventIds) async {
    final ids = eventIds.where((id) => id > 0).toSet().toList();
    if (!enabled || ids.isEmpty) return const {};
    try {
      final rows = await _client
          .from('event_priors')
          .select('event_id,mu,sigma,played')
          .eq('team_id', teamId)
          .inFilter('event_id', ids);
      return {
        for (final r in rows.whereType<Map<String, dynamic>>())
          if (r['event_id'] is num && r['mu'] is num && r['sigma'] is num)
            (r['event_id'] as num).toInt(): (
              TrueSkillRating(
                mu: (r['mu'] as num).toDouble(),
                sigma: (r['sigma'] as num).toDouble(),
              ),
              (r['played'] as num?)?.toInt() ?? 0,
            ),
      };
    } catch (e) {
      log.w('getTeamPriors failed: $e');
      return const {};
    }
  }

  /// The server's forecast for one team at one event: (current rank,
  /// projected rank, division field size). Null when the event has no
  /// forecast yet (no published schedule).
  Future<(int?, int, int)?> getTeamEventProjection(
      int teamId, int eventId) async {
    if (!enabled) return null;
    try {
      final rows = await _client
          .from('event_predictions')
          .select('division_id,current_rank,projected_rank')
          .eq('event_id', eventId)
          .eq('team_id', teamId)
          .limit(1);
      final row = rows.whereType<Map<String, dynamic>>().firstOrNull;
      final projected = (row?['projected_rank'] as num?)?.toInt();
      if (row == null || projected == null) return null;
      final field = await _client
          .from('event_predictions')
          .select('team_id')
          .eq('event_id', eventId)
          .eq('division_id', (row['division_id'] as num).toInt())
          .limit(1)
          .count(CountOption.exact);
      final current = (row['current_rank'] as num?)?.toInt();
      return (current != null && current > 0 ? current : null, projected,
          field.count);
    } catch (e) {
      log.w('getTeamEventProjection failed: $e');
      return null;
    }
  }

  /// Events the server's predictor is currently polling as live, newest
  /// activity first: (event, scheduled matches, played). Empty on failure.
  Future<List<(VexEvent, int, int)>> getLiveEvents({int limit = 40}) async {
    if (!enabled) return const [];
    try {
      final status = await _client
          .from('prediction_status')
          .select('event_id,matches,played,last_run')
          .eq('state', 'live')
          .order('last_run', ascending: false)
          .limit(limit);
      final rows = status.whereType<Map<String, dynamic>>().toList();
      final ids = [for (final r in rows) (r['event_id'] as num).toInt()];
      if (ids.isEmpty) return const [];
      final events = await _client.from('events').select().inFilter('id', ids);
      final byId = {
        for (final e in events.whereType<Map<String, dynamic>>())
          (e['id'] as num).toInt(): VexEvent.fromSupabaseRow(e),
      };
      return [
        for (final r in rows)
          if (byId[(r['event_id'] as num).toInt()] case final e?)
            (
              e,
              (r['matches'] as num?)?.toInt() ?? 0,
              (r['played'] as num?)?.toInt() ?? 0,
            ),
      ];
    } catch (e) {
      log.w('getLiveEvents failed: $e');
      return const [];
    }
  }

  /// The out-of-sample scorecard (`prediction_accuracy`) for a season,
  /// summed over prediction sources: (matches, accuracy, log-loss, brier),
  /// plus the live source alone — predictions frozen before the match was
  /// played, as opposed to replays — as (matches, accuracy), or null when
  /// none have been scored yet.
  Future<((int, double, double, double), (int, double)?)?> getScorecard(
      int seasonId) async {
    if (!enabled) return null;
    try {
      final rows = await _client
          .from('prediction_accuracy')
          .select()
          .eq('season_id', seasonId);
      var n = 0;
      var acc = 0.0, ll = 0.0, brier = 0.0;
      (int, double)? live;
      for (final r in rows.whereType<Map<String, dynamic>>()) {
        final m = (r['matches'] as num?)?.toInt() ?? 0;
        final a = (r['accuracy'] as num?)?.toDouble() ?? 0;
        n += m;
        acc += m * a;
        ll += m * ((r['log_loss'] as num?)?.toDouble() ?? 0);
        brier += m * ((r['brier'] as num?)?.toDouble() ?? 0);
        if (r['pre_source'] == 'live' && m > 0) live = (m, a);
      }
      if (n == 0) return null;
      return ((n, acc / n, ll / n, brier / n), live);
    } catch (e) {
      log.w('getScorecard failed: $e');
      return null;
    }
  }

  /// Season form NOW for a set of teams (`season_form`, written by the
  /// server's predictor on the prediction model's scale) — the priors for
  /// forecasting an event whose schedule isn't published yet.
  Future<(Map<int, TrueSkillRating>, Map<int, int>)> getSeasonForm(
      int seasonId, Iterable<int> teamIds) async {
    final ids = teamIds.where((id) => id > 0).toSet().toList();
    final ratings = <int, TrueSkillRating>{};
    final played = <int, int>{};
    if (!enabled || ids.isEmpty) return (ratings, played);
    try {
      for (var i = 0; i < ids.length; i += 150) {
        final chunk =
            ids.sublist(i, i + 150 > ids.length ? ids.length : i + 150);
        final rows = await _client
            .from('season_form')
            .select('team_id,mu,sigma,played')
            .eq('season_id', seasonId)
            .inFilter('team_id', chunk);
        for (final r in rows.whereType<Map<String, dynamic>>()) {
          final id = (r['team_id'] as num).toInt();
          ratings[id] = TrueSkillRating(
            mu: (r['mu'] as num).toDouble(),
            sigma: (r['sigma'] as num).toDouble(),
          );
          played[id] = (r['played'] as num?)?.toInt() ?? 0;
        }
      }
    } catch (e) {
      log.w('getSeasonForm failed: $e');
    }
    return (ratings, played);
  }

  /// Season TrueSkill for a set of teams (e.g. an event's registered field).
  Future<Map<int, TrueSkillRating>> getSeasonRatingsFor(
      int seasonId, Iterable<int> teamIds) async {
    final ids = teamIds.where((id) => id > 0).toSet().toList();
    if (!enabled || ids.isEmpty) return const {};
    try {
      final out = <int, TrueSkillRating>{};
      for (var i = 0; i < ids.length; i += 150) {
        final chunk =
            ids.sublist(i, i + 150 > ids.length ? ids.length : i + 150);
        final rows = await _client
            .from('trueskill_ratings')
            .select('team_id,mu,sigma')
            .eq('season_id', seasonId)
            .inFilter('team_id', chunk);
        for (final r in rows.whereType<Map<String, dynamic>>()) {
          out[(r['team_id'] as num).toInt()] = TrueSkillRating(
            mu: (r['mu'] as num).toDouble(),
            sigma: (r['sigma'] as num).toDouble(),
          );
        }
      }
      return out;
    } catch (e) {
      log.w('getSeasonRatingsFor failed: $e');
      return const {};
    }
  }

  Future<VexEvent?> getEventById(int id) async {
    if (!enabled) return null;
    try {
      final row =
          await _client.from('events').select().eq('id', id).maybeSingle();
      return row == null ? null : VexEvent.fromSupabaseRow(row);
    } catch (e) {
      log.w('getEventById failed: $e');
      return null;
    }
  }

  Future<List<VexEvent>> getEventsBySkuTyped(String sku) async {
    final s = sanitizeFilterTerm(sku).toUpperCase();
    if (!enabled || s.isEmpty) return const [];
    try {
      final rows = await _client.from('events').select().eq('sku', s);
      return rows
          .whereType<Map<String, dynamic>>()
          .map(VexEvent.fromSupabaseRow)
          .toList(growable: false);
    } catch (e) {
      log.w('getEventsBySkuTyped failed: $e');
      return const [];
    }
  }

  Future<List<VexEvent>> getSeasonEventsTyped(int seasonId,
      {String? level}) async {
    if (!enabled) return const [];
    try {
      final rows = await _selectAll(() {
        var q = _client.from('events').select().eq('season_id', seasonId);
        if (level != null) q = q.eq('level', level);
        return q.order('id', ascending: true);
      });
      return rows.map(VexEvent.fromSupabaseRow).toList(growable: false);
    } catch (e) {
      log.w('getSeasonEventsTyped failed: $e');
      return const [];
    }
  }

  /// Every mirrored match of an event, all divisions.
  Future<List<VexMatch>> getEventMatchesTyped(int eventId) async {
    if (!enabled) return const [];
    try {
      final rows = await _selectAll(() => _client
          .from('event_matches')
          .select()
          .eq('event_id', eventId)
          .order('id', ascending: true));
      return rows.map(VexMatch.fromSupabaseRow).toList(growable: false);
    } catch (e) {
      log.w('getEventMatchesTyped failed: $e');
      return const [];
    }
  }

  Future<List<VexMatch>> getDivisionMatchesTyped(
      int eventId, int divisionId) async {
    if (!enabled) return const [];
    try {
      final rows = await _selectAll(() => _client
          .from('event_matches')
          .select()
          .eq('event_id', eventId)
          .eq('division_id', divisionId)
          .order('id', ascending: true));
      return rows.map(VexMatch.fromSupabaseRow).toList(growable: false);
    } catch (e) {
      log.w('getDivisionMatchesTyped failed: $e');
      return const [];
    }
  }

  /// An event's skills runs, with each run's team *number* filled in (the
  /// `team_skills` row carries only the id; the boards display the number).
  Future<List<SkillRun>> getEventSkillsTyped(int eventId) async {
    if (!enabled) return const [];
    try {
      final rows = await _selectAll(() => _client
          .from('team_skills')
          .select()
          .eq('event_id', eventId)
          .order('id', ascending: true));
      return await _skillRunsFromRows(rows);
    } catch (e) {
      log.w('getEventSkillsTyped failed: $e');
      return const [];
    }
  }

  Future<List<SkillRun>> _skillRunsFromRows(
      List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return const [];
    final numbers = {
      for (final t in await getTeamsByIds(
          rows.map((r) => (r['team_id'] as num?)?.toInt() ?? 0)))
        t.id: t.number,
    };
    return rows.map((row) {
      final teamId = (row['team_id'] as num?)?.toInt() ?? 0;
      return SkillRun.fromJson({
        'id': row['id'],
        'event': {'id': row['event_id'] ?? 0, 'name': ''},
        'team': {'id': teamId, 'name': numbers[teamId] ?? ''},
        'type': row['type'],
        'season': {'id': row['season_id'] ?? 0, 'name': ''},
        'rank': row['rank'] ?? 0,
        'score': row['score'] ?? 0,
        'attempts': row['attempts'] ?? 0,
      });
    }).toList(growable: false);
  }

  // ---- Shared model weights (cross-device learning) -------------------------

  /// Nets other devices have learned for this season, newest first.
  ///
  /// Only the weight strings come back — the caller re-scores each one on its
  /// own held-out matches and keeps whichever actually wins there. Nothing
  /// here is trusted on sight, so a malformed or hostile row costs a parse
  /// and nothing else.
  Future<List<String>> getSharedNets(int seasonId, {int limit = 10}) async {
    if (!enabled) return const [];
    try {
      final rows = await _client
          .from('model_nets')
          .select('weights')
          .eq('season_id', seasonId)
          .order('updated_at', ascending: false)
          .limit(limit);
      return rows
          .whereType<Map<String, dynamic>>()
          .map((r) => r['weights'] as String?)
          .whereType<String>()
          .toList(growable: false);
    } catch (e) {
      log.w('getSharedNets failed: $e');
      return const [];
    }
  }

  /// The newest net the server trained on this season's finished events and
  /// kept (it beat the previous net and plain TrueSkill on held-out matches;
  /// `model_release`, written only by the server). Null if there is none yet
  /// or the table isn't there.
  Future<String?> getModelRelease(int seasonId) async {
    if (!enabled) return null;
    try {
      final rows = await _client
          .from('model_release')
          .select('weights')
          .eq('season_id', seasonId)
          .eq('accepted', true)
          .order('trained_at', ascending: false)
          .limit(1);
      return rows.isEmpty ? null : rows.first['weights'] as String?;
    } catch (e) {
      log.w('getModelRelease failed: $e');
      return null;
    }
  }

  /// Publishes this device's net so teammates can try it.
  ///
  /// [deviceId] is a random per-install id, deliberately not the user id:
  /// the row is a model artefact, and tying it to an account would turn a
  /// weights table into a record of who was at which competition. The
  /// weights themselves are ~90 floats fitted to public match results — they
  /// carry no match history and nothing personal.
  Future<void> publishNet({
    required int seasonId,
    required String deviceId,
    required String weights,
    required int samples,
    required double heldOutLoss,
  }) async {
    // `model_nets` is writable by signed-in users only; an anonymous publish
    // can only be rejected, so don't spend the request.
    if (!enabled || _userId == null) return;
    try {
      await _client.from('model_nets').upsert({
        'season_id': seasonId,
        'device_id': deviceId,
        'weights': weights,
        'samples': samples,
        'held_out_loss': heldOutLoss,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (e) {
      _logWriteFailure('model_nets', e);
    }
  }

  // ---- Season skills leaderboard from typed rows ----------------------------

  Future<List<SkillRun>> getSeasonSkills(int seasonId,
      {int limit = 2000}) async {
    if (!enabled) return const [];
    try {
      // No `teams(...)` embed: there is no foreign key to embed along on the
      // MacServer (PGRST200). Numbers come from a second, batched lookup.
      final rows = await _selectAll(
        () => _client
            .from('team_skills')
            .select()
            .eq('season_id', seasonId)
            .order('score', ascending: false),
        max: limit,
      );
      return await _skillRunsFromRows(rows);
    } catch (e) {
      log.w('getSeasonSkills failed: $e');
      return const [];
    }
  }
}
