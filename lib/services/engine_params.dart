import 'dart:math' as math;

/// Learned rating parameters. Defaults come from the two-season trainer
/// (tuned on High Stakes 2024-25, blind-validated at 73.2% on all of Push
/// Back 2025-26 vs 70.8% baseline); the on-device tuner refines them as the
/// app's own match corpus grows. Notable: interEventTau near σ₀ means VRC
/// form barely carries between events — teams rebuild robots.
///
/// Lives in its own file, free of any Flutter dependency, so the pure-Dart
/// command-line trainers can reach it without dragging in `shared_preferences`
/// (and with it `dart:ui`, which does not exist outside a Flutter engine).
class EngineParams {
  final double beta;
  final double tau;
  final double priorScale;
  final double interEventTau;

  const EngineParams({
    this.beta = 9.84,
    this.tau = 0.025,
    this.priorScale = 8.45,
    this.interEventTau = 5.87,
  });

  static const defaults = EngineParams();

  EngineParams mutate(math.Random rng, double heat) {
    double g() {
      double u;
      do {
        u = rng.nextDouble();
      } while (u <= 1e-12);
      return math.sqrt(-2 * math.log(u)) *
          math.cos(2 * math.pi * rng.nextDouble());
    }

    return EngineParams(
      beta: (beta + g() * 0.8 * heat).clamp(1.5, 10.0),
      tau: (tau + g() * 0.04 * heat).clamp(0.0, 0.5),
      priorScale: (priorScale + g() * 0.8 * heat).clamp(0.0, 10.0),
      interEventTau: (interEventTau + g() * 0.5 * heat).clamp(0.0, 6.0),
    );
  }

  @override
  String toString() => 'EngineParams(β=${beta.toStringAsFixed(2)}, '
      'τ=${tau.toStringAsFixed(3)}, prior=${priorScale.toStringAsFixed(2)}, '
      'interEvent=${interEventTau.toStringAsFixed(2)})';
}
