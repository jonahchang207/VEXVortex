import 'package:flutter/material.dart';

/// VEX Vortex palette — "departure board": the competition read like a
/// concourse split-flap board. Dark is the board itself (flap black, steel
/// frame, letter white); light is the same board in daylight (pale steel,
/// black ink). Amber is the lamp: it means on field / live / selected and
/// nothing else. Red and blue are the VEX alliances. No purple.
///
/// Every value here is contrast-checked. The numbers come from
/// `test/contrast_test.dart`, which recomputes them on every run — if you
/// change a colour and the test fails, the colour is wrong, not the test.
abstract final class VortexColors {
  // --- Light appearance: the board in daylight. ---
  static const backgroundLight = Color(0xFFE4E6E9); // pale steel
  static const cardLight = Color(0xFFF7F7F5); // enamel panel
  // Amber can't be text on a light panel; this is the lamp's burnt edge.
  static const brandPrimaryLight = Color(0xFF8A5600);
  static const inkPrimaryLight = Color(0xFF15171A); // flap black
  static const inkSecondaryLight = Color(0xFF4B515B); // steel mid
  static const hairlineLight = Color(0xFFC6CAD0); // panel rule
  static const cardShadowLight = Color(0x14000000);

  // --- Dark appearance: the board. ---
  static const backgroundDark = Color(0xFF0E0F11); // flap black
  static const cardDark = Color(0xFF1B1D21); // steel frame
  static const brandPrimaryDark = Color(0xFFF0A92B); // amber lamp
  static const inkPrimaryDark = Color(0xFFF4F2EC); // letter white
  static const inkSecondaryDark = Color(0xFFA3A8B2); // steel light
  static const hairlineDark = Color(0xFF2F3238); // frame rule
  static const cardShadowDark = Color(0x66000000);

  // Overlay lift (DESIGN.md): the one true elevation, for things that float
  // over content — the search results panel, the board over the Home map.
  static const overlayShadowDark = Color(0x73000000);
  static const overlayShadowLight = Color(0x29000000);

  // --- Shared hues (theme-independent). ---
  static const brandSecondary = Color(0xFF3E9B5F); // signal green: on time
  static const alertRed = Color(0xFFC9443B); // cancel red — alliance red
  static const infoBlue = Color(0xFF3E78D6); // alliance blue
  static const warmOrange = Color(0xFFD48A1B); // amber, fill grade

  // Plain neutrals.
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);

  /// The flap: every split-flap cell is this black with letter-white ink,
  /// in both appearances (a board in daylight still has black flaps).
  static const flap = Color(0xFF0B0B0D);
  static const flapInk = Color(0xFFF4F2EC);
  static const flapSplit = Color(0xFF2A2D33); // the hinge: a lit hairline

  // Legacy member names kept so every call site keeps compiling.
  static const graphite = cardDark; // dark dropdown/menu surface
  static const paper = cardLight; // light dropdown/menu surface
  static const silver = inkSecondaryDark;
  static const emerald = brandSecondary;
  static const rose = alertRed;

  /// The lamp: live / on field / in session.
  static const live = Color(0xFFF0A92B);

  // Status.
  static const stale = warmOrange;
  static const offline = alertRed;

  // Alliances.
  static const allianceRed = alertRed;
  static const allianceBlue = infoBlue;

  /// Event levels are plain steel plates: amber means on field / live /
  /// selected and nothing else, so no level is hue-coded.
  static Color? levelColor(String? level) => null;

  /// A semantic colour darkened (light) or lightened (dark) enough to serve
  /// as TEXT on a tinted wash of itself. The raw semantic colours are
  /// fill-grade, not text-grade.
  static Color onTint(BuildContext context, Color color) =>
      Theme.of(context).brightness == Brightness.dark
          ? Color.lerp(color, Colors.white, 0.28)!
          : Color.lerp(color, Colors.black, 0.5)!;
}

/// Theme-dependent surface parameters resolved once per build. Panels are
/// opaque — the water lives in the backdrop, never in the panels.
class GlassPalette {
  final Color fill; // panel surface
  final Color fillStrong; // a half-step lighter panel (headers, selected)
  final Color border; // frame rule
  final Color shadow; // panel shadow colour
  final Color dotMesh; // wave-band colour for the backdrop
  final Color textPrimary; // ink primary
  final Color textSecondary; // ink secondary

  const GlassPalette({
    required this.fill,
    required this.fillStrong,
    required this.border,
    required this.shadow,
    required this.dotMesh,
    required this.textPrimary,
    required this.textSecondary,
  });

  static const dark = GlassPalette(
    fill: VortexColors.cardDark,
    fillStrong: Color(0xFF23262B),
    border: VortexColors.hairlineDark,
    shadow: VortexColors.cardShadowDark,
    dotMesh: Color(0xFF5B5E63), // steel mid — the water under the board
    textPrimary: VortexColors.inkPrimaryDark,
    textSecondary: VortexColors.inkSecondaryDark,
  );

  static const light = GlassPalette(
    fill: VortexColors.cardLight,
    fillStrong: Color(0xFFFFFFFF),
    border: VortexColors.hairlineLight,
    shadow: VortexColors.cardShadowLight,
    dotMesh: Color(0xFF7D838C), // steel — the water in daylight
    textPrimary: VortexColors.inkPrimaryLight,
    textSecondary: VortexColors.inkSecondaryLight,
  );

  static GlassPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}
