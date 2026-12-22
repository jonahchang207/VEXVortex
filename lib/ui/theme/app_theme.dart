import 'package:flutter/cupertino.dart'
    show CupertinoPageTransitionsBuilder, CupertinoThemeData;
import 'package:flutter/material.dart';

import '../widgets/machined_controls.dart';
import 'colors.dart';
import 'machined.dart';

/// Light/dark themes for the departure board. Scaffolds stay transparent —
/// every screen paints over the shared [DotMeshBackground], the moving waves.
abstract final class AppTheme {
  static ThemeData dark() => _base(Brightness.dark);

  /// Not reachable from the app any more — it ships dark-only (see main.dart).
  /// Kept because `test/contrast_test.dart` recomputes every colour pair in
  /// both appearances, so the daylight palette can't quietly rot.
  static ThemeData light() => _base(Brightness.light);

  static ThemeData _base(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final glass = isDark ? GlassPalette.dark : GlassPalette.light;

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: isDark
          ? VortexColors.brandPrimaryDark
          : VortexColors.brandPrimaryLight,
      // The dark theme's red is lifted for text, so anything filled with it
      // takes V5-black ink; the light theme's deep red takes white. Filled
      // buttons use VEX red itself with white (filledButtonTheme).
      onPrimary: isDark ? VortexColors.inkPrimaryLight : VortexColors.white,
      secondary: VortexColors.brandSecondary,
      // White on signal green is ~3.5:1; flap-black ink clears it.
      onSecondary: VortexColors.inkPrimaryLight,
      error: VortexColors.alertRed,
      onError: VortexColors.white,
      surface: isDark
          ? VortexColors.backgroundDark
          : VortexColors.backgroundLight,
      onSurface: glass.textPrimary,
      surfaceContainerHighest: glass.fillStrong,
      onSurfaceVariant: glass.textSecondary,
      outline: glass.border,
    );

    // Two faces, one family: Barlow Condensed is the board's voice (titles,
    // labels, codes, every number), Barlow carries running text. Tabular
    // figures on the condensed face so columns of numbers line up.
    const tnum = [FontFeature.tabularFigures()];
    TextStyle cond(double size, FontWeight w, {double ls = 0.4}) => TextStyle(
        fontFamily: 'BarlowCondensed',
        fontSize: size,
        fontWeight: w,
        letterSpacing: ls,
        height: 1.15,
        fontFeatures: tnum);
    TextStyle body(double size, FontWeight w) => TextStyle(
        fontFamily: 'Barlow', fontSize: size, fontWeight: w, height: 1.4);
    final baseText = TextTheme(
      displayLarge: cond(56, FontWeight.w700, ls: 1.5),
      displayMedium: cond(44, FontWeight.w700, ls: 1.2),
      displaySmall: cond(36, FontWeight.w700, ls: 1.0),
      headlineLarge: cond(34, FontWeight.w700, ls: 1.0),
      headlineMedium: cond(30, FontWeight.w700, ls: 0.8),
      headlineSmall: cond(24, FontWeight.w700, ls: 0.6),
      titleLarge: cond(22, FontWeight.w700, ls: 0.4),
      titleMedium: cond(18, FontWeight.w600, ls: 0.3),
      titleSmall: cond(16, FontWeight.w600, ls: 0.3),
      bodyLarge: body(16, FontWeight.w400),
      bodyMedium: body(14, FontWeight.w400),
      bodySmall: body(12.5, FontWeight.w400),
      labelLarge: cond(15, FontWeight.w600, ls: 1.0),
      labelMedium: cond(13, FontWeight.w600, ls: 1.0),
      labelSmall: cond(12, FontWeight.w600, ls: 1.2),
    ).apply(
      bodyColor: glass.textPrimary,
      displayColor: glass.textPrimary,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: 'Barlow',
      colorScheme: colorScheme,
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: Colors.transparent,
      splashFactory: NoSplash.splashFactory,
      // Native-feeling slide-with-parallax pushes everywhere.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      textTheme: baseText.copyWith(
        labelSmall: baseText.labelSmall?.copyWith(color: glass.textSecondary),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        foregroundColor: glass.textPrimary,
        titleTextStyle: baseText.headlineSmall,
      ),
      dividerTheme: DividerThemeData(color: glass.border, thickness: 1),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.hovered) || s.contains(WidgetState.dragged)
                ? 8
                : 5),
        radius: const Radius.circular(2),
        thumbColor: WidgetStatePropertyAll(
            glass.textSecondary.withValues(alpha: 0.35)),
        crossAxisMargin: 3,
        mainAxisMargin: 6,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 350),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: VortexColors.flap,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: VortexColors.hairlineDark),
        ),
        textStyle: baseText.labelMedium?.copyWith(color: VortexColors.flapInk),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colorScheme.primary,
        selectionColor: colorScheme.primary.withValues(alpha: 0.32),
        selectionHandleColor: colorScheme.primary,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(VortexColors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.primary
              : glass.fillStrong,
        ),
        trackOutlineColor: WidgetStatePropertyAll(glass.border),
      ),
      // Board buttons: machined keys that press down. Filled = VEX red
      // enamel with white ink, like the VEX logo; outlined = a graphite key.
      filledButtonTheme: FilledButtonThemeData(
        style: machinedKey(
          fill: VortexColors.vexRed,
          edge: BoardLight.fall(VortexColors.vexRed, .18),
          ink: VortexColors.white,
          disabledInk: glass.textPrimary,
          enamel: true,
        ).copyWith(
          padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 22, vertical: 14)),
          textStyle: WidgetStatePropertyAll(
              baseText.labelLarge?.copyWith(letterSpacing: 1.4)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: machinedKey(
          fill: glass.fillStrong,
          edge: glass.border,
          ink: glass.textPrimary,
        ).copyWith(
          textStyle: WidgetStatePropertyAll(
              baseText.labelLarge?.copyWith(letterSpacing: 1.4)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
          textStyle: baseText.labelLarge?.copyWith(letterSpacing: 1.2),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        // A shade below the panel, so a field reads as milled into it.
        fillColor: BoardLight.fall(glass.fill, isDark ? .25 : .04),
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: glass.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: glass.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
        hintStyle: baseText.bodyMedium?.copyWith(color: glass.textSecondary),
      ),
      // Phone: the board's own tab bar. Flap black, no pill; the selected
      // tab lights VEX red (icon and label).
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isDark ? VortexColors.flap : glass.fill,
        surfaceTintColor: Colors.transparent,
        indicatorColor: Colors.transparent,
        height: 64,
        labelTextStyle: WidgetStateProperty.resolveWith((s) =>
            baseText.labelSmall?.copyWith(
                color: s.contains(WidgetState.selected)
                    ? colorScheme.primary
                    : glass.textSecondary)),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
            size: 24,
            color: s.contains(WidgetState.selected)
                ? colorScheme.primary
                : glass.textSecondary)),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(3)),
        ),
        side: BorderSide(color: glass.textSecondary, width: 1),
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.primary
              : Colors.transparent,
        ),
        checkColor: WidgetStatePropertyAll(colorScheme.onPrimary),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected)
                ? colorScheme.primary
                : glass.textSecondary),
      ),
      progressIndicatorTheme:
          ProgressIndicatorThemeData(color: colorScheme.primary),
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: brightness,
        primaryColor: colorScheme.primary,
      ),
    );
  }
}
