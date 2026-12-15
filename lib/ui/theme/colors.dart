import 'package:flutter/material.dart';

/// VEX Vortex palette — "V5": the colours of a VEX V5 robot on its field,
/// still laid out as a split-flap board. Graphite and aluminium neutrals
/// are the structure (V5 black, graphite panels, aluminium ink); VEX red —
/// Pantone 1795 C, the brand's red — marks what is selected, active or the
/// primary action; signal green marks what is live: a match on the field,
/// an event in session. Red and blue are also the alliances, but only as
/// alliance rules, bars and tints on match data: brand red never marks a
/// match. No purple.
///
/// Every value here is contrast-checked. The numbers come from
/// `test/contrast_test.dart`, which recomputes them on every run — if you
/// change a colour and the test fails, the colour is wrong, not the test.
abstract final class VortexColors {
  // --- Light appearance: the field in daylight. ---
  static const backgroundLight = Color(0xFFE8EAED); // field-tile grey
  static const cardLight = Color(0xFFFAFAFA); // white panel
  // VEX red deepened to text grade on a white panel.
  static const brandPrimaryLight = Color(0xFFB0141F);
  static const inkPrimaryLight = Color(0xFF111317); // V5 black
  static const inkSecondaryLight = Color(0xFF4A515B); // steel mid
  static const hairlineLight = Color(0xFFC9CDD3); // panel rule
  static const cardShadowLight = Color(0x14000000);

  // --- Dark appearance: the robot. ---
  static const backgroundDark = Color(0xFF0C0D0F); // V5 black
  static const cardDark = Color(0xFF18191C); // graphite
  // VEX red lifted to text grade on graphite (5.1:1 on a panel, 4.6:1 on a
  // raised one).
  static const brandPrimaryDark = Color(0xFFEF555C);
  static const inkPrimaryDark = Color(0xFFF5F6F7); // white
  static const inkSecondaryDark = Color(0xFFA8AEB7); // aluminium
  static const hairlineDark = Color(0xFF2E3238); // frame rule
  static const cardShadowDark = Color(0x66000000);

  /// VEX red itself (Pantone 1795 C), fill grade: filled buttons, with
  /// white ink (5.2:1), the way the VEX logo sits white on red.
  static const vexRed = Color(0xFFD22630);

  // Overlay lift (DESIGN.md): the one true elevation, for things that float
  // over content — the search results panel, the board over the Home map.
  static const overlayShadowDark = Color(0x73000000);
  static const overlayShadowLight = Color(0x29000000);

  // --- Shared hues (theme-independent). ---
  static const brandSecondary = Color(0xFF3E9B5F); // signal green: on time
  static const alertRed = Color(0xFFC9443B); // field red — alliance red
  static const infoBlue = Color(0xFF3E78D6); // alliance blue
  static const warmOrange = Color(0xFFD48A1B); // caution amber: stale data

  // Plain neutrals.
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);

  /// The flap: every split-flap cell is this black with letter-white ink,
  /// in both appearances (a board in daylight still has black flaps).
  static const flap = Color(0xFF0B0B0D);
  static const flapInk = Color(0xFFF5F6F7);
  static const flapSplit = Color(0xFF2A2D33); // the hinge: a lit hairline

  // Legacy member names kept so every call site keeps compiling.
  static const graphite = cardDark; // dark dropdown/menu surface
  static const paper = cardLight; // light dropdown/menu surface
  static const silver = inkSecondaryDark;
  static const emerald = brandSecondary;
  static const rose = alertRed;

  /// The lamp: live / on field / in session. Signal green.
  static const live = Color(0xFF34C26B);

  /// Selected / active, where no theme is at hand (the map's painter): the
  /// dark theme's brand red.
  static const selected = brandPrimaryDark;

  // Status.
  static const stale = warmOrange;
  static const offline = alertRed;

  // Alliances.
  static const allianceRed = alertRed;
  static const allianceBlue = infoBlue;

  /// Event levels are plain steel plates: red means selected and green means
  /// live, so no level is hue-coded.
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
    fillStrong: Color(0xFF212328),
    border: VortexColors.hairlineDark,
    shadow: VortexColors.cardShadowDark,
    dotMesh: Color(0xFF5A5E64), // steel mid — the water under the board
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
