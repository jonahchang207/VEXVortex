// Shared, pure-Dart (no Flutter, no dart:io) fixture for VM ↔ web numerical
// parity of the on-device intelligence: TrueSkill, AdvancedStats
// (OPR/DPR/CCWM/EPA), the PredictionEngine (+ its MatchNet) and the
// qualification projection.
//
// Two consumers:
//   * test/web/prediction_parity_test.dart — asserts VM goldens for the
//     baseline net (runs under `flutter test`, and under
//     `flutter test --platform chrome` when a browser runner is available).
//   * test/web/parity_main.dart + test/web/parity_check.mjs — runs this same
//     fixture on the Dart VM and as dart2js JavaScript (the web build's
//     compiler) and diffs the two outputs. That comparison is relative, so it
//     stays valid whatever MatchNet.active() is at run time (the trained
//     weights in lib/utils/nn.dart change independently of this test).
library;

import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/models/ranking.dart';
import 'package:vex_vortex/models/skill.dart';
import 'package:vex_vortex/services/advanced_stats.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/utils/nn.dart';

/// Deterministic Lehmer generator (MINSTD) — no dart:math Random, whose
/// sequence is not specified to be identical across platforms.
///
/// Every intermediate stays below 2^53. That matters: on the web a Dart `int`
/// is a JS double, so the classic `s * 1103515245` LCG (product up to 2^61)
/// silently loses bits and generates a *different fixture* in the browser —
/// which is exactly what the first version of this file did.
class ParityLcg {
  int _s;
  ParityLcg(int seed) : _s = seed % 2147483646 + 1;
  int next(int bound) {
    _s = (_s * 48271) % 2147483647; // product < 2^47
    return _s % bound;
  }

  /// Uniform-ish in [-1, 1), built from integers only so both platforms
  /// produce the identical double.
  double signed() => next(20001) / 10000.0 - 1.0;
}

VexMatch _m(int id, List<int> red, List<int> blue, int? rs, int? bs) =>
    VexMatch.fromJson({
      'id': id,
      'round': 2,
      'instance': 1,
      'matchnum': id,
      'scored': rs != null,
      'name': 'Q$id',
      'alliances': [
        {
          'color': 'red',
          'score': rs,
          'teams': [
            for (final t in red) {'team': {'id': t, 'name': 'T$t'}},
          ],
        },
        {
          'color': 'blue',
          'score': bs,
          'teams': [
            for (final t in blue) {'team': {'id': t, 'name': 'T$t'}},
          ],
        },
      ],
    });

typedef ParityFixture = ({
  List<VexMatch> matches,
  List<Ranking> rankings,
  List<SkillRun> skills,
});

/// 16 teams with hidden strengths; 48 played quals, 12 still to play.
ParityFixture parityFixture() {
  final rng = ParityLcg(20261016);
  final strength = [for (var t = 0; t < 16; t++) 30 + (t * 7) % 50];
  final matches = <VexMatch>[];
  final wp = List<int>.filled(16, 0);
  for (var i = 1; i <= 60; i++) {
    final picks = <int>[];
    while (picks.length < 4) {
      final t = rng.next(16);
      if (!picks.contains(t)) picks.add(t);
    }
    final red = [picks[0] + 1, picks[1] + 1], blue = [picks[2] + 1, picks[3] + 1];
    if (i <= 48) {
      final rs = strength[picks[0]] + strength[picks[1]] + rng.next(30);
      final bs = strength[picks[2]] + strength[picks[3]] + rng.next(30);
      matches.add(_m(i, red, blue, rs, bs));
      for (final t in rs >= bs ? red : blue) {
        wp[t - 1] += rs == bs ? 1 : 2;
      }
    } else {
      matches.add(_m(i, red, blue, null, null));
    }
  }
  final order = [for (var t = 1; t <= 16; t++) t]
    ..sort((a, b) => wp[b - 1] != wp[a - 1] ? wp[b - 1] - wp[a - 1] : a - b);
  final rankings = [
    for (final (i, t) in order.indexed)
      Ranking.fromJson({
        'id': t,
        'rank': i + 1,
        'team': {'id': t, 'name': 'T$t'},
        'wp': wp[t - 1],
        'ap': (t * 3) % 11,
        'sp': 100 + t * 5,
        'average_points': 40.0 + strength[t - 1],
      }),
  ];
  final skills = [
    for (var t = 1; t <= 16; t++)
      SkillRun.fromJson({
        'id': t,
        'team': {'id': t, 'name': 'T$t'},
        'event': {'id': 1, 'name': 'E'},
        'type': t.isEven ? 'driver' : 'programming',
        'score': strength[t - 1] * 2,
        'attempts': 1,
      }),
  ];
  return (matches: matches, rankings: rankings, skills: skills);
}

/// A fixed, non-trivial net (every weight non-zero) so the parity run
/// exercises the hidden layer's tanh/exp path, not just the skip connection
/// the baseline uses.
MatchNet parityProbeNet() {
  final rng = ParityLcg(7);
  return MatchNet(
    w1: [
      for (var i = 0; i < MatchNet.hiddenUnits * MatchNet.featureCount; i++)
        rng.signed() * 0.6,
    ],
    b1: [for (var i = 0; i < MatchNet.hiddenUnits; i++) rng.signed() * 0.2],
    w2: [for (var i = 0; i < MatchNet.hiddenUnits; i++) rng.signed() * 0.8],
    b2: rng.signed() * 0.1,
    skip: 0.9,
  );
}

/// Every number the app derives from [parityFixture] under [net].
typedef ParityResults = ({
  Map<int, double> winProbability,
  Map<int, double> rating,
  Map<int, double> opr,
  Map<int, double> epa,
  Map<int, int> projected,
});

ParityResults parityResults(MatchNet net) {
  final f = parityFixture();
  final engine = PredictionEngine.build(
    matches: f.matches,
    skills: f.skills,
    rankings: f.rankings,
    params: EngineParams.defaults,
    net: net,
  );
  final stats = AdvancedStats.compute(f.matches);
  return (
    winProbability: {
      for (final m in f.matches.where((m) => !m.hasResult))
        m.id: engine.redWinProbability(m)!,
    },
    rating: {for (var t = 1; t <= 16; t++) t: engine.ratingOf(t)},
    opr: {for (var t = 1; t <= 16; t++) t: stats.of(t).opr},
    epa: {for (var t = 1; t <= 16; t++) t: stats.of(t).epa},
    projected:
        engine.projectedRankByTeam(matches: f.matches, rankings: f.rankings),
  );
}

/// Line-oriented dump (`net section id value`), values printed with 17
/// significant digits so a parse on the other side recovers the exact double
/// on both VM and JS.
String parityDump() {
  final nets = {
    'baseline': MatchNet.baseline(),
    'probe': parityProbeNet(),
    'active': MatchNet.active(),
  };
  final out = StringBuffer();
  for (final n in nets.entries) {
    final r = parityResults(n.value);
    void section(String name, Map<int, num> values) {
      final keys = values.keys.toList()..sort();
      for (final k in keys) {
        final v = values[k]!;
        out.writeln('${n.key} $name $k '
            '${v is int ? v : (v as double).toStringAsPrecision(17)}');
      }
    }

    section('win', r.winProbability);
    section('rating', r.rating);
    section('opr', r.opr);
    section('epa', r.epa);
    section('projected', r.projected);
  }
  return out.toString();
}
