import 'dart:math';

/// A small neural net for match outcomes, in pure Dart — no plugin, no
/// model download, no TFLite/Core ML runtime.
///
/// ## Why this shape
///
/// Match prediction is tabular: a handful of engineered numbers (TrueSkill
/// gap, EPA, CCWM, skills prior, schedule strength) in, one probability out.
/// The useful thing a net adds over the hand-tuned linear blend in
/// [PredictionEngine] is *interaction* — e.g. "an EPA edge matters much more
/// when both alliances are still uncertain" — which a sum of weighted
/// z-scores structurally cannot express.
///
/// So this is deliberately tiny: [featureCount] inputs → [hiddenUnits] tanh
/// units → 1 sigmoid output, ~90 parameters. Big enough for those
/// interactions, small enough to train on a few thousand matches without
/// memorising them, and to run in microseconds per match on a phone.
///
/// ## The skip connection is the important part
///
/// The output layer adds `skip * anchorLogit`, where the anchor is the logit
/// of TrueSkill's own analytic win probability. [MatchNet.baseline] sets
/// `skip = 1` and every hidden→output weight to 0, so an untrained net
/// returns *exactly* the analytic probability — bit-for-bit, see
/// `test/nn_test.dart`. That means shipping this cannot regress predictions:
/// with no trained weights the app behaves as it always did, and training
/// only ever learns the residual on top of a strong baseline. A net that had
/// to rediscover TrueSkill from scratch would need far more data than a VRC
/// season provides.
class MatchNet {
  static const int featureCount = 8;
  static const int hiddenUnits = 8;

  /// Input→hidden weights, row-major: `w1[h * featureCount + f]`.
  final List<double> w1;
  final List<double> b1;

  /// Hidden→output weights.
  final List<double> w2;
  final double b2;

  /// Weight on the analytic TrueSkill logit, routed around the hidden layer.
  final double skip;

  const MatchNet({
    required this.w1,
    required this.b1,
    required this.w2,
    required this.b2,
    required this.skip,
  });

  /// The identity net: reproduces TrueSkill's analytic probability exactly.
  /// This is what ships until a trained set of weights replaces it.
  factory MatchNet.baseline() => MatchNet(
        w1: List<double>.filled(hiddenUnits * featureCount, 0),
        b1: List<double>.filled(hiddenUnits, 0),
        w2: List<double>.filled(hiddenUnits, 0),
        b2: 0,
        skip: 1,
      );

  /// Small random input→hidden weights with a still-zeroed output layer, so
  /// training starts *at* the analytic baseline and departs from it only as
  /// the data justifies. Zero-init on w1 alone would be symmetric and never
  /// break out of it, hence the random first layer.
  factory MatchNet.initial(Random rng) => MatchNet(
        w1: [
          for (var i = 0; i < hiddenUnits * featureCount; i++)
            (rng.nextDouble() * 2 - 1) * 0.5,
        ],
        b1: List<double>.filled(hiddenUnits, 0),
        w2: List<double>.filled(hiddenUnits, 0),
        b2: 0,
        skip: 1,
      );

  static double _sigmoid(double z) =>
      z >= 0 ? 1 / (1 + exp(-z)) : exp(z) / (1 + exp(z));

  /// Inverse of [_sigmoid], guarded away from the asymptotes so a saturated
  /// analytic probability can't produce an infinite anchor.
  static double logit(double p) {
    final q = p.clamp(1e-6, 1 - 1e-6);
    return log(q / (1 - q));
  }

  /// P(red alliance wins). [features] must have [featureCount] entries;
  /// [anchorLogit] is `logit(TrueSkill.winProbability(...))`.
  double predict(List<double> features, double anchorLogit) {
    assert(features.length == featureCount);
    var z = b2 + skip * anchorLogit;
    for (var h = 0; h < hiddenUnits; h++) {
      var a = b1[h];
      final row = h * featureCount;
      for (var f = 0; f < featureCount; f++) {
        a += w1[row + f] * features[f];
      }
      z += w2[h] * _tanh(a);
    }
    return _sigmoid(z);
  }

  static double _tanh(double x) {
    if (x > 20) return 1;
    if (x < -20) return -1;
    final e = exp(2 * x);
    return (e - 1) / (e + 1);
  }

  // ---- Serialization ------------------------------------------------------

  /// Compact round-trippable form: every weight, comma-separated. Kept plain
  /// so `tool/train_nn.dart` can print a line you paste straight into
  /// [trainedWeights] (or into SharedPreferences) with no tooling.
  String serialize() => [
        ...w1,
        ...b1,
        ...w2,
        b2,
        skip,
      ].map((v) => v.toStringAsFixed(6)).join(',');

  /// Parses [serialize]. Returns null on any malformed input — a corrupt
  /// stored net must fall back to the baseline, never crash prediction.
  static MatchNet? deserialize(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    const expected =
        hiddenUnits * featureCount + hiddenUnits + hiddenUnits + 2;
    final parts = raw.split(',');
    if (parts.length != expected) return null;
    final v = <double>[];
    for (final p in parts) {
      final d = double.tryParse(p.trim());
      if (d == null || !d.isFinite) return null;
      v.add(d);
    }
    var i = 0;
    List<double> take(int n) => v.sublist(i, i += n);
    return MatchNet(
      w1: take(hiddenUnits * featureCount),
      b1: take(hiddenUnits),
      w2: take(hiddenUnits),
      b2: v[i++],
      skip: v[i++],
    );
  }

  /// Weights from the offline trainer (`tool/train_nn_corpus.dart`).
  ///
  /// Trained 2026-10-17 on the MacServer's full corpus: High Stakes 2024-25 +
  /// Push Back 2025-26 (80 events each, evenly spread through the season) plus
  /// the FIRST 70% of Override 2026-27 to date. Qualification matches only,
  /// features from `PredictionEngine.featuresFor`, tuned analytic baseline.
  ///
  /// Evidence (all out of sample; negative delta = better than plain TrueSkill):
  ///   * Override, last 30% (1,583 matches, never trained on): accuracy 66.52%
  ///     vs 65.26%, log-loss 0.6201 vs 0.6251, delta -0.0051 +/- 0.0042
  ///     (t = -1.21).
  ///   * Cross-season sanity (different run: train High Stakes only, blind
  ///     Push Back, 5,350 matches): accuracy 74.19% vs 73.91%, log-loss 0.5212
  ///     vs 0.5302; its own last-30% tail delta -0.0073 +/- 0.0050 (t = -1.47).
  ///   Honest reading: a small, consistent gain in probability CALIBRATION
  ///   (log-loss/Brier) - accuracy is roughly unchanged - and no single test is
  ///   significant on its own (pooled t ~ -1.9). The skip connection means the
  ///   net only nudges TrueSkill's anchor, and the on-device ModelTuner replaces
  ///   it only with a net that beats this one on that device's own held-out
  ///   matches. Refresh as Override accumulates events:
  ///   `train_nn_corpus --train=190,197 --blind=204`, then `--eval-weights`.
  static const String trainedWeights =
      '0.341429,0.043328,0.234396,0.304295,-0.077556,-0.361447,0.335825,0.197049,0.182206,-0.087456,0.215760,-0.008642,-0.591001,-0.096430,-0.837208,0.299123,0.281987,-0.391093,0.261392,0.434900,-0.314747,0.034166,0.019379,-0.073641,0.123731,0.042515,0.147165,-0.413017,-0.236877,0.089879,0.022835,-0.149443,-0.128890,0.163821,-0.220652,0.205785,-0.162450,-0.314713,0.448701,-0.229582,-0.851955,0.009996,0.076469,0.623790,1.026505,-0.225720,0.973237,-0.139102,-0.154885,0.007866,0.086050,-0.034056,0.201240,0.118421,0.474845,0.266613,0.407721,-0.227916,0.401694,-0.233836,-0.506555,-0.057727,0.199264,-0.263064,-0.147302,-0.047336,0.022035,-0.028597,0.046623,-0.151027,-0.049469,0.047278,0.088378,-0.445719,0.046775,-0.166766,0.089113,0.813131,0.151700,-0.190687,0.054942,0.839932';

  /// The net the app predicts with.
  static MatchNet active() =>
      deserialize(trainedWeights) ?? MatchNet.baseline();

  /// True when a trained net is in play rather than the pass-through.
  static bool get isTrained => deserialize(trainedWeights) != null;
}

/// Builds [MatchNet]'s input vector.
///
/// Defined here, on plain scalars, rather than inside [PredictionEngine], so
/// that the app, the offline trainer in `tool/train_nn.dart`, and the tests
/// all feed the net through one definition. A feature vector that drifts
/// between training and inference is the classic way a model that scored
/// well offline underperforms in production, and it fails silently.
abstract final class MatchFeatures {
  /// Divisor for the z-score-difference features. They're differences of
  /// values clamped to ±2.5, so ±5 is the full range — this maps that onto
  /// roughly [-1, 1], where tanh units are actually sensitive.
  static const double _zScale = 5.0;

  /// [analyticProb] is `TrueSkill.winProbability(red, blue, beta: ...)`, the
  /// same number the non-NN engine returns. [varRed]/[varBlue] are sums of
  /// σ² over each alliance; [playedRed]/[playedBlue] are match counts.
  static ({List<double> features, double anchorLogit}) build({
    required double analyticProb,
    required double varRed,
    required double varBlue,
    required int playedRed,
    required int playedBlue,
    required double beta,
    required int allianceCount,
    double dStat = 0,
    double dEpa = 0,
    double dCcwm = 0,
    double dPrior = 0,
    double dSos = 0,
  }) {
    final anchorLogit = MatchNet.logit(analyticProb);
    final varSum = varRed + varBlue;
    final denom = sqrt(allianceCount * beta * beta + varSum);
    // How much of the match's spread is "we don't know these teams yet"
    // rather than inherent match noise.
    final relSpread = denom < 1e-9 ? 0.0 : sqrt(varSum) / denom;
    // Decays from 1 (never seen either alliance) toward 0 as evidence piles
    // up. This is the feature that lets the net learn *interactions* the
    // linear blend can't — "trust EPA while σ is high, trust TrueSkill once
    // it isn't" is a product of two inputs, not a sum.
    final evidence = 1 / (1 + min(playedRed, playedBlue) / 6.0);

    return (
      features: [
        anchorLogit / 2,
        relSpread,
        evidence,
        dStat / _zScale,
        dEpa / _zScale,
        dCcwm / _zScale,
        dPrior / _zScale,
        dSos / _zScale,
      ],
      anchorLogit: anchorLogit,
    );
  }
}

/// One training example: the inputs, the anchor, and who actually won.
class MatchSample {
  final List<double> features;
  final double anchorLogit;

  /// 1 when red won, 0 when blue won. Draws are excluded upstream — a tie
  /// is not a 0.5 label, it's a different outcome the binary head can't
  /// represent, and including them as 0.5 biases the fit toward the middle.
  final double label;

  const MatchSample(this.features, this.anchorLogit, this.label);
}

/// Mini-batch gradient descent with momentum on log-loss + L2.
///
/// Plain SGD rather than Adam on purpose: the loss is near-convex around the
/// baseline this starts from, the dataset is thousands of rows not millions,
/// and an optimiser with per-parameter state is more code to get wrong than
/// it is accuracy to gain here.
class NetTrainer {
  final double learningRate;
  final double momentum;

  /// L2 penalty. Applies to the hidden layers only — the skip weight is
  /// pulled toward 1 by [skipAnchor] instead, since decaying it toward 0
  /// would be decaying *away* from the analytic baseline.
  final double l2;
  final double skipAnchor;

  const NetTrainer({
    this.learningRate = 0.05,
    this.momentum = 0.9,
    this.l2 = 1e-4,
    this.skipAnchor = 1e-3,
  });

  /// Mean log-loss (cross-entropy) of [net] over [data]. Lower is better;
  /// this is the quantity training minimises and the honest way to compare
  /// two nets, since accuracy alone ignores confidence.
  static double logLoss(MatchNet net, List<MatchSample> data) {
    if (data.isEmpty) return 0;
    var sum = 0.0;
    for (final s in data) {
      final p = net.predict(s.features, s.anchorLogit).clamp(1e-9, 1 - 1e-9);
      sum += -(s.label * log(p) + (1 - s.label) * log(1 - p));
    }
    return sum / data.length;
  }

  /// Brier score — mean squared error of the probability. Reported
  /// alongside log-loss because it's what the existing [ModelTuner] hill
  /// climbs, so the two systems stay comparable.
  static double brier(MatchNet net, List<MatchSample> data) {
    if (data.isEmpty) return 0;
    var sum = 0.0;
    for (final s in data) {
      final p = net.predict(s.features, s.anchorLogit);
      sum += (p - s.label) * (p - s.label);
    }
    return sum / data.length;
  }

  /// Fraction of matches whose favourite actually won. Coin-flip predictions
  /// (p == 0.5) count as half, so a net that learns nothing scores 0.5
  /// rather than being flattered by tie-breaking in its favour.
  static double accuracy(MatchNet net, List<MatchSample> data) {
    if (data.isEmpty) return 0;
    var hits = 0.0;
    for (final s in data) {
      final p = net.predict(s.features, s.anchorLogit);
      if (p == 0.5) {
        hits += 0.5;
      } else if ((p > 0.5) == (s.label > 0.5)) {
        hits += 1;
      }
    }
    return hits / data.length;
  }

  /// Analytic gradient of mean log-loss over [batch], as flat arrays
  /// matching [MatchNet]'s fields. Verified against a numerical gradient in
  /// `test/nn_test.dart` — the one part of this file where a sign error
  /// would silently produce a net that trains to garbage instead of failing.
  static ({
    List<double> gw1,
    List<double> gb1,
    List<double> gw2,
    double gb2,
    double gskip,
  }) gradient(MatchNet net, List<MatchSample> batch) {
    const f = MatchNet.featureCount;
    const h = MatchNet.hiddenUnits;
    final gw1 = List<double>.filled(h * f, 0);
    final gb1 = List<double>.filled(h, 0);
    final gw2 = List<double>.filled(h, 0);
    var gb2 = 0.0;
    var gskip = 0.0;
    if (batch.isEmpty) {
      return (gw1: gw1, gb1: gb1, gw2: gw2, gb2: gb2, gskip: gskip);
    }

    for (final s in batch) {
      // Forward, keeping the hidden activations for the backward pass.
      final act = List<double>.filled(h, 0);
      var z = net.b2 + net.skip * s.anchorLogit;
      for (var i = 0; i < h; i++) {
        var a = net.b1[i];
        final row = i * f;
        for (var j = 0; j < f; j++) {
          a += net.w1[row + j] * s.features[j];
        }
        act[i] = MatchNet._tanh(a);
        z += net.w2[i] * act[i];
      }
      final p = MatchNet._sigmoid(z);

      // d(logloss)/dz for a sigmoid output is just (p - label).
      final dz = p - s.label;
      gb2 += dz;
      gskip += dz * s.anchorLogit;
      for (var i = 0; i < h; i++) {
        gw2[i] += dz * act[i];
        // tanh'(a) = 1 - tanh(a)^2
        final da = dz * net.w2[i] * (1 - act[i] * act[i]);
        gb1[i] += da;
        final row = i * f;
        for (var j = 0; j < f; j++) {
          gw1[row + j] += da * s.features[j];
        }
      }
    }

    final n = batch.length.toDouble();
    for (var i = 0; i < gw1.length; i++) {
      gw1[i] /= n;
    }
    for (var i = 0; i < h; i++) {
      gb1[i] /= n;
      gw2[i] /= n;
    }
    return (gw1: gw1, gb1: gb1, gw2: gw2, gb2: gb2 / n, gskip: gskip / n);
  }

  /// Trains [epochs] passes over [data], shuffling each epoch, and returns
  /// the net with the best [validation] log-loss seen — not the last one.
  /// Without that, a long run happily hands back an overfit net.
  ///
  /// Pass an empty [validation] to select on training loss instead (only
  /// sensible for tiny synthetic fits).
  MatchNet train(
    List<MatchSample> data, {
    required List<MatchSample> validation,
    int epochs = 60,
    int batchSize = 64,
    Random? rng,
    void Function(int epoch, double trainLoss, double valLoss)? onEpoch,
  }) {
    final random = rng ?? Random(20260724);
    var net = MatchNet.initial(random);
    if (data.isEmpty) return MatchNet.baseline();

    final score = validation.isEmpty ? data : validation;
    var best = net;
    var bestLoss = logLoss(net, score);

    // Momentum buffers.
    final vw1 = List<double>.filled(net.w1.length, 0);
    final vb1 = List<double>.filled(net.b1.length, 0);
    final vw2 = List<double>.filled(net.w2.length, 0);
    var vb2 = 0.0;
    var vskip = 0.0;

    final order = List<int>.generate(data.length, (i) => i);
    for (var epoch = 0; epoch < epochs; epoch++) {
      order.shuffle(random);
      for (var start = 0; start < order.length; start += batchSize) {
        final end = min(start + batchSize, order.length);
        final batch = [for (var i = start; i < end; i++) data[order[i]]];
        final g = gradient(net, batch);

        final w1 = List<double>.of(net.w1);
        final b1 = List<double>.of(net.b1);
        final w2 = List<double>.of(net.w2);
        for (var i = 0; i < w1.length; i++) {
          vw1[i] = momentum * vw1[i] - learningRate * (g.gw1[i] + l2 * w1[i]);
          w1[i] += vw1[i];
        }
        for (var i = 0; i < b1.length; i++) {
          vb1[i] = momentum * vb1[i] - learningRate * g.gb1[i];
          b1[i] += vb1[i];
          vw2[i] = momentum * vw2[i] - learningRate * (g.gw2[i] + l2 * w2[i]);
          w2[i] += vw2[i];
        }
        vb2 = momentum * vb2 - learningRate * g.gb2;
        // Regularise the skip toward 1 (the analytic baseline), not toward 0.
        vskip = momentum * vskip -
            learningRate * (g.gskip + skipAnchor * (net.skip - 1));
        net = MatchNet(
          w1: w1,
          b1: b1,
          w2: w2,
          b2: net.b2 + vb2,
          skip: net.skip + vskip,
        );
      }

      final trainLoss = logLoss(net, data);
      final valLoss = validation.isEmpty ? trainLoss : logLoss(net, validation);
      onEpoch?.call(epoch, trainLoss, valLoss);
      if (valLoss < bestLoss) {
        bestLoss = valLoss;
        best = net;
      }
    }
    return best;
  }
}
