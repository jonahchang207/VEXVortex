import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/services/engine_params.dart';
import 'package:vex_vortex/utils/matchup.dart';
import 'package:vex_vortex/utils/trueskill.dart';

TrueSkillRating _r(double mu, [double sigma = 3]) =>
    TrueSkillRating(mu: mu, sigma: sigma);

void main() {
  final beta = EngineParams.defaults.beta;

  test('identical alliances are a toss-up at 50%', () {
    final m = predictMatchup([_r(30), _r(25)], [_r(30), _r(25)], beta: beta)!;
    expect(m.redPct, 50);
    expect(m.bluePct, 50);
    expect(m.verdict, MatchupVerdict.tossUp);
  });

  test('matches the prediction engine win probability', () {
    final red = [_r(35), _r(28)], blue = [_r(25), _r(22)];
    final m = predictMatchup(red, blue, beta: beta)!;
    expect(m.redWin, TrueSkill.winProbability(red, blue, beta: beta));
    expect(m.redFavoured, isTrue);
    expect(predictMatchup(blue, red, beta: beta)!.redWin,
        closeTo(1 - m.redWin, 1e-9));
  });

  test('verdict thresholds', () {
    expect(matchupVerdict(0.45), MatchupVerdict.tossUp);
    expect(matchupVerdict(0.55), MatchupVerdict.tossUp);
    expect(matchupVerdict(0.56), MatchupVerdict.favoured);
    expect(matchupVerdict(0.30), MatchupVerdict.favoured);
    expect(matchupVerdict(0.75), MatchupVerdict.strong);
    expect(matchupVerdict(0.25), MatchupVerdict.strong);
    expect(matchupVerdict(0.74), MatchupVerdict.favoured);
  });

  test('needs at least one team per side', () {
    expect(predictMatchup([], [_r(25)], beta: beta), isNull);
    expect(predictMatchup([_r(25)], [], beta: beta), isNull);
    expect(predictMatchup([_r(25)], [_r(25)], beta: beta), isNotNull);
  });

  test('a lone team per side still predicts, and percentages sum to 100', () {
    final m = predictMatchup([_r(40, 1)], [_r(10, 1)], beta: beta)!;
    expect(m.redPct + m.bluePct, 100);
    expect(m.redPct, greaterThan(90));
    expect(m.verdict, MatchupVerdict.strong);
  });

  test('alliance rating sums conservative scores; carrier is highest mu', () {
    final side = [_r(30, 2), _r(20, 4)];
    expect(allianceRating(side), closeTo((30 - 6) + (20 - 12), 1e-9));
    expect(carrierIndex(side), 0);
    expect(carrierIndex([side[1], side[0]]), 1);
    expect(carrierIndex([_r(25)]), isNull);
    expect(carrierIndex([_r(25), _r(25)]), isNull);
  });

  test('rank formatting', () {
    expect(formatRank(166, 7038), '#166 of 7,038');
    expect(formatRank(1, 12), '#1 of 12');
    expect(formatRank(5, 0), '#5');
  });
}
