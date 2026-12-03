import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import 'app_providers.dart';
import 'data_providers.dart';

/// One live event as the server's predictor sees it.
class LiveEventSummary {
  final VexEvent event;
  final int matches;
  final int played;

  const LiveEventSummary(this.event, this.matches, this.played);

  double get progress => matches == 0 ? 0 : played / matches;
}

/// Events being played right now (the server polls them every minute).
/// Re-read on demand; the dashboard and the island share one fetch.
final liveEventsProvider =
    FutureProvider<List<LiveEventSummary>>((ref) async {
  final rows = await ref.watch(supabaseServiceProvider).getLiveEvents();
  final now = DateTime.now();
  // A league spans months but is only "on" on its match days: keep events
  // still running today, newest activity first (already ordered).
  final out = [
    for (final (e, m, p) in rows)
      if (e.isToday || (e.end != null && e.end!.isAfter(now)))
        LiveEventSummary(e, m, p),
  ];
  // Mid-schedule first (most to play first), then finished-today, then
  // events still waiting for a schedule.
  int bucket(LiveEventSummary e) =>
      e.matches == 0 ? 2 : (e.played < e.matches ? 0 : 1);
  out.sort((a, b) {
    final c = bucket(a).compareTo(bucket(b));
    if (c != 0) return c;
    return (b.matches - b.played).compareTo(a.matches - a.played);
  });
  return out;
});

/// How the model has done this season, scored on frozen pre-match odds.
class Scorecard {
  final int matches;
  final double accuracy;
  final double logLoss;
  final double brier;

  const Scorecard(this.matches, this.accuracy, this.logLoss, this.brier);
}

final scorecardProvider = FutureProvider<Scorecard?>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return null;
  final r = await ref.watch(supabaseServiceProvider).getScorecard(season.id);
  return r == null ? null : Scorecard(r.$1, r.$2, r.$3, r.$4);
});
