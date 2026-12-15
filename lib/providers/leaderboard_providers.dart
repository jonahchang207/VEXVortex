import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/constants.dart';
import '../models/event.dart';
import '../models/match.dart';
import '../models/skill.dart';
import '../models/team.dart';
import '../services/data_sync_service.dart';
import '../services/model_tuner.dart';
import '../utils/logger.dart';
import '../utils/nn.dart';
import '../utils/trueskill.dart';
import 'app_providers.dart';
import 'data_providers.dart';

/// The model's learned parameters — seeded by the offline backtest, then
/// continuously refined on-device by [ModelTuner] as new match data lands.
final engineParamsProvider = StateProvider<EngineParams>(
  (ref) => ModelTuner.load(ref.watch(sharedPreferencesProvider)),
);

/// The neural net this device predicts with: whatever it has last learned
/// from its own corpus or adopted from a teammate, falling back to the
/// exact-baseline pass-through. Watched by every prediction call site so a
/// newly-learned net takes effect without a restart.
final learnedNetProvider = StateProvider<MatchNet>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  // A device that hasn't learned a net of its own (every web visitor; the
  // web never trains) predicts with the server's season-trained one as soon
  // as it loads. A device that has keeps its own: the server's net is one of
  // the candidates it re-scores on its own matches (see _learn).
  if (!ModelTuner.hasLocalNet(prefs)) {
    ref.listen(modelReleaseProvider, (_, next) {
      final net = MatchNet.deserialize(next.valueOrNull);
      if (net != null) ref.controller.state = net;
    }, fireImmediately: true);
  }
  return ModelTuner.loadNet(prefs);
});

/// The server's newest kept net for the active season (weights), or null.
final modelReleaseProvider = FutureProvider<String?>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return null;
  return ref.watch(supabaseServiceProvider).getModelRelease(season.id);
});

/// A stable random id for this install, used only to key this device's row
/// in the shared weights table. Not the user id — see
/// `docs/SUPABASE_MODEL_NETS.sql` for why that distinction matters.
final deviceIdProvider = Provider<String>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  var id = prefs.getString('model.deviceId');
  if (id == null) {
    final r = Random();
    id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    prefs.setString('model.deviceId', id);
  }
  return id;
});

/// Full team records (number, name, organisation, robot, location) for a
/// batch of team ids, keyed by a comma-joined id list so Riverpod caches per
/// batch.
///
/// The rankings/skills/TrueSkill endpoints identify teams only by *number*
/// ("1698V"); everything else lives on the team record. One `id[]` request
/// covers 250 teams, so a 100-row board costs a single call. Missing ids
/// simply don't appear — every call site falls back to the number alone.
final teamRecordsProvider =
    FutureProvider.family<Map<int, Team>, String>((ref, idCsv) async {
  final ids = idCsv
      .split(',')
      .map(int.tryParse)
      .whereType<int>()
      .toList(growable: false);
  if (ids.isEmpty) return const {};
  try {
    final teams = await ref.watch(vexApiProvider).getTeamsByIds(ids);
    return {for (final t in teams) t.id: t};
  } catch (_) {
    // Team details are decoration; a board must never fail because of them.
    return const {};
  }
});

/// Real team names (e.g. "Ada's Automatons") for a batch of team ids, keyed
/// like [teamRecordsProvider] — it is a view of the same fetch, so asking for
/// both costs one request.
final teamNamesProvider =
    FutureProvider.family<Map<int, String>, String>((ref, idCsv) async {
  final teams = await ref.watch(teamRecordsProvider(idCsv).future);
  return {
    for (final t in teams.values)
      if ((t.teamName ?? '').trim().isNotEmpty) t.id: t.teamName!.trim(),
  };
});

/// The [teamNamesProvider] key for a set of ids.
///
/// Sorted and deduped so the key describes *which* teams, not what order they
/// happen to be listed in. Without that, re-sorting the skills board
/// (combined → driver → programming) permutes the ids, produces a different
/// key, and re-fetches names the app already has.
String teamNamesKey(Iterable<int> ids) {
  final unique = ids.where((id) => id > 0).toSet().toList()..sort();
  return unique.join(',');
}

/// Which event the skills leaderboard is scoped to. Null = season-wide
/// (aggregated from the Supabase `team_skills` table).
final leaderboardEventProvider = StateProvider<VexEvent?>((ref) => null);

enum SkillsSort { combined, driver, programming }

final skillsSortProvider =
    StateProvider<SkillsSort>((ref) => SkillsSort.combined);

/// VEX V5 Robotics Competition only (owner decision, 2026-10-17).
///
/// Event skills feeds can carry teams from other programs — the V5 skills board
/// once ranked "Ten Ton (TNTN)" first with 216 + 216 and zero runs, a team that
/// is not in the V5 team list at all. Teams come from the mirror first (which
/// only holds V5), and only the few it lacks cost an API lookup; a team is
/// dropped only when its record POSITIVELY says it belongs to another program.
/// If the lookup fails we keep everyone: a flaky network must never remove
/// legitimate teams from the board.
Future<List<SkillsStanding>> _onlyV5(
    Ref ref, List<SkillsStanding> standings) async {
  if (standings.isEmpty) return standings;
  final top = [...standings]..sort((a, b) => b.combined.compareTo(a.combined));
  final ids = top.take(150).map((s) => s.team.id).where((id) => id > 0).toSet();
  if (ids.isEmpty) return standings;
  try {
    final teams = await ref.read(vexApiProvider).getTeamsByIds(ids);
    final foreign = {
      for (final t in teams)
        if (t.program != null &&
            t.program!.id != 0 &&
            t.program!.id != AppConstants.v5rcProgramId)
          t.id,
    };
    if (foreign.isEmpty) return standings;
    log.i('Skills board: dropped ${foreign.length} non-V5 team(s): $foreign');
    return standings.where((s) => !foreign.contains(s.team.id)).toList();
  } catch (_) {
    return standings;
  }
}

/// The events the season skills board draws from, in start order: the
/// season's Signature and Worlds events plus the team's own, minus any that
/// have not started (they have no runs, and each would cost an API request).
/// Undated events sort last.
List<VexEvent> startedSkillsTargets(Iterable<VexEvent> targets,
    {DateTime? now}) {
  final at = now ?? DateTime.now();
  return [
    for (final e in targets)
      if (e.start == null || !e.start!.isAfter(at)) e,
  ]..sort(compareEventStart);
}

/// Started events behind the season-scope skills board. Empty means the board
/// is empty because nothing has started — the screen says so.
final skillsSeasonTargetsProvider =
    FutureProvider<List<VexEvent>>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return const [];

  final index = await ref.watch(eventIndexProvider.future);
  final myEvents =
      ref.read(myEventsProvider).valueOrNull?.data ?? const <VexEvent>[];
  return startedSkillsTargets({
    for (final e in index)
      if (e.season.id == season.id &&
          (e.level == 'Signature' || e.level == 'World'))
        e.id: e,
    for (final e in myEvents)
      if (e.season.id == season.id) e.id: e,
  }.values);
});

/// Skills standings for the selected scope, already aggregated per team.
final skillsLeaderboardProvider =
    FutureProvider<SyncResult<List<SkillsStanding>>>((ref) async {
  final event = ref.watch(leaderboardEventProvider);
  final api = ref.watch(vexApiProvider);
  final sync = ref.watch(dataSyncProvider);

  if (event != null) {
    // Event scope: VEX API first, Supabase JSON cache as fallback.
    final result = await sync.fetchWithFallback<List<SkillRun>>(
      cacheKey: 'skills:event:${event.id}',
      remote: () => api.getEventSkills(event.id),
      decode: (json) => decodeList(json, SkillRun.fromJson),
    );
    return SyncResult(
      await _onlyV5(ref, SkillsStanding.fromRuns(result.data)),
      fromCache: result.fromCache,
      lastUpdated: result.lastUpdated,
    );
  }

  // Season scope: LIVE from the VEX API — skills aggregated across the
  // season's premier events (Signature/Worlds) plus the user's own events
  // that have started. No Supabase dependency.
  final events = (await ref.watch(skillsSeasonTargetsProvider.future))
      .take(40)
      .toList();
  final runs = <SkillRun>[];
  for (var i = 0; i < events.length; i += 5) {
    final chunk = events.sublist(i, i + 5 > events.length ? events.length : i + 5);
    await Future.wait(chunk.map((e) async {
      try {
        runs.addAll(await api.getEventSkills(e.id));
      } catch (_) {/* one event failing shouldn't sink the board */}
    }));
  }
  return SyncResult(await _onlyV5(ref, SkillsStanding.fromRuns(runs)),
      fromCache: false);
});

/// One row of the local TrueSkill leaderboard.
class TrueSkillStanding {
  final int teamId;
  final String teamNumber;
  final TrueSkillRating rating;
  final int played;

  const TrueSkillStanding({
    required this.teamId,
    required this.teamNumber,
    required this.rating,
    required this.played,
  });
}

class TrueSkillBoard {
  final List<TrueSkillStanding> standings;
  final int matchCount;
  final int eventCount;

  /// True when served from the precomputed `trueskill_ratings` table
  /// (season-wide coverage) rather than the device's own match corpus.
  final bool precomputed;
  final DateTime? syncedAt;

  const TrueSkillBoard({
    this.standings = const [],
    this.matchCount = 0,
    this.eventCount = 0,
    this.precomputed = false,
    this.syncedAt,
  });
}

/// Local TrueSkill, computed on-device from every cached match of the
/// **current season** (each game is different — ratings never cross
/// seasons). Sources: the Supabase `event_matches` mirror, which grows as
/// events are browsed and tournament mode runs.
final trueSkillLeaderboardProvider =
    FutureProvider<TrueSkillBoard>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return const TrueSkillBoard();
  final supabase = ref.watch(supabaseServiceProvider);

  // Season-wide precomputed ratings win when available (full coverage,
  // kept current by the MacServer's predictor daemon). Only the board's top
  // [AppConstants.leaderboardLimit] are fetched — the server already ranks
  // them by μ − 3σ.
  final pre = await supabase.getPrecomputedTrueSkill(season.id);
  if (pre.isNotEmpty) {
    final standings = [
      for (final row in pre)
        TrueSkillStanding(
          teamId: (row['team_id'] as num?)?.toInt() ?? 0,
          teamNumber: row['team_number'] as String? ?? '—',
          rating: TrueSkillRating(
            mu: (row['mu'] as num?)?.toDouble() ?? TrueSkill.mu0,
            sigma: (row['sigma'] as num?)?.toDouble() ?? TrueSkill.sigma0,
          ),
          played: (row['played'] as num?)?.toInt() ?? 0,
        ),
    ]..sort((a, b) => b.rating.conservative.compareTo(a.rating.conservative));

    // Learning must not ride on which board won. Precomputed ratings have
    // existed since the full-history seed, and because this early return sat
    // in front of the tuner, the self-training loop had not executed since —
    // the board looked alive while nothing was learning. The corpus fetch is
    // off the critical path, so the board still renders immediately.
    // (Not on the web, which never learns — see [_learn] — so it shouldn't
    // download the corpus either.)
    if (!kIsWeb) {
      unawaited(
        supabase.getSeasonMatches(season.id).then(
              (m) => _learn(ref, m, season.id,
                  ref.read(sharedPreferencesProvider)),
            ),
      );
    }

    // No match count: a top-100 slice can't say how many matches the season
    // has had, and the header doesn't claim one.
    return TrueSkillBoard(
      standings: standings,
      precomputed: true,
      syncedAt: DateTime.tryParse(pre.first['updated_at'] as String? ?? ''),
    );
  }

  final matches = await supabase.getSeasonMatches(season.id);

  // Dedupe, keep scored 2-alliance QUALIFICATION matches, in play order.
  // The round filter is not cosmetic: rating practice scrimmages and
  // hand-picked elimination alliances is what makes a board disagree with
  // every other VEX rating system below the very top.
  final byId = <int, VexMatch>{for (final m in matches) m.id: m};
  final scored = byId.values
      .where((m) =>
          m.isQualification &&
          m.hasResult &&
          m.red != null &&
          m.blue != null &&
          m.red!.score != null &&
          m.blue!.score != null &&
          m.red!.teams.isNotEmpty &&
          m.blue!.teams.isNotEmpty)
      .toList()
    ..sort((a, b) {
      final at = a.started ?? a.scheduled;
      final bt = b.started ?? b.scheduled;
      if (at != null && bt != null) return at.compareTo(bt);
      return a.id.compareTo(b.id);
    });

  final ratings = <int, TrueSkillRating>{};
  final played = <int, int>{};
  final names = <int, String>{};
  final events = <int>{};

  for (final m in scored) {
    events.add(m.event.id);
    final red = m.red!, blue = m.blue!;
    final rs = red.score!, bs = blue.score!;
    List<TrueSkillRating> of(Alliance a) => [
          for (final t in a.teams) ratings[t.team.id] ?? const TrueSkillRating(),
        ];
    final (List<TrueSkillRating> upA, List<TrueSkillRating> upB) = rs >= bs
        ? TrueSkill.rateTwoTeams(of(red), of(blue), draw: rs == bs)
        : TrueSkill.rateTwoTeams(of(blue), of(red));
    final newRed = rs >= bs ? upA : upB;
    final newBlue = rs >= bs ? upB : upA;
    for (final (i, t) in red.teams.indexed) {
      ratings[t.team.id] = newRed[i];
      played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      if (t.team.name.isNotEmpty) names[t.team.id] = t.team.name;
    }
    for (final (i, t) in blue.teams.indexed) {
      ratings[t.team.id] = newBlue[i];
      played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      if (t.team.name.isNotEmpty) names[t.team.id] = t.team.name;
    }
  }

  final standings = [
    for (final e in ratings.entries)
      TrueSkillStanding(
        teamId: e.key,
        teamNumber: names[e.key] ?? '#${e.key}',
        rating: e.value,
        played: played[e.key] ?? 0,
      ),
  ]..sort((a, b) => b.rating.conservative.compareTo(a.rating.conservative));

  // Continuous learning: every recompute over a meaningfully-grown corpus
  // retunes the rating parameters AND fine-tunes the net in the background,
  // then trades nets with the rest of the team. New event browsed or
  // tournament snapshot cached → the model gets a little sharper, for
  // everyone, not just whoever browsed it.
  final prefs = ref.read(sharedPreferencesProvider);
  unawaited(_learn(ref, scored, season.id, prefs));

  return TrueSkillBoard(
    // Same cap as the server-ranked board (the ratings above were computed
    // for every team seen; only the top of them is shown).
    standings: standings.take(AppConstants.leaderboardLimit).toList(),
    matchCount: scored.length,
    eventCount: events.length,
  );
});

/// Events a learning round replays. The MacServer holds whole seasons (a
/// season is hundreds of thousands of matches), and replaying that is
/// intractable — see [CorpusReplay.sampleEvents]. 16 events spread across the
/// season is ~1,000 clean qualification matches: seconds of work, off the UI
/// isolate, and enough for the ~90-weight net.
const _learnEvents = 16;

/// Hard stop if a sampled corpus is somehow still huge (e.g. 16 enormous
/// events), so a learning round can never run away.
const _maxLearnCorpus = 3000;

/// One learning round: train locally on what this device has seen, publish
/// the result, then see whether anyone else's net does better on our data.
///
/// Every step is best-effort and off the UI path — a device that is offline,
/// signed out, or has too small a corpus simply keeps predicting with what
/// it already has.
Future<void> _learn(
  Ref ref,
  List<VexMatch> corpus,
  int seasonId,
  SharedPreferences prefs,
) async {
  final supabase = ref.read(supabaseServiceProvider);

  // The web build never learns: Flutter web has no isolates, so `compute()`
  // would run the replay on the page's only thread and freeze it.
  if (kIsWeb) return;

  // Learn from a bounded, evenly spread sample of events, never the whole
  // season: measured on the Dart VM, replaying Override's 5,239 clean
  // qualification matches took 510 s (the OPR solve is cubic in teams).
  final sampled = CorpusReplay.sampleEvents(corpus, maxEvents: _learnEvents);
  if (CorpusReplay.clean(sampled).length > _maxLearnCorpus) {
    log.w('Skipping on-device learning: even $_learnEvents sampled events '
        'exceed the $_maxLearnCorpus-match budget.');
    return;
  }
  corpus = sampled;

  final tuned =
      await ModelTuner.maybeRetune(seasonMatches: corpus, prefs: prefs);
  if (tuned != null) {
    ref.read(engineParamsProvider.notifier).state = tuned.params;
    ref.read(learnedNetProvider.notifier).state = tuned.net;
    // Only publish a net that actually earned its place — heldOutLoss is
    // infinite when the corpus was too small to validate on.
    if (tuned.heldOutLoss.isFinite) {
      await supabase.publishNet(
        seasonId: seasonId,
        deviceId: ref.read(deviceIdProvider),
        weights: tuned.net.serialize(),
        samples: tuned.corpusSize,
        heldOutLoss: tuned.heldOutLoss,
      );
    }
  }

  // Pull teammates' nets and the server's, and keep one only if it beats
  // ours on OUR matches.
  final release = await supabase.getModelRelease(seasonId);
  final adopted = await ModelTuner.adoptBestShared(
    candidateWeights: [
      ...await supabase.getSharedNets(seasonId),
      ?release,
    ],
    seasonMatches: corpus,
    prefs: prefs,
  );
  if (adopted != null) {
    ref.read(learnedNetProvider.notifier).state = adopted;
  }
}

/// The scoping options offered in the leaderboard event picker: season-wide
/// plus each of the team's events.
final leaderboardScopeChoicesProvider = Provider<List<VexEvent>>((ref) {
  final events = ref.watch(myEventsProvider).valueOrNull?.data ?? const <VexEvent>[];
  return [...events]..sort(VexEvent.byTime);
});
