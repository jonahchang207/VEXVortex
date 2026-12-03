import '../models/match.dart';
import '../models/skill.dart';
import '../utils/nn.dart';
import '../utils/trueskill.dart';
import 'engine_params.dart';
import 'prediction_service.dart';

/// Turns a raw match corpus into training rows.
///
/// The rows are produced by [PredictionEngine] itself: for each event, an
/// engine is built from everything that happened *earlier in the season*,
/// then every match of that event is featurised through the same
/// `featuresFor` the app calls when it draws a win bar. That is deliberately
/// the app's real information state — what you know when you open an event —
/// so nothing leaks backwards from results that hadn't happened yet, and the
/// training distribution is the serving distribution.
abstract final class CorpusReplay {
  /// Chronologically ordered, decisive, fully-populated qualification
  /// matches only — training on practice scrimmages and correlated elim
  /// alliances teaches the net a distribution it never serves.
  static List<VexMatch> clean(List<VexMatch> matches) => matches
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

  /// One [MatchSample] per decisive match, in play order.
  ///
  /// Draws are rated but not emitted: a tie is not a 50% label, it's an
  /// outcome the binary head can't represent, and folding it in as 0.5 drags
  /// every prediction toward the middle.
  /// How many matches may be scored before the engine is rebuilt within an
  /// event. The app rebuilds whenever a screen refreshes, so predictions
  /// mid-event already account for that event's completed matches; replaying
  /// a whole event off its opening state would train the net on a blindness
  /// the app doesn't actually have. Rebuilding per match would be exact but
  /// re-runs the ridge solve in AdvancedStats every time, so this trades a
  /// little fidelity for staying fast enough to run on a phone.
  static const int rebuildEvery = 12;

  /// [rebuildEvery] defaults to the app's cadence ([CorpusReplay.rebuildEvery]);
  /// the offline trainer may raise it to trade a little fidelity for speed on
  /// season-sized corpora, since every rebuild re-solves the OPR system.
  ///
  /// [skillsByEvent] supplies each event's skills runs, which seed the
  /// engine's prior exactly as the event-detail screen does. The on-device
  /// tuner has no skills corpus and passes none — its rows then carry a zero
  /// prior feature, which is the same thing inference sees when skills
  /// haven't loaded. The offline trainer does pass them, so the weights it
  /// ships are fitted on the app's full information state.
  ///
  /// Season form reaches each event as precomputed **ratings** (TrueSkill μ/σ
  /// and match counts from earlier events, via [absorbSeason]) — exactly what
  /// the server and app serve with. That is also what makes full-season
  /// training possible: the old form passed every earlier match as
  /// `priorMatches`, and each engine rebuild re-solved OPR over the whole
  /// season (cubic). Measured on Push Back (91k matches), carrying ratings in
  /// lifts the shipped net from 74.0 % to 75.4 % accuracy and log-loss
  /// 0.515 → 0.505 versus event-only predictions (tool/eval_priors.dart).
  static List<MatchSample> samples(
    List<VexMatch> corpus, {
    EngineParams params = EngineParams.defaults,
    Map<int, List<SkillRun>> skillsByEvent = const {},
    int rebuildEvery = CorpusReplay.rebuildEvery,
  }) {
    final ordered = clean(corpus);
    final samples = <MatchSample>[];
    // Season state from events already replayed — never the event being
    // predicted, so nothing leaks backwards from a result we don't have yet.
    final seasonRatings = <int, TrueSkillRating>{};
    final seasonPlayed = <int, int>{};

    // Group into events, preserving chronological order of first appearance.
    final byEvent = <int, List<VexMatch>>{};
    for (final m in ordered) {
      byEvent.putIfAbsent(m.event.id, () => []).add(m);
    }

    for (final entry in byEvent.entries) {
      final eventSoFar = <VexMatch>[];
      final (priorR, priorN) =
          priorsFor(entry.value, seasonRatings, seasonPlayed);
      PredictionEngine? engine;
      for (final m in entry.value) {
        if (engine == null || eventSoFar.length % rebuildEvery == 0) {
          engine = PredictionEngine.build(
            matches: eventSoFar,
            priorRatings: priorR,
            priorPlayed: priorN,
            skills: skillsByEvent[entry.key] ?? const [],
            params: params,
            net: MatchNet.baseline(), // features don't depend on the net
          );
        }
        if (m.red!.score != m.blue!.score) {
          // Draws are rated but carry no binary label.
          final built = engine.featuresFor(m);
          if (built != null) {
            samples.add(MatchSample(
              built.features,
              built.anchorLogit,
              m.red!.score! > m.blue!.score! ? 1.0 : 0.0,
            ));
          }
        }
        eventSoFar.add(m);
      }
      absorbSeason(entry.value, seasonRatings, seasonPlayed, params);
    }
    return samples;
  }

  /// The season ratings and match counts of the teams playing in [matches],
  /// ready to pass to `PredictionEngine.build(priorRatings:, priorPlayed:)`.
  static (Map<int, TrueSkillRating>, Map<int, int>) priorsFor(
    Iterable<VexMatch> matches,
    Map<int, TrueSkillRating> seasonRatings,
    Map<int, int> seasonPlayed,
  ) {
    final ids = {
      for (final m in matches)
        for (final a in m.alliances)
          for (final t in a.teams) t.team.id,
    };
    return (
      {for (final id in ids) if (seasonRatings[id] != null) id: seasonRatings[id]!},
      {for (final id in ids) if (seasonPlayed[id] != null) id: seasonPlayed[id]!},
    );
  }

  /// Folds one event's decided qualification matches into the running season
  /// state (TrueSkill μ/σ per team, plus match counts) — the single definition
  /// of "season form" shared by the trainer, the on-device tuner and the
  /// server's predictor.
  static void absorbSeason(
    Iterable<VexMatch> matches,
    Map<int, TrueSkillRating> ratings,
    Map<int, int> played,
    EngineParams params,
  ) {
    final qs = clean(matches.toList());
    for (final m in qs) {
      final red = m.red!, blue = m.blue!;
      final rs = red.score!, bs = blue.score!;
      List<TrueSkillRating> of(Alliance a) =>
          [for (final t in a.teams) ratings[t.team.id] ?? const TrueSkillRating()];
      final (upA, upB) = rs >= bs
          ? TrueSkill.rateTwoTeams(of(red), of(blue),
              draw: rs == bs, beta: params.beta, tau: params.tau)
          : TrueSkill.rateTwoTeams(of(blue), of(red),
              beta: params.beta, tau: params.tau);
      final newRed = rs >= bs ? upA : upB, newBlue = rs >= bs ? upB : upA;
      for (final (i, t) in red.teams.indexed) {
        ratings[t.team.id] = newRed[i];
        played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      }
      for (final (i, t) in blue.teams.indexed) {
        ratings[t.team.id] = newBlue[i];
        played.update(t.team.id, (v) => v + 1, ifAbsent: () => 1);
      }
    }
  }

  /// Bounds a season-sized corpus to a replayable one.
  ///
  /// Every engine rebuild re-solves the OPR system over every team seen so far
  /// (cubic in team count), so replaying a whole season is not merely slow, it
  /// is intractable: 5,239 clean qualification matches took 510 s on the Dart
  /// VM and a full Push Back season would take days. Keeping [maxEvents]
  /// events — only those with at least [minQuals] qualification matches, spread
  /// EVENLY through the season by first-match time — keeps early-, mid- and
  /// late-season fields represented at a fraction of the cost.
  ///
  /// A corpus that already spans <= [maxEvents] events is returned unchanged.
  /// Shared by the on-device tuner and tool/train_nn_corpus.dart so both learn
  /// from the same kind of slice.
  static List<VexMatch> sampleEvents(
    List<VexMatch> corpus, {
    int maxEvents = 16,
    int minQuals = 24,
  }) {
    final qualCount = <int, int>{};
    final firstTime = <int, int>{};
    for (final m in corpus) {
      if (!m.isQualification) continue;
      final id = m.event.id;
      qualCount[id] = (qualCount[id] ?? 0) + 1;
      final t = (m.started ?? m.scheduled)?.millisecondsSinceEpoch ?? 0;
      if (!firstTime.containsKey(id) || t < firstTime[id]!) firstTime[id] = t;
    }
    if (qualCount.length <= maxEvents) return corpus;

    var eligible = [
      for (final e in qualCount.entries)
        if (e.value >= minQuals) e.key,
    ];
    // A season of only small events must not sample down to nothing.
    if (eligible.length < maxEvents) eligible = qualCount.keys.toList();
    eligible.sort((a, b) => firstTime[a]!.compareTo(firstTime[b]!));
    if (eligible.length <= maxEvents) {
      final keep = eligible.toSet();
      return [for (final m in corpus) if (keep.contains(m.event.id)) m];
    }
    final keep = <int>{
      for (var i = 0; i < maxEvents; i++)
        eligible[(i * eligible.length / maxEvents)
            .floor()
            .clamp(0, eligible.length - 1)],
    };
    return [for (final m in corpus) if (keep.contains(m.event.id)) m];
  }

  /// Temporal split: the newest [fraction] of rows are held out. Time-ordered
  /// rather than random on purpose — a random split lets the model validate
  /// against matches from events it already trained on, which flatters it.
  static (List<MatchSample> train, List<MatchSample> heldOut) split(
    List<MatchSample> all, {
    double fraction = 0.2,
  }) {
    if (all.length < 10) return (all, const <MatchSample>[]);
    final cut = (all.length * (1 - fraction)).round().clamp(1, all.length - 1);
    return (all.sublist(0, cut), all.sublist(cut));
  }
}
