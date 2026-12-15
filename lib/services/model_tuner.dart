import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/match.dart';
import '../utils/logger.dart';
import '../utils/nn.dart';
import '../utils/trueskill.dart';
import 'corpus_replay.dart';
import 'engine_params.dart';

// Re-exported so the many call sites that reach for these through
// `model_tuner.dart` keep working. They live apart because the trainers in
// tool/ must import them without pulling in shared_preferences.
export 'corpus_replay.dart';
export 'engine_params.dart';

/// Input for [_samplesJob]. A named type rather than a record so it is
/// trivially sendable to a worker isolate.
class _SamplesJob {
  final List<VexMatch> corpus;
  final EngineParams params;
  const _SamplesJob(this.corpus, this.params);
}

/// The one expensive step of a learning round (the engine rebuilds re-solve
/// OPR over every team seen — cubic). Top-level so `compute()` can run it on a
/// worker isolate: on iOS the UI keeps drawing while it grinds; on web, where
/// there are no isolates, `compute()` simply runs it inline.
List<MatchSample> _samplesJob(_SamplesJob job) =>
    CorpusReplay.samples(job.corpus, params: job.params);

/// What the tuner learned this round.
class TunedModel {
  final EngineParams params;
  final MatchNet net;

  /// Held-out log-loss the net was accepted on. Recorded so a later round —
  /// or another teammate's net — has to actually beat a number, not just be
  /// newer.
  final double heldOutLoss;
  final int corpusSize;

  const TunedModel({
    required this.params,
    required this.net,
    required this.heldOutLoss,
    required this.corpusSize,
  });
}

/// Continuous self-training: every time the cached season corpus has grown
/// meaningfully (new events browsed, tournament mode snapshots), replay it
/// chronologically, hill-climb the rating parameters, and fine-tune the net
/// on top of them — predictions keep improving with every event the team
/// touches. Cheap enough to run on a phone: one replay is O(matches) and the
/// net is ~90 parameters.
abstract final class ModelTuner {
  static const _kBeta = 'model.beta';
  static const _kTau = 'model.tau';
  static const _kPrior = 'model.priorScale';
  static const _kInterEvent = 'model.interEventTau';
  static const _kTunedAt = 'model.tunedAtCount';
  static const _kNet = 'model.net';
  static const _kNetLoss = 'model.netHeldOutLoss';

  static EngineParams load(SharedPreferences prefs) => EngineParams(
        beta: prefs.getDouble(_kBeta) ?? EngineParams.defaults.beta,
        tau: prefs.getDouble(_kTau) ?? EngineParams.defaults.tau,
        priorScale:
            prefs.getDouble(_kPrior) ?? EngineParams.defaults.priorScale,
        interEventTau: prefs.getDouble(_kInterEvent) ??
            EngineParams.defaults.interEventTau,
      );

  /// The net this device predicts with: whatever it last learned or adopted,
  /// falling back to the shipped weights and finally to the exact-baseline
  /// pass-through. A corrupt stored value degrades to baseline, never throws.
  static MatchNet loadNet(SharedPreferences prefs) =>
      MatchNet.deserialize(prefs.getString(_kNet)) ?? MatchNet.active();

  /// Whether this device has a net of its own (trained or adopted here).
  static bool hasLocalNet(SharedPreferences prefs) =>
      MatchNet.deserialize(prefs.getString(_kNet)) != null;

  /// Best held-out log-loss this device has verified, or null if it has never
  /// trained. Any replacement net has to beat this on local data.
  static double? netLoss(SharedPreferences prefs) =>
      prefs.getDouble(_kNetLoss);

  /// Retunes when the corpus is big enough and has grown ≥200 matches or
  /// ≥20% since the last tune. Returns the new model, or null if skipped.
  static Future<TunedModel?> maybeRetune({
    required List<VexMatch> seasonMatches,
    required SharedPreferences prefs,
  }) async {
    final corpus = CorpusReplay.clean(seasonMatches);
    if (corpus.length < 150) return null;
    final tunedAt = prefs.getInt(_kTunedAt) ?? 0;
    if (corpus.length < tunedAt + 200 && corpus.length < tunedAt * 1.2) {
      return null;
    }

    final sw = Stopwatch()..start();

    // --- 1. Rating parameters, as before. ---
    var best = load(prefs);
    var bestBrier = _replayBrier(best, corpus);
    final rng = math.Random(corpus.length); // deterministic per corpus size
    for (var round = 0; round < 3; round++) {
      final heat = 1.0 - round * 0.3;
      for (var i = 0; i < 6; i++) {
        final cand = best.mutate(rng, heat);
        final b = _replayBrier(cand, corpus);
        if (b < bestBrier) {
          best = cand;
          bestBrier = b;
        }
      }
    }

    // --- 2. The net, on top of the freshly tuned ratings. ---
    final all = await compute(_samplesJob, _SamplesJob(corpus, best));
    final (train, heldOut) = CorpusReplay.split(all);
    final incumbent = loadNet(prefs);
    var net = incumbent;
    var loss = double.infinity;

    if (heldOut.isNotEmpty && train.length >= 100) {
      // Fewer epochs than the offline trainer: this runs on a phone after a
      // leaderboard refresh, and the net is warm-started from what we
      // already have rather than from scratch.
      final candidate = const NetTrainer().train(
        train,
        validation: heldOut,
        epochs: 25,
        rng: math.Random(corpus.length),
      );
      final candidateLoss = NetTrainer.logLoss(candidate, heldOut);
      final incumbentLoss = NetTrainer.logLoss(incumbent, heldOut);
      final baselineLoss =
          NetTrainer.logLoss(MatchNet.baseline(), heldOut);

      // Adopt only if it beats BOTH what we're using and the plain analytic
      // model. Without the baseline clause a run of unlucky corpora could
      // walk the net somewhere worse than doing nothing at all.
      if (candidateLoss < incumbentLoss && candidateLoss < baselineLoss) {
        net = candidate;
        loss = candidateLoss;
        await prefs.setString(_kNet, candidate.serialize());
        await prefs.setDouble(_kNetLoss, candidateLoss);
        log.i('Net improved: held-out log-loss '
            '${incumbentLoss.toStringAsFixed(4)} → '
            '${candidateLoss.toStringAsFixed(4)} '
            '(baseline ${baselineLoss.toStringAsFixed(4)})');
      } else {
        loss = math.min(incumbentLoss, baselineLoss);
        log.i('Net unchanged: candidate ${candidateLoss.toStringAsFixed(4)} '
            'did not beat incumbent ${incumbentLoss.toStringAsFixed(4)} / '
            'baseline ${baselineLoss.toStringAsFixed(4)}');
      }
    }

    await prefs.setDouble(_kBeta, best.beta);
    await prefs.setDouble(_kTau, best.tau);
    await prefs.setDouble(_kPrior, best.priorScale);
    await prefs.setDouble(_kInterEvent, best.interEventTau);
    await prefs.setInt(_kTunedAt, corpus.length);
    log.i('Self-tune on ${corpus.length} matches in ${sw.elapsedMilliseconds}'
        'ms → $best (Brier ${bestBrier.toStringAsFixed(4)})');

    return TunedModel(
      params: best,
      net: net,
      heldOutLoss: loss,
      corpusSize: corpus.length,
    );
  }

  /// Considers nets learned by teammates and adopts the best one **only if it
  /// beats the local net on this device's own held-out matches**.
  ///
  /// The uploader's self-reported score is never trusted, for two reasons.
  /// Devices hold different corpora, so their numbers aren't comparable; and
  /// the weights table is writable with the anon key that ships inside the
  /// app, so a hostile or simply broken row must not be able to degrade
  /// anyone. Re-scoring locally makes a bad upload a wasted download and
  /// nothing worse.
  ///
  /// Returns the adopted net, or null if the local one stays.
  static Future<MatchNet?> adoptBestShared({
    required List<String> candidateWeights,
    required List<VexMatch> seasonMatches,
    required SharedPreferences prefs,
  }) async {
    if (candidateWeights.isEmpty) return null;
    final corpus = CorpusReplay.clean(seasonMatches);
    if (corpus.length < 150) return null;

    final params = load(prefs);
    final (_, heldOut) = CorpusReplay.split(
      await compute(_samplesJob, _SamplesJob(corpus, params)),
    );
    if (heldOut.length < 30) return null;

    final local = loadNet(prefs);
    var best = local;
    var bestLoss = math.min(
      NetTrainer.logLoss(local, heldOut),
      NetTrainer.logLoss(MatchNet.baseline(), heldOut),
    );
    var adopted = false;

    for (final raw in candidateWeights) {
      final candidate = MatchNet.deserialize(raw);
      if (candidate == null) continue; // malformed upload: ignore silently
      final l = NetTrainer.logLoss(candidate, heldOut);
      if (l.isFinite && l < bestLoss) {
        best = candidate;
        bestLoss = l;
        adopted = true;
      }
    }

    if (!adopted) return null;
    await prefs.setString(_kNet, best.serialize());
    await prefs.setDouble(_kNetLoss, bestLoss);
    log.i('Adopted a teammate\'s net: local held-out log-loss now '
        '${bestLoss.toStringAsFixed(4)} over ${heldOut.length} matches');
    return best;
  }

  /// Chronological replay with persistent ratings across events; predictions
  /// are made before each update, so Brier is honest by construction.
  static double _replayBrier(EngineParams p, List<VexMatch> corpus) {
    final ratings = <int, TrueSkillRating>{};
    final lastEvent = <int, int>{};
    var brierSum = 0.0;
    var n = 0;

    for (final m in corpus) {
      final red = m.red!, blue = m.blue!;
      final redIds = red.teams.map((t) => t.team.id).toList();
      final blueIds = blue.teams.map((t) => t.team.id).toList();

      // Re-widen σ when a team shows up at a new event.
      for (final id in [...redIds, ...blueIds]) {
        final r = ratings[id];
        if (r != null && lastEvent[id] != m.event.id) {
          ratings[id] = TrueSkillRating(
            mu: r.mu,
            sigma: math.sqrt(math.min(TrueSkill.sigma0 * TrueSkill.sigma0,
                r.sigma * r.sigma + p.interEventTau * p.interEventTau)),
          );
        }
        lastEvent[id] = m.event.id;
      }

      List<TrueSkillRating> of(List<int> ids) =>
          [for (final id in ids) ratings[id] ?? const TrueSkillRating()];

      final rs = red.score!, bs = blue.score!;
      if (rs != bs) {
        final prob =
            TrueSkill.winProbability(of(redIds), of(blueIds), beta: p.beta);
        final o = rs > bs ? 1.0 : 0.0;
        brierSum += (prob - o) * (prob - o);
        n++;
      }

      final (List<TrueSkillRating> upA, List<TrueSkillRating> upB) = rs >= bs
          ? TrueSkill.rateTwoTeams(of(redIds), of(blueIds),
              draw: rs == bs, beta: p.beta, tau: p.tau)
          : TrueSkill.rateTwoTeams(of(blueIds), of(redIds),
              beta: p.beta, tau: p.tau);
      final newRed = rs >= bs ? upA : upB;
      final newBlue = rs >= bs ? upB : upA;
      for (final (i, id) in redIds.indexed) {
        ratings[id] = newRed[i];
      }
      for (final (i, id) in blueIds.indexed) {
        ratings[id] = newBlue[i];
      }
    }
    return n == 0 ? 1 : brierSum / n;
  }
}
