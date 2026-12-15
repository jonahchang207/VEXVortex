import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import '../models/ranking.dart';
import '../services/data_sync_service.dart';
import '../services/team_outlook_service.dart';
import 'app_providers.dart';
import 'data_providers.dart';

/// Your team's season as the model sees it — rating, board rank, form, and
/// what it expects at the next event. The same assembly the team page uses,
/// for the Home board's "your team" panel.
final myOutlookProvider = FutureProvider<TeamOutlook?>((ref) async {
  final team = (await ref.watch(myTeamProvider.future))?.data;
  if (team == null) return null;
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return null;
  final events =
      (await ref.watch(myEventsProvider.future))?.data ?? const <VexEvent>[];
  return loadTeamOutlook(
    db: ref.watch(supabaseServiceProvider),
    api: ref.watch(vexApiProvider),
    teamId: team.id,
    seasonId: season.id,
    events: events,
  );
});

/// Your record across this season's events, summed from the team's ranking
/// rows (one per event division played).
class SeasonRecord {
  final int wins;
  final int losses;
  final int ties;
  final int events;

  /// Best qualification rank reached at any event this season.
  final int? bestRank;
  final int? highScore;

  const SeasonRecord({
    this.wins = 0,
    this.losses = 0,
    this.ties = 0,
    this.events = 0,
    this.bestRank,
    this.highScore,
  });

  int get played => wins + losses + ties;

  /// Wins count 1, ties half — the convention VEX win percentages use.
  double? get winRate => played == 0 ? null : (wins + ties / 2) / played;

  /// Sums [rankings] that belong to [seasonEventIds].
  static SeasonRecord from(
    Iterable<Ranking> rankings,
    Set<int> seasonEventIds,
  ) {
    var w = 0, l = 0, t = 0;
    int? best, high;
    final events = <int>{};
    for (final r in rankings) {
      if (!seasonEventIds.contains(r.event.id)) continue;
      w += r.wins;
      l += r.losses;
      t += r.ties;
      events.add(r.event.id);
      if (r.rank > 0 && (best == null || r.rank < best)) best = r.rank;
      final hs = r.highScore;
      if (hs != null && (high == null || hs > high)) high = hs;
    }
    return SeasonRecord(
      wins: w,
      losses: l,
      ties: t,
      events: events.length,
      bestRank: best,
      highScore: high,
    );
  }
}

final mySeasonRecordProvider = FutureProvider<SeasonRecord?>((ref) async {
  final events = (await ref.watch(myEventsProvider.future))?.data;
  if (events == null) return null;
  final rankings = await ref.watch(myRankingsProvider.future);
  return SeasonRecord.from(rankings, {for (final e in events) e.id});
});

/// Every V5RC competition of the active season, worldwide — what the map
/// draws a state's competitions from. One mirror read (~1,300 rows), cached
/// for the session; a failed read is an error, not an empty season.
final seasonEventsProvider = FutureProvider<List<VexEvent>>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return const [];
  final result = await ref
      .watch(dataSyncProvider)
      .fetchWithFallback(
        cacheKey: 'events:season:${season.id}',
        remote: () =>
            ref.watch(vexApiProvider).getSeasonEvents(season.id, maxPages: 20),
        decode: (json) => decodeList(json, VexEvent.fromJson),
      );
  return result.data;
});
