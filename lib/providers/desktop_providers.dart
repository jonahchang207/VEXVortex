import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import '../services/season_records.dart';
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

  /// Matches priced live — before they were played — and how many of those
  /// the model called; null until the first one is scored.
  final (int, double)? live;

  const Scorecard(this.matches, this.accuracy, this.logLoss, this.brier,
      {this.live});
}

final scorecardProvider = FutureProvider<Scorecard?>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return null;
  final r = await ref.watch(supabaseServiceProvider).getScorecard(season.id);
  if (r == null) return null;
  final (all, live) = r;
  return Scorecard(all.$1, all.$2, all.$3, all.$4, live: live);
});

/// The season's standout matches, from the server's priced matches. Any part
/// can be null (nothing priced yet, or the query failed); [events] holds the
/// events those records happened at.
class SeasonRecords {
  final ScoreRecord? qualScore;
  final ScoreRecord? elimScore;
  final UpsetRecord? upset;
  final Map<int, VexEvent> events;

  const SeasonRecords({
    this.qualScore,
    this.elimScore,
    this.upset,
    this.events = const {},
  });

  bool get isEmpty => qualScore == null && elimScore == null && upset == null;

  /// Every team id the records mention, for one batch name lookup.
  Iterable<int> get teamIds => [
        ...?qualScore?.teams,
        ...?elimScore?.teams,
        ...?upset?.winners,
      ];
}

final seasonRecordsProvider = FutureProvider<SeasonRecords?>((ref) async {
  final season = await ref.watch(activeSeasonProvider.future);
  if (season == null) return null;
  final db = ref.watch(supabaseServiceProvider);
  final (qual, elim, upsets) = await (
    db.getTopScoringMatches(elimination: false),
    db.getTopScoringMatches(elimination: true),
    db.getUpsetCandidates(),
  ).wait;
  final records = SeasonRecords(
    qualScore: SeasonRecordPicks.highestScore(qual),
    elimScore: SeasonRecordPicks.highestScore(elim),
    upset: SeasonRecordPicks.biggestUpset(upsets),
  );
  if (records.isEmpty) return null;
  final eventIds = {
    records.qualScore?.eventId,
    records.elimScore?.eventId,
    records.upset?.eventId,
  }.whereType<int>();
  final events = <int, VexEvent>{};
  await Future.wait([
    for (final id in eventIds)
      db.getEventById(id).then((e) {
        if (e != null) events[id] = e;
      }),
  ]);
  return SeasonRecords(
    qualScore: records.qualScore,
    elimScore: records.elimScore,
    upset: records.upset,
    events: events,
  );
});
