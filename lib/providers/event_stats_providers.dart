import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/event.dart';
import '../models/id_info.dart';
import '../models/match.dart';
import '../models/ranking.dart';
import '../models/skill.dart';
import '../services/advanced_stats.dart';
import '../services/engine_params.dart';
import '../services/event_stats.dart';
import '../services/forecast_service.dart';
import '../services/prediction_service.dart';
import '../services/supabase_service.dart';
import '../services/vex_api_service.dart';
import '../utils/logger.dart';
import '../utils/nn.dart';
import '../utils/trueskill.dart';
import 'app_providers.dart';

/// The server's FROZEN pre-match predictions for an event: match id →
/// P(red wins) as first priced before the match was played
/// (`match_predictions.pre_red_win_prob`, never overwritten). This is what
/// upsets are judged on when the server has them — nothing after the match
/// can have leaked into these numbers. Empty when unavailable.
final eventPreMatchOddsProvider =
    FutureProvider.family<Map<int, double>, int>((ref, eventId) async {
  if (!ref.watch(supabaseServiceProvider).enabled) return const {};
  try {
    final client = Supabase.instance.client;
    final out = <int, double>{};
    const page = 1000;
    for (var from = 0;; from += page) {
      final rows = await client
          .from('match_predictions')
          .select('match_id,pre_red_win_prob')
          .eq('event_id', eventId)
          .not('pre_red_win_prob', 'is', null)
          .order('match_id', ascending: true)
          .range(from, from + page - 1);
      for (final r in rows.whereType<Map<String, dynamic>>()) {
        final id = (r['match_id'] as num?)?.toInt();
        final p = (r['pre_red_win_prob'] as num?)?.toDouble();
        if (id != null && p != null) out[id] = p;
      }
      if (rows.length < page) break;
    }
    return out;
  } catch (e) {
    log.w('eventPreMatchOdds failed: $e');
    return const {};
  }
});

/// Every ranking row the team has (all seasons, all events) — one request,
/// read per event on the team's Events tab. Empty on failure: it decorates
/// rows that render fine without it.
final teamRankingsProvider =
    FutureProvider.family<List<Ranking>, int>((ref, teamId) async {
  try {
    return await ref.watch(vexApiProvider).getTeamRankings(teamId);
  } catch (_) {
    return const [];
  }
});

/// Season TrueSkill (the leaderboard's `trueskill_ratings`) for an event's
/// field. Keyed by (season id, `teamNamesKey` of the team ids).
final eventFieldRatingsProvider = FutureProvider.family<
    Map<int, TrueSkillRating>, (int, String)>((ref, key) async {
  final (seasonId, idCsv) = key;
  final ids = [for (final s in idCsv.split(',')) ?int.tryParse(s)];
  if (ids.isEmpty) return const {};
  return ref.watch(supabaseServiceProvider).getSeasonRatingsFor(seasonId, ids);
});

/// The season board's lines (its size, the #100 rating and the top-10%
/// line), for an event's field strength. One read per season per session.
final seasonCutoffsProvider = FutureProvider.family<SeasonCutoffs?, int>(
  (ref, seasonId) =>
      ref.watch(supabaseServiceProvider).getSeasonCutoffs(seasonId),
);

/// One team's OPR/DPR/CCWM at one (finished) event, ranked within its
/// division. Reads the event's mirrored matches — one query — and is null
/// when the event has no scored qualification matches for the team.
final teamEventAdvancedProvider =
    FutureProvider.family<TeamEventAdvanced?, (int, int)>((ref, key) async {
  final (teamId, eventId) = key;
  try {
    final matches =
        await ref.watch(supabaseServiceProvider).getEventMatchesTyped(eventId);
    final mine = matches.where((m) => m.involvesTeam(teamId)).toList();
    if (mine.isEmpty) return null;
    final division = mine.first.division.id;
    final field = [
      for (final m in matches)
        if (m.division.id == division) m,
    ];
    return TeamEventAdvanced.of(AdvancedStats.compute(field), teamId);
  } catch (_) {
    return null;
  }
});

/// The forecast for [teamId] at [event] — the same computation the event's
/// Forecast tab runs (schedule-based once matches exist, season-form based
/// before), reduced to that one team. Null when the event can't be
/// forecast yet, or the team isn't in the field.
Future<TeamForecastView?> loadTeamEventForecast({
  required VexApiService api,
  required SupabaseService db,
  required EngineParams params,
  required MatchNet net,
  required VexEvent event,
  required int teamId,
}) async {
  try {
    final divisions = [...event.divisions]
      ..sort((a, b) => (a.order ?? 99).compareTo(b.order ?? 99));
    List<VexMatch>? matches;
    Division? division;
    for (final d in divisions) {
      final m = await api.getDivisionMatches(event.id, d.id);
      if (m.any((x) => x.involvesTeam(teamId))) {
        matches = [...m]..sort(VexMatch.chronological);
        division = d;
        break;
      }
    }

    if (matches != null && division != null) {
      final results = await Future.wait<Object>([
        api.getDivisionRankings(event.id, division.id),
        api.getEventSkills(event.id),
        db.getEventPriors(event.id),
      ]);
      final rankings = results[0] as List<Ranking>;
      final skills = results[1] as List<SkillRun>;
      final (priors, played) =
          results[2] as (Map<int, TrueSkillRating>, Map<int, int>);
      final engine = PredictionEngine.build(
        matches: matches,
        skills: skills,
        rankings: rankings,
        priorRatings: priors,
        priorPlayed: played,
        params: params,
        net: net,
      );
      if (!engine.hasSignal) return null;
      final forecast = EventForecast.build(
        engine: engine,
        matches: matches,
        rankings: rankings,
        eventId: event.id,
      );
      if (!forecast.informative) return null;
      return TeamForecastView.of(forecast, teamId);
    }

    if (event.isPast) return null;
    // No schedule yet: the registered field ranked by season form.
    final teams = (await api.getEventTeams(event.id))
        .where((t) => t.registered != false && t.id > 0)
        .toList();
    if (!teams.any((t) => t.id == teamId)) return null;
    final (form, played) =
        await db.getSeasonForm(event.season.id, teams.map((t) => t.id));
    final engine = PredictionEngine.build(
      matches: const [],
      priorRatings: form,
      priorPlayed: played,
      params: params,
      net: net,
    );
    final forecast = EventForecast.buildPreSchedule(
      engine: engine,
      teams: [for (final t in teams) (t.id, t.number)],
      eventId: event.id,
      beta: params.beta,
    );
    if (!forecast.informative) return null;
    return TeamForecastView.of(forecast, teamId);
  } catch (e) {
    log.w('loadTeamEventForecast failed: $e');
    return null;
  }
}
