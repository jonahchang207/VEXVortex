import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/utils/nn.dart';
import 'package:vex_vortex/utils/trueskill.dart';

/// Verification for the match-outcome net.
///
/// The load-bearing tests here are [_gradientCheck] (a sign error in
/// backprop trains to garbage without ever throwing) and the simulated-season
/// backtest at the bottom (proves the whole pipeline — feature extraction,
/// training, held-out inference — actually beats the analytic baseline when
/// there is signal to find). Everything else guards the promise that
/// shipping this cannot regress the app.

void main() {
  group('MatchNet.baseline is exactly TrueSkill', () {
    test('reproduces the analytic probability it is anchored on', () {
      final net = MatchNet.baseline();
      // Random features must not move the output at all: every hidden->output
      // weight is zero, so only the skip path reaches it.
      final rng = Random(7);
      for (final p in [0.02, 0.15, 0.371, 0.5, 0.64, 0.88, 0.995]) {
        final features = [
          for (var i = 0; i < MatchNet.featureCount; i++)
            rng.nextDouble() * 4 - 2,
        ];
        final anchor = MatchNet.logit(p);
        expect(net.predict(features, anchor), closeTo(p, 1e-12),
            reason: 'baseline net must pass $p through untouched');
      }
    });

    test('the shipped net is well-formed and only nudges the anchor', () {
      // trainedWeights is a pasted string, so guard what a bad paste or a
      // careless refresh could break: it must parse, stay finite, and - thanks
      // to the skip connection - never wander far from TrueSkill's own number.
      final shipped = MatchNet.active();
      if (!MatchNet.isTrained) {
        final anchor = MatchNet.logit(0.73);
        expect(
            shipped.predict(List.filled(MatchNet.featureCount, 1.7), anchor),
            closeTo(0.73, 1e-12));
        return;
      }
      final rng = Random(7);
      for (var i = 0; i < 500; i++) {
        final features = [
          for (var j = 0; j < MatchNet.featureCount; j++)
            (rng.nextDouble() * 4 - 2),
        ];
        final p = 0.1 + rng.nextDouble() * 0.8;
        final out = shipped.predict(features, MatchNet.logit(p));
        expect(out.isFinite, isTrue);
        expect(out, inInclusiveRange(0.0, 1.0));
        expect((out - p).abs(), lessThan(0.45),
            reason: 'the net should adjust the anchor, not replace it');
      }
    });

    test('a saturated probability produces a finite anchor', () {
      // TrueSkill can return 0.0 or 1.0 outright for a lopsided alliance;
      // an unguarded logit would hand the net an infinity and poison every
      // downstream weight with NaN.
      for (final p in [0.0, 1.0, -0.0]) {
        final anchor = MatchNet.logit(p);
        expect(anchor.isFinite, isTrue);
        expect(MatchNet.baseline().predict(
                List.filled(MatchNet.featureCount, 0), anchor)
            .isFinite,
            isTrue);
      }
    });
  });

  group('backprop', () {
    test('analytic gradient matches the numerical one', () {
      final rng = Random(11);
      // A net with *non-zero* output weights — the zero-init baseline would
      // hide errors in the paths that only activate once training moves.
      final net = MatchNet(
        w1: [
          for (var i = 0; i < MatchNet.hiddenUnits * MatchNet.featureCount; i++)
            rng.nextDouble() * 2 - 1,
        ],
        b1: [for (var i = 0; i < MatchNet.hiddenUnits; i++) rng.nextDouble() - 0.5],
        w2: [for (var i = 0; i < MatchNet.hiddenUnits; i++) rng.nextDouble() - 0.5],
        b2: 0.3,
        skip: 0.8,
      );
      final batch = [
        for (var i = 0; i < 12; i++)
          MatchSample(
            [
              for (var f = 0; f < MatchNet.featureCount; f++)
                rng.nextDouble() * 2 - 1,
            ],
            rng.nextDouble() * 4 - 2,
            rng.nextBool() ? 1.0 : 0.0,
          ),
      ];

      final g = NetTrainer.gradient(net, batch);
      const eps = 1e-6;

      double lossWith(MatchNet n) => NetTrainer.logLoss(n, batch);
      void checkParam(String name, double analytic, MatchNet Function(double d) perturb) {
        final numerical =
            (lossWith(perturb(eps)) - lossWith(perturb(-eps))) / (2 * eps);
        expect(analytic, closeTo(numerical, 1e-5),
            reason: '$name: analytic $analytic vs numerical $numerical');
      }

      for (var i = 0; i < net.w1.length; i++) {
        checkParam('w1[$i]', g.gw1[i], (d) {
          final w = List<double>.of(net.w1)..[i] += d;
          return MatchNet(w1: w, b1: net.b1, w2: net.w2, b2: net.b2, skip: net.skip);
        });
      }
      for (var i = 0; i < net.b1.length; i++) {
        checkParam('b1[$i]', g.gb1[i], (d) {
          final b = List<double>.of(net.b1)..[i] += d;
          return MatchNet(w1: net.w1, b1: b, w2: net.w2, b2: net.b2, skip: net.skip);
        });
        checkParam('w2[$i]', g.gw2[i], (d) {
          final w = List<double>.of(net.w2)..[i] += d;
          return MatchNet(w1: net.w1, b1: net.b1, w2: w, b2: net.b2, skip: net.skip);
        });
      }
      checkParam('b2', g.gb2, (d) =>
          MatchNet(w1: net.w1, b1: net.b1, w2: net.w2, b2: net.b2 + d, skip: net.skip));
      checkParam('skip', g.gskip, (d) =>
          MatchNet(w1: net.w1, b1: net.b1, w2: net.w2, b2: net.b2, skip: net.skip + d));
    });

    test('learns a signal the anchor cannot see', () {
      // Label is driven entirely by feature 4 (dEpa); the anchor is pure
      // noise. A net that only passed the anchor through would sit at ~0.693
      // log-loss (chance).
      final rng = Random(3);
      final data = [
        for (var i = 0; i < 1200; i++)
          () {
            final f = List<double>.filled(MatchNet.featureCount, 0);
            f[4] = rng.nextDouble() * 2 - 1;
            return MatchSample(f, rng.nextDouble() * 0.4 - 0.2,
                f[4] > 0 ? 1.0 : 0.0);
          }(),
      ];
      final split = (data.length * 0.8).round();
      final trained = const NetTrainer().train(
        data.sublist(0, split),
        validation: data.sublist(split),
        epochs: 80,
        rng: Random(5),
      );
      final held = data.sublist(split);
      expect(NetTrainer.logLoss(MatchNet.baseline(), held),
          greaterThan(0.6),
          reason: 'sanity: the anchor really is uninformative here');
      expect(NetTrainer.logLoss(trained, held), lessThan(0.35));
      expect(NetTrainer.accuracy(trained, held), greaterThan(0.9));
    });

    test('learns an interaction a weighted sum structurally cannot', () {
      // The whole justification for a net over the existing linear blend:
      // here dEpa (feature 4) only predicts the winner when evidence
      // (feature 2) is high, and flips sign when it is low. No single set of
      // additive weights on those two inputs can express that.
      final rng = Random(23);
      MatchSample sample() {
        final f = List<double>.filled(MatchNet.featureCount, 0);
        f[2] = rng.nextBool() ? 1.0 : 0.0;
        f[4] = rng.nextDouble() * 2 - 1;
        final favoursRed = f[2] > 0.5 ? f[4] > 0 : f[4] < 0;
        return MatchSample(f, 0, favoursRed ? 1.0 : 0.0);
      }

      final data = [for (var i = 0; i < 1600; i++) sample()];
      final split = (data.length * 0.8).round();
      final trained = const NetTrainer().train(
        data.sublist(0, split),
        validation: data.sublist(split),
        epochs: 120,
        rng: Random(29),
      );
      expect(NetTrainer.accuracy(trained, data.sublist(split)),
          greaterThan(0.9));
    });

    test('training on nothing returns the baseline, not a random net', () {
      final net = const NetTrainer().train(const [], validation: const []);
      expect(net.predict(List.filled(MatchNet.featureCount, 1), 0.4),
          closeTo(MatchNet.baseline().predict(
              List.filled(MatchNet.featureCount, 1), 0.4),
              1e-12));
    });
  });

  group('serialization', () {
    test('round-trips a trained net', () {
      final rng = Random(41);
      final net = MatchNet.initial(rng);
      final back = MatchNet.deserialize(net.serialize());
      expect(back, isNotNull);
      final f = [
        for (var i = 0; i < MatchNet.featureCount; i++) rng.nextDouble(),
      ];
      expect(back!.predict(f, 0.6), closeTo(net.predict(f, 0.6), 1e-6));
    });

    test('malformed input yields null so callers fall back to baseline', () {
      for (final bad in [
        null,
        '',
        'not,numbers,at,all',
        '1,2,3', // right shape, wrong length
        List.filled(
                MatchNet.hiddenUnits * MatchNet.featureCount +
                    MatchNet.hiddenUnits * 2 + 2,
                'NaN')
            .join(','),
      ]) {
        expect(MatchNet.deserialize(bad), isNull, reason: 'input: $bad');
      }
    });
  });

  group('MatchFeatures', () {
    test('anchor is the logit of the analytic probability', () {
      final built = MatchFeatures.build(
        analyticProb: 0.62,
        varRed: 8,
        varBlue: 9,
        playedRed: 3,
        playedBlue: 5,
        beta: 9.84,
        allianceCount: 4,
      );
      expect(built.features.length, MatchNet.featureCount);
      expect(MatchNet.baseline().predict(built.features, built.anchorLogit),
          closeTo(0.62, 1e-12));
    });

    test('evidence decays as alliances accumulate matches', () {
      double evidence(int played) => MatchFeatures.build(
            analyticProb: 0.5,
            varRed: 1,
            varBlue: 1,
            playedRed: played,
            playedBlue: played,
            beta: 4,
            allianceCount: 4,
          ).features[2];
      expect(evidence(0), 1.0);
      expect(evidence(6), lessThan(evidence(0)));
      expect(evidence(60), lessThan(evidence(6)));
      expect(evidence(600), greaterThan(0));
    });

    test('every feature stays in a range tanh units can resolve', () {
      // Unscaled z-differences would saturate the hidden layer and stall
      // training; this pins the scaling that keeps them usable.
      final built = MatchFeatures.build(
        analyticProb: 0.999,
        varRed: 100,
        varBlue: 100,
        playedRed: 0,
        playedBlue: 0,
        beta: 9.84,
        allianceCount: 4,
        dStat: 5,
        dEpa: 5,
        dCcwm: -5,
        dPrior: 5,
        dSos: -5,
      );
      for (final (i, v) in built.features.indexed) {
        expect(v.abs(), lessThanOrEqualTo(4.0),
            reason: 'feature $i is $v — out of the resolvable band');
      }
    });
  });

  // ---------------------------------------------------------------------
  // End-to-end: does the pipeline actually beat the analytic baseline?
  // ---------------------------------------------------------------------
  //
  // Real blind-season verification needs the VEX API corpus and lives in
  // `tool/train_nn.dart`. This is the offline stand-in: two synthetic
  // seasons from known latent team strengths, trained on one and evaluated
  // on the other, with the same chronological predict-before-update replay
  // the real trainer uses. It cannot tell us the true VRC accuracy — only
  // that training, features and inference are wired correctly enough to
  // extract signal that TrueSkill alone leaves on the table.
  group('simulated-season backtest', () {
    /// Plays a season and returns one sample per match, each built from the
    /// ratings *before* that match was played.
    List<MatchSample> playSeason(int seed, {int teams = 60, int matches = 900}) {
      final rng = Random(seed);
      // Latent true skill, and a noisy pre-season observable standing in for
      // the skills/EPA prior the app really has.
      final latent = [for (var i = 0; i < teams; i++) rng.nextDouble() * 2 - 1];
      final observed = [
        for (var i = 0; i < teams; i++)
          latent[i] + (rng.nextDouble() * 2 - 1) * 0.35,
      ];
      final ratings = <int, TrueSkillRating>{};
      final played = <int, int>{};
      final samples = <MatchSample>[];

      for (var m = 0; m < matches; m++) {
        final picks = <int>{};
        while (picks.length < 4) {
          picks.add(rng.nextInt(teams));
        }
        final ids = picks.toList();
        final red = ids.sublist(0, 2), blue = ids.sublist(2);
        List<TrueSkillRating> of(List<int> t) =>
            [for (final i in t) ratings[i] ?? const TrueSkillRating()];

        final analytic =
            TrueSkill.winProbability(of(red), of(blue), beta: TrueSkill.beta);
        double sumVar(List<int> t) =>
            of(t).fold(0.0, (s, r) => s + r.sigma * r.sigma);
        double obs(List<int> t) => t.fold(0.0, (s, i) => s + observed[i]);
        int minPlayed(List<int> t) =>
            t.map((i) => played[i] ?? 0).reduce((a, b) => a < b ? a : b);

        final built = MatchFeatures.build(
          analyticProb: analytic,
          varRed: sumVar(red),
          varBlue: sumVar(blue),
          playedRed: minPlayed(red),
          playedBlue: minPlayed(blue),
          beta: TrueSkill.beta,
          allianceCount: 4,
          // The observable is the extra signal TrueSkill hasn't absorbed
          // yet — exactly the role EPA/skills play in the real engine.
          dEpa: obs(red) - obs(blue),
          dPrior: obs(red) - obs(blue),
        );

        // Outcome from latent strength plus match noise.
        final margin = red.fold(0.0, (s, i) => s + latent[i]) -
            blue.fold(0.0, (s, i) => s + latent[i]) +
            (rng.nextDouble() * 2 - 1) * 1.1;
        final redWon = margin > 0;
        samples.add(MatchSample(built.features, built.anchorLogit,
            redWon ? 1.0 : 0.0));

        final (up, down) = redWon
            ? TrueSkill.rateTwoTeams(of(red), of(blue))
            : TrueSkill.rateTwoTeams(of(blue), of(red));
        final winners = redWon ? red : blue;
        final losers = redWon ? blue : red;
        for (final (i, id) in winners.indexed) {
          ratings[id] = up[i];
          played.update(id, (v) => v + 1, ifAbsent: () => 1);
        }
        for (final (i, id) in losers.indexed) {
          ratings[id] = down[i];
          played.update(id, (v) => v + 1, ifAbsent: () => 1);
        }
      }
      return samples;
    }

    test('trained net beats the analytic baseline on a blind season', () {
      final trainSeason = playSeason(101);
      final blindSeason = playSeason(202); // different teams, never trained on

      // Hold out a slice of the training season for early stopping, so the
      // blind season stays genuinely untouched by model selection.
      final split = (trainSeason.length * 0.8).round();
      final net = const NetTrainer().train(
        trainSeason.sublist(0, split),
        validation: trainSeason.sublist(split),
        epochs: 100,
        rng: Random(77),
      );

      final baseline = MatchNet.baseline();
      final baseLoss = NetTrainer.logLoss(baseline, blindSeason);
      final netLoss = NetTrainer.logLoss(net, blindSeason);
      final baseAcc = NetTrainer.accuracy(baseline, blindSeason);
      final netAcc = NetTrainer.accuracy(net, blindSeason);
      final baseBrier = NetTrainer.brier(baseline, blindSeason);
      final netBrier = NetTrainer.brier(net, blindSeason);

      // Printed so a regression shows its size, not just its existence.
      // ignore: avoid_print
      print('blind season — baseline: acc ${baseAcc.toStringAsFixed(4)} '
          'logloss ${baseLoss.toStringAsFixed(4)} '
          'brier ${baseBrier.toStringAsFixed(4)}\n'
          '                    net: acc ${netAcc.toStringAsFixed(4)} '
          'logloss ${netLoss.toStringAsFixed(4)} '
          'brier ${netBrier.toStringAsFixed(4)}');

      expect(netLoss, lessThan(baseLoss),
          reason: 'the net must extract signal the analytic form misses');
      expect(netAcc, greaterThanOrEqualTo(baseAcc));
      expect(netBrier, lessThan(baseBrier));
    });

    test('a net trained on pure noise does not beat the baseline', () {
      // Guards against the tests above passing for the wrong reason: if the
      // harness leaked labels, even noise would "improve" on the blind set.
      final rng = Random(313);
      List<MatchSample> noise(int n) => [
            for (var i = 0; i < n; i++)
              MatchSample(
                [
                  for (var f = 0; f < MatchNet.featureCount; f++)
                    rng.nextDouble() * 2 - 1,
                ],
                rng.nextDouble() * 2 - 1,
                rng.nextBool() ? 1.0 : 0.0,
              ),
          ];
      final train = noise(800);
      final blind = noise(400);
      final net = const NetTrainer().train(
        train.sublist(0, 640),
        validation: train.sublist(640),
        epochs: 60,
        rng: Random(97),
      );
      // Allowed to be a touch worse or a touch better by chance, but it must
      // not manufacture a real edge out of nothing.
      expect(NetTrainer.accuracy(net, blind), lessThan(0.6));
    });
  });
}
