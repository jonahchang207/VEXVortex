import '../models/event.dart';
import '../models/match.dart';
import '../models/season.dart';
import '../models/skill.dart';
import '../models/team.dart';
import 'supabase_service.dart';
import 'vex_api_service.dart';

/// The apps' data source (web and iOS): **the MacServer's typed mirror
/// tables first, the MacServer's response cache for everything else.**
/// Neither is the VEX API — the server's sync daemon is the only API client
/// (see [ServerFeed]).
///
/// It is a drop-in [VexApiService], so no screen or provider changes shape:
/// each overridden read asks the mirror (teams, events, seasons, matches,
/// skills), and only when the mirror has nothing usable for the request does
/// it fall through to the inherited read — which, with a feed, is the
/// server's `api_cache` (rankings, awards, event teams, team-season lists
/// and everything else).
///
/// Live data: the server re-pulls events playing today every minute into
/// both the mirror and the cache; Tournament Mode reads through
/// `liveVexApiProvider` (cache only, refresh queued after 60 s).
class HybridVexApiService extends VexApiService {
  final SupabaseService mirror;

  HybridVexApiService(super.rotator, this.mirror, {super.feed});

  /// Mirror first; [api] when the mirror's answer isn't [usable].
  static Future<T> _mirrorFirst<T>(
    Future<T> Function() db,
    bool Function(T) usable,
    Future<T> Function() api,
  ) async {
    try {
      final value = await db();
      if (usable(value)) return value;
    } catch (_) {
      // The mirror is an optimisation; any failure just means "ask the API".
    }
    return api();
  }

  static bool _nonEmpty<E>(List<E> l) => l.isNotEmpty;

  // ---- Seasons -------------------------------------------------------------

  @override
  Future<List<Season>> getSeasons({int? programId, int? teamId}) {
    // Which seasons one team played is not mirrored as such.
    if (teamId != null) {
      return super.getSeasons(programId: programId, teamId: teamId);
    }
    return _mirrorFirst(
      () => mirror.getSeasonsTyped(programId: programId),
      _nonEmpty,
      () => super.getSeasons(programId: programId),
    );
  }

  @override
  Future<List<Season>> getActiveSeasons({int? programId}) => _mirrorFirst(
        () async => (await mirror.getSeasonsTyped(programId: programId))
            .where((s) => s.isActive)
            .toList(growable: false),
        _nonEmpty,
        () => super.getActiveSeasons(programId: programId),
      );

  // ---- Events --------------------------------------------------------------

  @override
  Future<VexEvent> getEvent(int eventId) async {
    final cached = await mirror.getEventById(eventId);
    return cached ?? super.getEvent(eventId);
  }

  @override
  Future<List<VexEvent>> getEventsBySku(String sku) => _mirrorFirst(
        () => mirror.getEventsBySkuTyped(sku),
        _nonEmpty,
        () => super.getEventsBySku(sku),
      );

  @override
  Future<List<VexEvent>> getSeasonEvents(
    int seasonId, {
    String? level,
    int? maxPages,
  }) =>
      _mirrorFirst(
        () => mirror.getSeasonEventsTyped(seasonId, level: level),
        _nonEmpty,
        () => super.getSeasonEvents(seasonId, level: level, maxPages: maxPages),
      );

  /// True when the mirror knows [eventId] starts more than a day from now —
  /// such an event cannot have results yet, so an empty mirror answer is the
  /// right answer and asking the API would only spend the shared Cloudflare
  /// budget. (The season skills board alone touches ~40 events, most of them
  /// upcoming Signature events.)
  Future<bool> _notStartedYet(int eventId) async {
    try {
      final start = (await mirror.getEventById(eventId))?.start;
      return start != null &&
          start.isAfter(DateTime.now().add(const Duration(days: 1)));
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<VexMatch>> getDivisionMatches(int eventId, int divisionId) =>
      _mirrorFirst(
        () => mirror.getDivisionMatchesTyped(eventId, divisionId),
        _nonEmpty,
        () async => await _notStartedYet(eventId)
            ? const <VexMatch>[]
            : await super.getDivisionMatches(eventId, divisionId),
      );

  @override
  Future<List<SkillRun>> getEventSkills(int eventId) => _mirrorFirst(
        () => mirror.getEventSkillsTyped(eventId),
        // A run whose team number didn't resolve would render as a blank
        // row; only trust the mirror when every run is complete.
        (runs) => runs.isNotEmpty && runs.every((r) => r.team.name.isNotEmpty),
        () async => await _notStartedYet(eventId)
            ? const <SkillRun>[]
            : await super.getEventSkills(eventId),
      );

  // ---- Teams ---------------------------------------------------------------

  @override
  Future<Team?> getTeamByNumber(String number, {int? programId}) async {
    final cached = await mirror.getTeamByNumber(number, programId: programId);
    return cached ?? super.getTeamByNumber(number, programId: programId);
  }

  @override
  Future<Team> getTeam(int teamId) async {
    final cached = await mirror.getTeamById(teamId);
    return cached ?? super.getTeam(teamId);
  }

  /// Names for a whole board in one mirror query; only ids the mirror lacks
  /// cost an API request.
  @override
  Future<List<Team>> getTeamsByIds(Iterable<int> ids) async {
    final wanted = ids.where((id) => id > 0).toSet();
    final found = await mirror.getTeamsByIds(wanted);
    final missing = wanted.difference(found.map((t) => t.id).toSet());
    if (missing.isEmpty) return found;
    try {
      return [...found, ...await super.getTeamsByIds(missing)];
    } catch (_) {
      return found;
    }
  }
}
