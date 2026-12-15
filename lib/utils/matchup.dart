import 'trueskill.dart';

/// Pure maths behind the Matchup page — no widgets, so it is unit-testable.
/// An alliance is the SUM of its members' ratings, exactly as the prediction
/// engine treats it; the win probability is [TrueSkill.winProbability].

enum MatchupVerdict { tossUp, favoured, strong }

class MatchupResult {
  /// P(red wins), 0–1.
  final double redWin;

  /// Whole-percent split; always sums to 100.
  final int redPct;
  int get bluePct => 100 - redPct;

  final MatchupVerdict verdict;

  /// The favoured side (`true` = red); meaningless for a toss-up.
  final bool redFavoured;

  const MatchupResult(this.redWin, this.redPct, this.verdict, this.redFavoured);
}

/// Win-probability band that counts as a coin flip, and the edge at which a
/// favourite is called strong.
const double kTossUpLow = 0.45, kTossUpHigh = 0.55, kStrongEdge = 0.75;

MatchupVerdict matchupVerdict(double redWin) {
  if (redWin >= kTossUpLow && redWin <= kTossUpHigh) return MatchupVerdict.tossUp;
  final edge = redWin > 0.5 ? redWin : 1 - redWin;
  return edge >= kStrongEdge ? MatchupVerdict.strong : MatchupVerdict.favoured;
}

/// Null unless each side has at least one team.
MatchupResult? predictMatchup(
  List<TrueSkillRating> red,
  List<TrueSkillRating> blue, {
  required double beta,
}) {
  if (red.isEmpty || blue.isEmpty) return null;
  final p = TrueSkill.winProbability(red, blue, beta: beta);
  return MatchupResult(
    p,
    (p * 100).round().clamp(0, 100),
    matchupVerdict(p),
    p >= 0.5,
  );
}

/// An alliance's combined rating: the sum of its members' conservative
/// (μ−3σ) scores.
double allianceRating(List<TrueSkillRating> side) =>
    side.fold(0.0, (sum, r) => sum + r.conservative);

/// Index of the member carrying the alliance (highest μ), or null when there
/// is no one to compare (fewer than two) or the members are level.
int? carrierIndex(List<TrueSkillRating> side) {
  if (side.length < 2) return null;
  var best = 0;
  var tied = false;
  for (var i = 1; i < side.length; i++) {
    if (side[i].mu > side[best].mu) {
      best = i;
      tied = false;
    } else if (side[i].mu == side[best].mu) {
      tied = true;
    }
  }
  return tied ? null : best;
}

/// "#166 of 7,038"
String formatRank(int rank, int total) {
  String group(int n) => n.toString().replaceAllMapped(
        RegExp(r'\B(?=(\d{3})+(?!\d))'),
        (_) => ',',
      );
  return total > 0 ? '#${group(rank)} of ${group(total)}' : '#${group(rank)}';
}
