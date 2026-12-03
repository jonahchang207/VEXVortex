import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/services/model_tuner.dart';
import 'package:vex_vortex/utils/nn.dart';

/// Tests for the continuous-learning loop: what the device learns from each
/// new event, and what it accepts from other users.
///
/// The load-bearing property is in `adoptBestShared`. The shared weights
/// table is writable with a key that ships inside the app, so "trust the
/// uploader" would be a way for one bad row to degrade every teammate's
/// predictions. Adoption must be decided purely by local re-scoring.

/// Builds a synthetic season: [events] events, each a round-robin-ish set of
/// matches between teams whose latent strength decides results.
List<VexMatch> season({
  int events = 6,
  int teamsPerEvent = 16,
  int matchesPerEvent = 60,
  int seed = 1,
}) {
  final rng = Random(seed);
  final latent = <int, double>{};
  final out = <VexMatch>[];
  var matchId = 0;

  // One pool of teams that recur across events, as real teams do — a season
  // where every event had a disjoint field would carry no information
  // forward and there would be nothing for the model to learn.
  final pool = [for (var t = 1; t <= teamsPerEvent * 2; t++) t];
  for (final t in pool) {
    latent[t] = rng.nextDouble() * 2 - 1;
  }

  for (var e = 0; e < events; e++) {
    final eventId = 1000 + e;
    final teams = ([...pool]..shuffle(rng)).take(teamsPerEvent).toList();
    for (var m = 0; m < matchesPerEvent; m++) {
      final picks = <int>{};
      while (picks.length < 4) {
        picks.add(teams[rng.nextInt(teams.length)]);
      }
      final ids = picks.toList();
      final red = ids.sublist(0, 2), blue = ids.sublist(2);
      double strength(List<int> a) => a.fold(0.0, (s, t) => s + latent[t]!);
      // Scores, so AdvancedStats/EPA have something real to chew on.
      final base = 60.0;
      final redScore =
          (base + strength(red) * 20 + (rng.nextDouble() * 2 - 1) * 12).round();
      final blueScore =
          (base + strength(blue) * 20 + (rng.nextDouble() * 2 - 1) * 12).round();
      if (redScore == blueScore) continue; // keep labels binary
      out.add(VexMatch(
        id: ++matchId,
        event: IdInfo(id: eventId, name: 'E$e'),
        division: const IdInfo(id: 1, name: 'D'),
        round: 2,
        instance: 0,
        matchnum: m,
        scheduled: DateTime(2026, 1, 1).add(Duration(days: e * 7, minutes: m)),
        started: DateTime(2026, 1, 1).add(Duration(days: e * 7, minutes: m)),
        scored: true,
        name: 'Q$m',
        alliances: [
          Alliance(
            color: 'red',
            score: redScore,
            teams: [
              for (final t in red) AllianceTeam(team: IdInfo(id: t, name: '$t')),
            ],
          ),
          Alliance(
            color: 'blue',
            score: blueScore,
            teams: [
              for (final t in blue)
                AllianceTeam(team: IdInfo(id: t, name: '$t')),
            ],
          ),
        ],
      ));
    }
  }
  return out;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('CorpusReplay', () {
    test('emits one sample per decisive match, in play order', () {
      final corpus = season(seed: 2);
      final samples = CorpusReplay.samples(corpus);
      expect(samples, isNotEmpty);
      expect(samples.length, lessThanOrEqualTo(corpus.length));
      for (final s in samples) {
        expect(s.features.length, MatchNet.featureCount);
        expect(s.label == 0.0 || s.label == 1.0, isTrue,
            reason: 'draws must not become 0.5 labels');
        expect(s.anchorLogit.isFinite, isTrue);
        for (final f in s.features) {
          expect(f.isFinite, isTrue);
        }
      }
    });

    test('the first event predicts from no prior knowledge', () {
      // A leak backwards from later results would show up as the very first
      // match already having an opinion. With nothing rated yet, TrueSkill's
      // probability is exactly 0.5, so its logit is 0.
      // Tolerance, not exact zero: TrueSkill's Φ is a rational approximation
      // (A&S 7.1.26), so a true 0.5 comes back a few nanounits off.
      final samples = CorpusReplay.samples(season(events: 2, seed: 3));
      expect(samples.first.anchorLogit, closeTo(0, 1e-6));
    });

    test('the corpus is not one indistinguishable blob by the end', () {
      // Sanity that ratings actually move: later matches should carry real
      // opinions rather than sitting at the 0.5 prior forever.
      final samples = CorpusReplay.samples(season(seed: 4));
      final opinionated =
          samples.where((s) => s.anchorLogit.abs() > 0.2).length;
      expect(opinionated, greaterThan(samples.length ~/ 10));
    });

    test('split is temporal, not random', () {
      final samples = CorpusReplay.samples(season(seed: 5));
      final (train, held) = CorpusReplay.split(samples, fraction: 0.2);
      expect(train.length + held.length, samples.length);
      expect(held.length, greaterThan(0));
      // Held-out rows must be the tail, so validation happens on events the
      // model has not already fitted.
      expect(identical(held.first, samples[train.length]), isTrue);
    });

    test('a corpus too small to split does not pretend otherwise', () {
      final (train, held) = CorpusReplay.split(const []);
      expect(train, isEmpty);
      expect(held, isEmpty);
    });
  });

  group('adoptBestShared', () {
    /// Held-out loss of [net] on the same split the tuner uses.
    double heldOutLoss(MatchNet net, List<VexMatch> corpus) {
      final (_, held) = CorpusReplay.split(CorpusReplay.samples(corpus));
      return NetTrainer.logLoss(net, held);
    }

    test('rejects a net that is worse on our own matches', () async {
      final corpus = season(seed: 6);
      final prefs = await SharedPreferences.getInstance();
      // Inverted skip: confidently backs the wrong alliance every time.
      final sabotage = MatchNet(
        w1: List<double>.filled(
            MatchNet.hiddenUnits * MatchNet.featureCount, 0),
        b1: List<double>.filled(MatchNet.hiddenUnits, 0),
        w2: List<double>.filled(MatchNet.hiddenUnits, 0),
        b2: 0,
        skip: -3,
      );
      expect(heldOutLoss(sabotage, corpus),
          greaterThan(heldOutLoss(MatchNet.baseline(), corpus)),
          reason: 'precondition: the sabotage net really is worse');

      final adopted = await ModelTuner.adoptBestShared(
        candidateWeights: [sabotage.serialize()],
        seasonMatches: corpus,
        prefs: prefs,
      );
      expect(adopted, isNull);
      // And nothing was written, so the device keeps predicting as before.
      expect(ModelTuner.loadNet(prefs).skip, MatchNet.active().skip);
    });

    test('ignores malformed uploads without touching local state', () async {
      final corpus = season(seed: 7);
      final prefs = await SharedPreferences.getInstance();
      final adopted = await ModelTuner.adoptBestShared(
        candidateWeights: ['', 'garbage', '1,2,3', 'NaN,NaN'],
        seasonMatches: corpus,
        prefs: prefs,
      );
      expect(adopted, isNull);
      expect(ModelTuner.loadNet(prefs).skip, MatchNet.active().skip);
    });

    test('adopts whichever candidate actually scores best locally', () async {
      final corpus = season(seed: 8);
      final prefs = await SharedPreferences.getInstance();

      // A spread of candidates. We work out the true local winner ourselves,
      // then require adoption to land on exactly that one.
      final candidates = [
        for (final skip in [0.3, 0.6, 0.9, 1.2, 1.6, 2.4])
          MatchNet(
            w1: List<double>.filled(
                MatchNet.hiddenUnits * MatchNet.featureCount, 0),
            b1: List<double>.filled(MatchNet.hiddenUnits, 0),
            w2: List<double>.filled(MatchNet.hiddenUnits, 0),
            b2: 0,
            skip: skip,
          ),
      ];
      final losses = [for (final c in candidates) heldOutLoss(c, corpus)];
      final bestIdx =
          losses.indexOf(losses.reduce((a, b) => a < b ? a : b));
      final baselineLoss = heldOutLoss(MatchNet.baseline(), corpus);

      final adopted = await ModelTuner.adoptBestShared(
        candidateWeights: [for (final c in candidates) c.serialize()],
        seasonMatches: corpus,
        prefs: prefs,
      );

      if (losses[bestIdx] < baselineLoss) {
        expect(adopted, isNotNull);
        expect(adopted!.skip, closeTo(candidates[bestIdx].skip, 1e-6));
        // Persisted, so the next launch starts from it.
        expect(ModelTuner.loadNet(prefs).skip,
            closeTo(candidates[bestIdx].skip, 1e-6));
      } else {
        // No candidate beat plain TrueSkill — the honest outcome is to keep
        // the baseline rather than adopt the least-bad option.
        expect(adopted, isNull);
      }
    });

    test('a tiny corpus refuses to judge anyone', () async {
      final prefs = await SharedPreferences.getInstance();
      final adopted = await ModelTuner.adoptBestShared(
        candidateWeights: [MatchNet.baseline().serialize()],
        seasonMatches: season(events: 1, matchesPerEvent: 10, seed: 9),
        prefs: prefs,
      );
      expect(adopted, isNull,
          reason: 'too few matches to tell a good net from a bad one');
    });
  });

  group('maybeRetune', () {
    test('skips a corpus too small to learn from', () async {
      final prefs = await SharedPreferences.getInstance();
      final tuned = await ModelTuner.maybeRetune(
        seasonMatches: season(events: 1, matchesPerEvent: 20, seed: 10),
        prefs: prefs,
      );
      expect(tuned, isNull);
    });

    test('learns from a real corpus and never ships a net worse than '
        'plain TrueSkill', () async {
      final prefs = await SharedPreferences.getInstance();
      final corpus = season(events: 8, matchesPerEvent: 70, seed: 11);
      final tuned =
          await ModelTuner.maybeRetune(seasonMatches: corpus, prefs: prefs);

      expect(tuned, isNotNull);
      final (_, held) = CorpusReplay.split(
        CorpusReplay.samples(corpus, params: tuned!.params),
      );
      final baselineLoss = NetTrainer.logLoss(MatchNet.baseline(), held);
      final adoptedLoss = NetTrainer.logLoss(tuned.net, held);

      // This is the guarantee that makes continuous learning safe to ship:
      // the loop either improves on the analytic model or leaves it alone.
      expect(adoptedLoss, lessThanOrEqualTo(baselineLoss + 1e-9),
          reason: 'the tuner adopted a net worse than doing nothing');
    });

    test('does not retune again until the corpus has grown', () async {
      final prefs = await SharedPreferences.getInstance();
      final corpus = season(events: 8, matchesPerEvent: 70, seed: 12);
      expect(await ModelTuner.maybeRetune(seasonMatches: corpus, prefs: prefs),
          isNotNull);
      // Same corpus, immediately after: nothing new to learn from.
      expect(await ModelTuner.maybeRetune(seasonMatches: corpus, prefs: prefs),
          isNull);
    });

    test('a learned net survives a restart', () async {
      final prefs = await SharedPreferences.getInstance();
      final corpus = season(events: 8, matchesPerEvent: 70, seed: 13);
      final tuned =
          await ModelTuner.maybeRetune(seasonMatches: corpus, prefs: prefs);
      expect(tuned, isNotNull);
      // loadNet is what the provider calls on a cold start.
      final reloaded = ModelTuner.loadNet(prefs);
      final f = List<double>.filled(MatchNet.featureCount, 0.3);
      expect(reloaded.predict(f, 0.5),
          closeTo(tuned!.net.predict(f, 0.5), 1e-5));
    });
  });

  group('CorpusReplay.sampleEvents', () {
    test('leaves a corpus within the event cap untouched', () {
      final corpus = season(events: 6);
      expect(identical(CorpusReplay.sampleEvents(corpus, maxEvents: 16), corpus),
          isTrue);
    });

    test('bounds a season-sized corpus to the cap, spread through time', () {
      final corpus = season(events: 60, matchesPerEvent: 60, seed: 3);
      final out = CorpusReplay.sampleEvents(corpus, maxEvents: 12, minQuals: 10);
      final kept = out.map((m) => m.event.id).toSet();
      expect(kept.length, 12);
      // Whole events are kept or dropped, never split.
      for (final id in kept) {
        expect(out.where((m) => m.event.id == id).length,
            corpus.where((m) => m.event.id == id).length);
      }
      // Even spread: the kept events cover early, middle and late season.
      final ids = (corpus.map((m) => m.event.id).toSet().toList()..sort());
      final positions = kept.map(ids.indexOf).toList()..sort();
      expect(positions.first, lessThan(ids.length ~/ 5));
      expect(positions.last, greaterThan(ids.length * 4 ~/ 5));
    });

    test('a season of only small events does not sample down to nothing', () {
      final corpus = season(events: 40, matchesPerEvent: 8, seed: 5);
      final out = CorpusReplay.sampleEvents(corpus, maxEvents: 10, minQuals: 24);
      expect(out.map((m) => m.event.id).toSet().length, 10);
    });
  });

  group('ModelTuner off the UI isolate', () {
    test('maybeRetune still learns when its heavy step runs through compute()',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tuned = await ModelTuner.maybeRetune(
        seasonMatches: season(events: 8, seed: 11),
        prefs: prefs,
      );
      expect(tuned, isNotNull);
      expect(tuned!.corpusSize, greaterThan(150));
    });
  });
}
