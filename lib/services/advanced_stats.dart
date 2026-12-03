import 'dart:math';

import '../models/match.dart';

/// In-house implementations of the advanced analytics the RoboSTEM-style
/// stats providers expose (see docs/robostem_openapi.json): OPR / DPR /
/// CCWM, EPA, and alliance luck. All are published statistical methods —
/// computed here from raw match data, no external provider.
///
///  • OPR (offense): least-squares attribution of alliance scores to teams —
///    solve (AᵀA)x = Aᵀb where each alliance-match contributes a row.
///  • DPR (defense): same system solved against opponent scores; lower is
///    better defense.
///  • CCWM: calculated contribution to winning margin = OPR − DPR.
///  • EPA: Statbotics-style expected points added — every team carries an
///    expected score contribution, updated after each match by its share of
///    (actual − predicted) alliance score.
///  • Alliance luck: actual win points minus rating-expected win points.
class TeamAdvancedStats {
  final double opr;
  final double dpr;
  final double ccwm;
  final double epa;
  final int matches;

  const TeamAdvancedStats({
    this.opr = 0,
    this.dpr = 0,
    this.ccwm = 0,
    this.epa = 0,
    this.matches = 0,
  });
}

class AdvancedStats {
  final Map<int, TeamAdvancedStats> byTeam;
  const AdvancedStats(this.byTeam);

  TeamAdvancedStats of(int teamId) =>
      byTeam[teamId] ?? const TeamAdvancedStats();

  static AdvancedStats compute(List<VexMatch> matches) {
    final played = matches
        .where((m) =>
            // Quals only, the VEX convention for OPR/DPR/CCWM/EPA: elim
            // alliances are selected, not assigned, so including them biases
            // every coefficient toward whoever got picked.
            m.isQualification &&
            m.hasResult &&
            m.red != null &&
            m.blue != null &&
            m.red!.score != null &&
            m.blue!.score != null &&
            m.red!.teams.isNotEmpty &&
            m.blue!.teams.isNotEmpty)
        .toList()
      ..sort((a, b) {
        final at = a.started ?? a.scheduled;
        final bt = b.started ?? b.scheduled;
        if (at != null && bt != null) return at.compareTo(bt);
        return a.id.compareTo(b.id);
      });
    if (played.isEmpty) return const AdvancedStats({});

    // ---- Index teams ----
    final ids = <int>[];
    final index = <int, int>{};
    void register(int id) {
      index.putIfAbsent(id, () {
        ids.add(id);
        return ids.length - 1;
      });
    }

    for (final m in played) {
      for (final t in [...m.red!.teams, ...m.blue!.teams]) {
        register(t.team.id);
      }
    }
    final n = ids.length;

    // ---- OPR / DPR via normal equations with a small ridge term ----
    // M[i][j] = number of alliance-matches where i and j were teammates
    // (i==j → appearances); rhsO[i] = Σ own-alliance score, rhsD[i] = Σ
    // opponent score. Ridge keeps the system solvable when teams always
    // play together.
    final mMat = List.generate(n, (_) => Float64ListLike(n));
    final rhsO = List<double>.filled(n, 0);
    final rhsD = List<double>.filled(n, 0);
    final counts = List<int>.filled(n, 0);

    for (final m in played) {
      final redIdx = m.red!.teams.map((t) => index[t.team.id]!).toList();
      final blueIdx = m.blue!.teams.map((t) => index[t.team.id]!).toList();
      final rs = m.red!.score!.toDouble(), bs = m.blue!.score!.toDouble();
      void accumulate(List<int> team, double own, double opp) {
        for (final i in team) {
          for (final j in team) {
            mMat[i][j] += 1;
          }
          rhsO[i] += own;
          rhsD[i] += opp;
          counts[i] += 1;
        }
      }

      accumulate(redIdx, rs, bs);
      accumulate(blueIdx, bs, rs);
    }
    for (var i = 0; i < n; i++) {
      mMat[i][i] += 1e-3; // ridge
    }

    final opr = _solveCholesky(mMat, rhsO, n);
    final dpr = _solveCholesky(mMat, rhsD, n);

    // ---- EPA: chronological expected-points updates ----
    var totalScore = 0.0;
    for (final m in played) {
      totalScore += m.red!.score! + m.blue!.score!;
    }
    final meanAlliance = totalScore / (played.length * 2);
    final epa = List<double>.filled(n, 0);
    final epaMatches = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      epa[i] = meanAlliance / 2; // 2-team alliances share the mean
    }
    for (final m in played) {
      final redIdx = m.red!.teams.map((t) => index[t.team.id]!).toList();
      final blueIdx = m.blue!.teams.map((t) => index[t.team.id]!).toList();
      double predict(List<int> team) =>
          team.map((i) => epa[i]).reduce((a, b) => a + b) *
          (2 / team.length); // normalize odd alliance sizes
      final predRed = predict(redIdx);
      final predBlue = predict(blueIdx);
      void update(List<int> team, double actual, double pred) {
        // Early matches move EPA more; settles as evidence accumulates.
        for (final i in team) {
          final k = epaMatches[i] < 6 ? 0.5 : 0.3;
          epa[i] += k * (actual - pred) / team.length;
          epaMatches[i] += 1;
        }
      }

      update(redIdx, m.red!.score!.toDouble(), predRed);
      update(blueIdx, m.blue!.score!.toDouble(), predBlue);
    }

    return AdvancedStats({
      for (var i = 0; i < n; i++)
        ids[i]: TeamAdvancedStats(
          opr: opr[i],
          dpr: dpr[i],
          ccwm: opr[i] - dpr[i],
          epa: epa[i],
          matches: counts[i],
        ),
    });
  }

  /// Cholesky solve of the symmetric positive-definite normal equations.
  static List<double> _solveCholesky(
      List<Float64ListLike> a, List<double> b, int n) {
    final l = List.generate(n, (_) => Float64ListLike(n));
    for (var i = 0; i < n; i++) {
      for (var j = 0; j <= i; j++) {
        var sum = a[i][j];
        for (var k = 0; k < j; k++) {
          sum -= l[i][k] * l[j][k];
        }
        if (i == j) {
          l[i][j] = sqrt(max(sum, 1e-9));
        } else {
          l[i][j] = sum / l[j][j];
        }
      }
    }
    // Forward substitution Ly = b
    final y = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      var sum = b[i];
      for (var k = 0; k < i; k++) {
        sum -= l[i][k] * y[k];
      }
      y[i] = sum / l[i][i];
    }
    // Back substitution Lᵀx = y
    final x = List<double>.filled(n, 0);
    for (var i = n - 1; i >= 0; i--) {
      var sum = y[i];
      for (var k = i + 1; k < n; k++) {
        sum -= l[k][i] * x[k];
      }
      x[i] = sum / l[i][i];
    }
    return x;
  }
}

/// Minimal dense row (avoids importing dart:typed_data everywhere).
class Float64ListLike {
  final List<double> _d;
  Float64ListLike(int n) : _d = List<double>.filled(n, 0);
  double operator [](int i) => _d[i];
  void operator []=(int i, double v) => _d[i] = v;
}
