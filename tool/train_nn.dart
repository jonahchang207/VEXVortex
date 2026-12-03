// VEX Vortex — neural-net trainer for match outcomes.
//
// Trains `MatchNet` (lib/utils/nn.dart) on real VEX match data and reports a
// blind, out-of-sample evaluation against the analytic TrueSkill baseline the
// app ships with today.
//
//   dart run tool/train_nn.dart --key=YOUR_VEX_API_KEY
//   dart run tool/train_nn.dart                        (key via VEX_KEY env)
//
// Protocol (same discipline as tool/train_full.dart, so the numbers are
// comparable to the 73.2% blind figure recorded in session 13):
//
//   * Two completed seasons. The OLDER one trains; the NEWER one is never
//     touched by training or model selection and is reported blind.
//   * Season-continuous chronological replay: ratings persist across events,
//     sigma re-widens between events, and every prediction is made BEFORE the
//     result updates anything. No leakage by construction.
//   * Features come from `MatchFeatures.build` — the same function the app
//     calls at inference — so what is trained is what runs.
//   * EPA/CCWM for an event are computed from the season SO FAR, excluding
//     that event, mirroring what the app knows when you open it.
//
// Output ends with a WEIGHTS= line. Paste it into `MatchNet.trainedWeights`
// to put the trained net live, and record the blind numbers next to it.
//
// Reuses the fetch + disk cache from train_full.dart:
//   %LOCALAPPDATA%\VexVortexLab\cache\<seasonId>\<eventId>.json
// Re-running is incremental — cached seasons load in seconds.

import 'dart:io';
import 'dart:math';

import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/corpus_replay.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/utils/nn.dart';

import 'train_full.dart' as lab;

/// Learned rating parameters adopted in session 13 — the net is trained on
/// top of the tuned analytic model, not the untuned one, so any improvement
/// it shows is genuinely additional.
const double kBeta = 9.84;
const double kTau = 0.025;
const double kPriorScale = 8.45;
const double kInterEventTau = 5.87;

void say(String m) => stdout.writeln(m);

// ─────────────────────── MatchLite → the app's model ───────────────────────

/// The trainer works from the compact cached form, but every downstream call
/// (AdvancedStats, and the feature builder) takes the real model. Rebuild it
/// rather than reimplementing those on the compact type — a second
/// implementation is how the trainer and the app quietly diverge.
VexMatch toVexMatch(lab.MatchLite m, int eventId, int index) => VexMatch(
      id: eventId * 100000 + index,
      event: IdInfo(id: eventId, name: ''),
      division: const IdInfo(id: 0, name: ''),
      round: 2, // qualification
      instance: 0,
      matchnum: index,
      scheduled: DateTime.fromMillisecondsSinceEpoch(m.time * 60000),
      started: DateTime.fromMillisecondsSinceEpoch(m.time * 60000),
      scored: true,
      name: 'Q$index',
      alliances: [
        Alliance(
          color: 'red',
          score: m.redScore,
          teams: [
            for (final id in m.red)
              AllianceTeam(team: IdInfo(id: id, name: '$id')),
          ],
        ),
        Alliance(
          color: 'blue',
          score: m.blueScore,
          teams: [
            for (final id in m.blue)
              AllianceTeam(team: IdInfo(id: id, name: '$id')),
          ],
        ),
      ],
    );

// ───────────────────────────── sample building ─────────────────────────────

/// Converts a cached season into the app's models and replays it through
/// [CorpusReplay] — the same code the on-device tuner uses, which is in turn
/// built on the same `PredictionEngine.featuresFor` that serves live
/// predictions. This file deliberately contains no replay logic of its own:
/// an offline trainer with its own copy is exactly how a model comes to score
/// well here and disappoint in the app.
({List<MatchSample> samples, int matches}) buildSamples(
    List<lab.EventLite> season) {
  final corpus = <VexMatch>[];
  final skillsByEvent = <int, List<SkillRun>>{};

  for (final event in season) {
    final matches = [...event.matches]..sort((a, b) => a.time.compareTo(b.time));
    for (final (i, m) in matches.indexed) {
      corpus.add(toVexMatch(m, event.id, i));
    }
    // The cached form keeps only the combined score per team; rebuild it as
    // a driver run so SkillsStanding.combined reproduces the same number.
    skillsByEvent[event.id] = [
      for (final e in event.skillsCombined.entries)
        SkillRun.fromJson({
          'id': e.key,
          'event': {'id': event.id, 'name': ''},
          'team': {'id': e.key, 'name': '${e.key}'},
          'type': 'driver',
          'season': {'id': 0, 'name': ''},
          'rank': 0,
          'score': e.value.round(),
          'attempts': 1,
        }),
    ];
  }

  return (
    samples: CorpusReplay.samples(
      corpus,
      params: const EngineParams(
        beta: kBeta,
        tau: kTau,
        priorScale: kPriorScale,
        interEventTau: kInterEventTau,
      ),
      skillsByEvent: skillsByEvent,
    ),
    matches: corpus.length,
  );
}

// ──────────────────────────────── reporting ────────────────────────────────

void report(String label, MatchNet net, List<MatchSample> data) {
  say('  ${label.padRight(22)} '
      'acc ${(NetTrainer.accuracy(net, data) * 100).toStringAsFixed(2)}%  '
      'logloss ${NetTrainer.logLoss(net, data).toStringAsFixed(4)}  '
      'brier ${NetTrainer.brier(net, data).toStringAsFixed(4)}');
}

/// Reliability check: within each confidence bucket, does the predicted rate
/// match the observed one? A net can win on accuracy while being badly
/// overconfident, and an overconfident win bar is worse than a modest one.
void calibration(MatchNet net, List<MatchSample> data) {
  const buckets = 5;
  final sumP = List<double>.filled(buckets, 0);
  final sumY = List<double>.filled(buckets, 0);
  final n = List<int>.filled(buckets, 0);
  for (final s in data) {
    final p = net.predict(s.features, s.anchorLogit);
    // Fold onto [0.5, 1] — "confidence in the favourite".
    final conf = p >= 0.5 ? p : 1 - p;
    final y = p >= 0.5 ? s.label : 1 - s.label;
    final b = (((conf - 0.5) / 0.5) * buckets).floor().clamp(0, buckets - 1);
    sumP[b] += conf;
    sumY[b] += y;
    n[b]++;
  }
  say('  calibration (predicted vs actual, by confidence):');
  for (var b = 0; b < buckets; b++) {
    if (n[b] == 0) continue;
    final lo = (50 + b * 10), hi = (50 + (b + 1) * 10);
    say('    $lo-$hi%  predicted ${(sumP[b] / n[b] * 100).toStringAsFixed(1)}%'
        '  actual ${(sumY[b] / n[b] * 100).toStringAsFixed(1)}%'
        '  (n=${n[b]})');
  }
}

// ─────────────────────────────────── main ──────────────────────────────────

Future<void> main(List<String> args) async {
  final keyArg = args
      .firstWhere((a) => a.startsWith('--key='), orElse: () => '')
      .replaceFirst('--key=', '');
  final key = keyArg.isNotEmpty ? keyArg : (Platform.environment['VEX_KEY'] ?? '');
  if (key.isEmpty) {
    say('No API key. Pass --key=... or set VEX_KEY.');
    say('The key is only used to fetch match history; it is never written to '
        'disk or into the weights.');
    exit(2);
  }

  final api = lab.Api(key);
  say('Resolving V5RC seasons...');
  final seasons = await api.getAll('/seasons', {'program[]': '1'});
  seasons.sort((a, b) =>
      ((b['years_start'] as num?)?.toInt() ?? 0)
          .compareTo((a['years_start'] as num?)?.toInt() ?? 0));

  // Newest season with a real match corpus is blind; the one before trains.
  final now = DateTime.now();
  final completed = seasons.where((s) {
    final end = DateTime.tryParse(s['end'] as String? ?? '');
    return end != null && end.isBefore(now);
  }).toList();
  if (completed.length < 2) {
    say('Need two completed seasons; found ${completed.length}.');
    exit(1);
  }
  final blindSeason = completed[0];
  final trainSeason = completed[1];
  say('  train: ${trainSeason['name']}');
  say('  blind: ${blindSeason['name']}');

  final trainEvents = await lab.fetchSeason(
      api, (trainSeason['id'] as num).toInt(), trainSeason['name'] as String);
  final blindEvents = await lab.fetchSeason(
      api, (blindSeason['id'] as num).toInt(), blindSeason['name'] as String);

  say('Building samples...');
  final trainBuilt = buildSamples(trainEvents);
  final blindBuilt = buildSamples(blindEvents);
  final trainAll = trainBuilt.samples;
  final blind = blindBuilt.samples;
  say('  train ${trainAll.length} decisive of ${trainBuilt.matches} matches '
      'across ${trainEvents.length} events');
  say('  blind ${blind.length} decisive of ${blindBuilt.matches} matches '
      'across ${blindEvents.length} events');
  if (trainAll.length < 500 || blind.length < 500) {
    say('Corpus too small to train honestly — aborting.');
    exit(1);
  }

  // Validation slice comes out of the TRAINING season only. The blind season
  // must not influence early stopping or it stops being blind.
  final split = (trainAll.length * 0.85).round();
  final train = trainAll.sublist(0, split);
  final validation = trainAll.sublist(split);

  say('\nTraining (${train.length} train / ${validation.length} validation)...');
  var lastReported = -1;
  final net = const NetTrainer().train(
    train,
    validation: validation,
    epochs: 120,
    rng: Random(20260724),
    onEpoch: (epoch, tl, vl) {
      if (epoch ~/ 10 != lastReported) {
        lastReported = epoch ~/ 10;
        say('  epoch ${epoch.toString().padLeft(3)}  '
            'train ${tl.toStringAsFixed(4)}  val ${vl.toStringAsFixed(4)}');
      }
    },
  );

  final baseline = MatchNet.baseline();
  say('\n=== TRAINING SEASON (in-sample — not evidence, just context) ===');
  report('analytic baseline', baseline, trainAll);
  report('neural net', net, trainAll);

  say('\n=== BLIND SEASON (${blindSeason['name']}) ===');
  report('analytic baseline', baseline, blind);
  report('neural net', net, blind);
  calibration(net, blind);

  final baseAcc = NetTrainer.accuracy(baseline, blind);
  final netAcc = NetTrainer.accuracy(net, blind);
  final baseLoss = NetTrainer.logLoss(baseline, blind);
  final netLoss = NetTrainer.logLoss(net, blind);
  final deltaAcc = (netAcc - baseAcc) * 100;

  say('\nBlind delta: ${deltaAcc >= 0 ? '+' : ''}'
      '${deltaAcc.toStringAsFixed(2)} pts accuracy, '
      'log-loss ${(netLoss - baseLoss).toStringAsFixed(4)}');

  if (netLoss < baseLoss && netAcc >= baseAcc) {
    say('\nThe net beats the analytic baseline out of sample. Paste this into '
        'MatchNet.trainedWeights and record the numbers above beside it:\n');
    say('WEIGHTS=${net.serialize()}');
  } else {
    say('\nThe net does NOT beat the analytic baseline out of sample — do not '
        'ship these weights. MatchNet.baseline() is the honest choice here, '
        'and leaving trainedWeights empty keeps it.');
    say('(rejected weights, for the record: ${net.serialize()})');
    exit(3);
  }
}
