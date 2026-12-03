// Web/VM numerical parity for the on-device intelligence.
//
// The shared fixture (test/web/parity_fixture.dart) is run through
// TrueSkill, AdvancedStats (OPR/DPR/CCWM/EPA), the PredictionEngine (+ its
// MatchNet) and the qualification projection, and compared with golden
// values captured on the Dart VM.
//
//   flutter test test/web/prediction_parity_test.dart                    (VM)
//   flutter test --platform chrome test/web/prediction_parity_test.dart  (dart2js)
//   node test/web/parity_check.mjs   (VM vs dart2js for baseline, a probe
//                                     net AND whatever MatchNet.active() is)
//
// Tolerance is 1e-12: far below anything displayed (win bars round to whole
// percent), but enough to absorb a last-bit difference between the VM's libm
// and V8's Math.exp/log should one ever appear.
@TestOn('vm || browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/utils/nn.dart';

import 'parity_fixture.dart';

/// Golden values captured on the Dart VM with the BASELINE net. Pinned to
/// `MatchNet.baseline()` rather than `MatchNet.active()` on purpose: trained
/// weights land in lib/utils/nn.dart independently of this file, and the
/// cross-target check for whichever net is active is relative (VM vs dart2js,
/// test/web/parity_check.mjs), so it never needs re-capturing.
const _goldenWinProbability = <int, double>{
  49: 0.34757967467233331,
  50: 0.89538844856547195,
  51: 0.65286432843770081,
  52: 0.44818651011311267,
  53: 0.067867737407538528,
  54: 0.54211266043091921,
  55: 0.97864891437011314,
  56: 0.14563311929836228,
  57: 0.68553448338557987,
  58: 0.93138393462942415,
  59: 0.29773584906740741,
  60: 0.20717711739756800,
};
const _goldenRating = <int, double>{
  1: 7.0611075429987240,
  2: 11.395743911388655,
  3: 14.697760301778848,
  4: 14.793704849960363,
  5: 27.392802632963900,
  6: 33.088417959123959,
  7: 35.449452918386264,
  8: 48.547414151153106,
  9: 14.370246188803625,
  10: 16.119442079965552,
  11: 17.431963196486382,
  12: 31.543882490224572,
  13: 32.340950782563318,
  14: 39.226954484731714,
  15: 42.705673279216384,
  16: 16.526987910140978,
};
const _goldenOpr = <int, double>{
  1: 38.077843932957180,
  2: 40.531139875304298,
  3: 51.049552795100851,
  4: 55.538211629617813,
  5: 62.830310862703698,
  6: 75.119125786029699,
  7: 75.877403492578168,
  8: 84.500766872625093,
  9: 43.552487037502395,
  10: 51.787242012817444,
  11: 56.002629856160610,
  12: 67.083649654805313,
  13: 73.097651681256821,
  14: 76.636831093170855,
  15: 87.150834825100745,
  16: 49.429939374599378,
};
const _goldenEpa = <int, double>{
  1: 45.604023120352281,
  2: 42.454277660267962,
  3: 51.402141111516542,
  4: 56.474204910087735,
  5: 60.176379489424626,
  6: 75.045760021007965,
  7: 75.228599587095488,
  8: 82.005893099000048,
  9: 48.140267004678520,
  10: 50.553581477368972,
  11: 55.730717298009395,
  12: 61.780946060749926,
  13: 75.549257204784524,
  14: 78.943878845653430,
  15: 84.351317429881874,
  16: 52.755940700153900,
};
const _goldenProjected = <int, int>{
  14: 1,
  8: 2,
  6: 3,
  7: 4,
  3: 5,
  15: 6,
  13: 7,
  12: 8,
  2: 9,
  11: 10,
  5: 11,
  10: 12,
  4: 13,
  1: 14,
  9: 15,
  16: 16,
};
/// Set to true to print fresh goldens instead of asserting (VM only).
const _capture = false;

void main() {
  test('predictions are identical to the Dart VM goldens', () {
    final r = parityResults(MatchNet.baseline());
    final probs = r.winProbability;
    final ratings = r.rating;
    final opr = r.opr;
    final epa = r.epa;
    final projected = r.projected;

    if (_capture) {
      String fmt(Map<int, num> m) => m.entries
          .map((e) => '  ${e.key}: ${e.value is int ? e.value : (e.value as double).toStringAsPrecision(17)},')
          .join('\n');
      // ignore: avoid_print
      print('WIN\n${fmt(probs)}\nRATING\n${fmt(ratings)}\nOPR\n${fmt(opr)}'
          '\nEPA\n${fmt(epa)}\nPROJ\n${fmt(projected)}');
      return;
    }

    void same(Map<int, double> got, Map<int, double> want, String what) {
      expect(got.keys.toSet(), want.keys.toSet(), reason: what);
      for (final e in want.entries) {
        expect(got[e.key]!, closeTo(e.value, 1e-12),
            reason: '$what for ${e.key}');
      }
    }

    same(probs, _goldenWinProbability, 'P(red wins)');
    same(ratings, _goldenRating, 'effective rating');
    same(opr, _goldenOpr, 'OPR');
    same(epa, _goldenEpa, 'EPA');
    expect(projected, _goldenProjected, reason: 'projected ranks');
  });
}
