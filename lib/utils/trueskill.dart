import 'dart:math';

/// Microsoft TrueSkill™ (two-team form), in pure Dart.
///
/// The same Bayesian rating system vrc-data-analysis and its successor
/// scouting apps run server-side, computed locally instead: every rating is
/// a Gaussian belief (μ skill estimate, σ uncertainty) updated after each
/// match. Standard parameters: μ₀=25, σ₀=25/3, β=25/6, τ=25/300, 10% draw
/// probability. Alliance skill is the SUM of member ratings (TrueSkill
/// convention), and each game/season is rated independently — a new game
/// means a fresh board.
class TrueSkillRating {
  final double mu;
  final double sigma;

  const TrueSkillRating({this.mu = TrueSkill.mu0, this.sigma = TrueSkill.sigma0});

  /// The number VDA-style sites display: a conservative estimate the team is
  /// ~99% likely to exceed. Starts at 0 for a new team.
  double get conservative => mu - 3 * sigma;

  @override
  String toString() =>
      'TS(${mu.toStringAsFixed(1)} ± ${sigma.toStringAsFixed(1)})';
}

abstract final class TrueSkill {
  static const double mu0 = 25.0;
  static const double sigma0 = 25.0 / 3.0;
  static const double beta = 25.0 / 6.0;
  static const double tau = 25.0 / 300.0;
  static const double drawProbability = 0.10;

  // ---- Gaussian helpers ----------------------------------------------------

  static double _pdf(double x) => exp(-x * x / 2) / sqrt(2 * pi);

  /// Φ(x) via Abramowitz & Stegun 7.1.26 (|error| < 1.5e-7).
  static double cdf(double x) {
    final t = 1 / (1 + 0.2316419 * x.abs());
    final poly = t *
        (0.319381530 +
            t *
                (-0.356563782 +
                    t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
    final tail = _pdf(x.abs()) * poly;
    return x >= 0 ? 1 - tail : tail;
  }

  /// Φ⁻¹(p) via Acklam's rational approximation.
  static double inverseCdf(double p) {
    assert(p > 0 && p < 1);
    const a = [
      -3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
      1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00,
    ];
    const b = [
      -5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
      6.680131188771972e+01, -1.328068155288572e+01,
    ];
    const c = [
      -7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
      -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00,
    ];
    const d = [
      7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
      3.754408661907416e+00,
    ];
    const low = 0.02425, high = 1 - low;
    double q, r;
    if (p < low) {
      q = sqrt(-2 * log(p));
      return (((((c[0] * q + c[1]) * q + c[2]) * q + c[3]) * q + c[4]) * q +
              c[5]) /
          ((((d[0] * q + d[1]) * q + d[2]) * q + d[3]) * q + 1);
    }
    if (p > high) {
      q = sqrt(-2 * log(1 - p));
      return -(((((c[0] * q + c[1]) * q + c[2]) * q + c[3]) * q + c[4]) * q +
              c[5]) /
          ((((d[0] * q + d[1]) * q + d[2]) * q + d[3]) * q + 1);
    }
    q = p - 0.5;
    r = q * q;
    return (((((a[0] * r + a[1]) * r + a[2]) * r + a[3]) * r + a[4]) * r +
            a[5]) *
        q /
        (((((b[0] * r + b[1]) * r + b[2]) * r + b[3]) * r + b[4]) * r + 1);
  }

  // ---- Truncated-Gaussian moment corrections ---------------------------------

  static double _vWin(double t, double eps) {
    final denom = cdf(t - eps);
    if (denom < 1e-12) return -(t - eps); // deep-tail asymptote
    return _pdf(t - eps) / denom;
  }

  static double _wWin(double t, double eps) {
    final v = _vWin(t, eps);
    return v * (v + t - eps);
  }

  static double _vDraw(double t, double eps) {
    final denom = cdf(eps - t) - cdf(-eps - t);
    if (denom < 1e-12) return t < 0 ? -t : -t; // symmetric fallback
    return (_pdf(-eps - t) - _pdf(eps - t)) / denom;
  }

  static double _wDraw(double t, double eps) {
    final denom = cdf(eps - t) - cdf(-eps - t);
    if (denom < 1e-12) return 1;
    final v = _vDraw(t, eps);
    return v * v +
        ((eps - t) * _pdf(eps - t) + (eps + t) * _pdf(eps + t)) / denom;
  }

  // ---- Public API ------------------------------------------------------------

  /// Rate one two-alliance match. [winners] beat [losers], unless [draw].
  /// Returns (updated winners, updated losers) in the same member order.
  /// [beta]/[tau] default to the standard constants but are injectable so
  /// the self-tuner can apply learned values.
  static (List<TrueSkillRating>, List<TrueSkillRating>) rateTwoTeams(
    List<TrueSkillRating> winners,
    List<TrueSkillRating> losers, {
    bool draw = false,
    double beta = TrueSkill.beta,
    double tau = TrueSkill.tau,
  }) {
    if (winners.isEmpty || losers.isEmpty) return (winners, losers);

    // Dynamics: skills drift between matches, so uncertainty grows a touch.
    double dynVar(TrueSkillRating r) => r.sigma * r.sigma + tau * tau;

    final n = winners.length + losers.length;
    final varSum = [...winners, ...losers].map(dynVar).reduce((a, b) => a + b);
    final c2 = varSum + n * beta * beta;
    final c = sqrt(c2);

    final muW = winners.map((r) => r.mu).reduce((a, b) => a + b);
    final muL = losers.map((r) => r.mu).reduce((a, b) => a + b);

    final epsilon =
        inverseCdf((drawProbability + 1) / 2) * sqrt(n.toDouble()) * beta;
    final t = (muW - muL) / c;
    final e = epsilon / c;

    final v = draw ? _vDraw(t, e) : _vWin(t, e);
    final w = (draw ? _wDraw(t, e) : _wWin(t, e)).clamp(0.0, 0.9999);

    List<TrueSkillRating> update(List<TrueSkillRating> team, double sign) => [
          for (final r in team)
            () {
              final variance = dynVar(r);
              final mu = r.mu + sign * (variance / c) * v;
              final s2 = variance * (1 - (variance / c2) * w);
              return TrueSkillRating(mu: mu, sigma: sqrt(max(s2, 1e-6)));
            }(),
        ];

    return (update(winners, 1), update(losers, -1));
  }

  /// P(team A beats team B) — Φ of the summed-skill gap over total spread.
  static double winProbability(
    List<TrueSkillRating> a,
    List<TrueSkillRating> b, {
    double beta = TrueSkill.beta,
  }) {
    if (a.isEmpty || b.isEmpty) return 0.5;
    final muA = a.map((r) => r.mu).reduce((x, y) => x + y);
    final muB = b.map((r) => r.mu).reduce((x, y) => x + y);
    final n = a.length + b.length;
    final varSum = [...a, ...b]
        .map((r) => r.sigma * r.sigma)
        .reduce((x, y) => x + y);
    final denom = sqrt(n * beta * beta + varSum);
    return cdf((muA - muB) / denom);
  }
}
