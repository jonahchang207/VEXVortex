import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/theme/colors.dart';
import 'package:vex_vortex/ui/widgets/common.dart';

/// WCAG guard for the earthy palette.
///
/// Session 16 shipped three invisible-text defects (a 2.17:1 banner, a 3.05:1
/// nav label, a 1.02:1 chip) that a human reviewer caught only by accident,
/// and the follow-up fix mis-measured two more by compositing against the
/// wrong surface. This computes the ratios instead of trusting anyone's eye,
/// against the real `VortexColors` values and the real `onTint` helper — so
/// changing a colour without rechecking it fails the build.

double _channel(double v) =>
    v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

/// WCAG 2.1 contrast ratio. Both colours must be opaque — composite any
/// translucent fill onto its backdrop with [_over] first.
double contrast(Color fg, Color bg) {
  final a = _luminance(fg), b = _luminance(bg);
  return (max(a, b) + 0.05) / (min(a, b) + 0.05);
}

/// [fg] at [alpha] composited over opaque [bg] — what the eye actually sees
/// for a tinted chip or wash.
Color _over(Color fg, double alpha, Color bg) =>
    Color.alphaBlend(fg.withValues(alpha: alpha), bg);

/// Text floor (WCAG AA, normal-size text).
const _text = 4.5;

/// Non-text floor (WCAG AA, icons and other graphical objects).
const _graphical = 3.0;

void expectContrast(String what, Color fg, Color bg, double floor) {
  final ratio = contrast(fg, bg);
  expect(
    ratio,
    greaterThanOrEqualTo(floor),
    reason: '$what is ${ratio.toStringAsFixed(2)}:1, below the '
        '${floor.toStringAsFixed(1)}:1 floor',
  );
}

/// Every colour a [GlassChip] / [IconChip] can be tinted with.
const _semantics = <String, Color>{
  'sage': VortexColors.brandSecondary,
  'rust': VortexColors.alertRed,
  'denim': VortexColors.infoBlue,
  'ochre': VortexColors.warmOrange,
  'live': VortexColors.live,
};

void main() {
  for (final brightness in Brightness.values) {
    final isDark = brightness == Brightness.dark;
    final label = isDark ? 'dark' : 'light';
    final glass = isDark ? GlassPalette.dark : GlassPalette.light;
    final page = isDark
        ? VortexColors.backgroundDark
        : VortexColors.backgroundLight;
    final scheme = (isDark ? AppTheme.dark() : AppTheme.light()).colorScheme;

    group('$label appearance', () {
      test('ink reads on both the page and the card', () {
        for (final (surfaceName, surface) in [
          ('page', page),
          ('card', glass.fill),
          ('emphasised card', glass.fillStrong),
        ]) {
          expectContrast(
              '$label primary ink on $surfaceName', glass.textPrimary, surface, _text);
          expectContrast('$label secondary ink on $surfaceName',
              glass.textSecondary, surface, _text);
        }
      });

      test('filled buttons: onPrimary reads on primary', () {
        expectContrast('$label onPrimary on primary', scheme.onPrimary,
            scheme.primary, _text);
        expectContrast('$label onSecondary on secondary', scheme.onSecondary,
            scheme.secondary, _text);
        expectContrast(
            '$label onError on error', scheme.onError, scheme.error, _text);
      });

      testWidgets('tinted chips: onTint reads on its own 15% wash',
          (tester) async {
        await _withContext(tester, brightness, (context) {
          for (final entry in {..._semantics, 'primary': scheme.primary}.entries) {
            final ink = VortexColors.onTint(context, entry.value);
            // A chip sits either directly on the page or inside a card, and
            // the wash is only 15% — measuring against the wrong one of
            // those two is exactly how the last round of fixes went wrong.
            for (final (surfaceName, surface) in [
              ('page', page),
              ('card', glass.fill),
            ]) {
              expectContrast('$label ${entry.key} chip on $surfaceName', ink,
                  _over(entry.value, 0.15, surface), _text);
            }
          }
        });
      });

      testWidgets('GlassContainer 12% tint: stale banner reads',
          (tester) async {
        await _withContext(tester, brightness, (context) {
          final ink = VortexColors.onTint(context, VortexColors.stale);
          expectContrast('$label stale banner', ink,
              _over(VortexColors.stale, 0.12, glass.fill), _text);
        });
      });

      testWidgets('live tournament banner: 16% wash over the page',
          (tester) async {
        await _withContext(tester, brightness, (context) {
          final ink = VortexColors.onTint(context, VortexColors.live);
          expectContrast('$label live banner', ink,
              _over(VortexColors.live, 0.16, page), _text);
        });
      });

      testWidgets('bottom nav: active label on its 15% primary pill',
          (tester) async {
        await _withContext(tester, brightness, (context) {
          final ink = VortexColors.onTint(context, scheme.primary);
          expectContrast('$label active nav label', ink,
              _over(scheme.primary, 0.15, glass.fill), _text);
          expectContrast('$label inactive nav icon', glass.textSecondary,
              glass.fill, _graphical);
        });
      });

      testWidgets('stat boards: sort lamp, lit values, own-team row, gauges',
          (tester) async {
        await _withContext(tester, brightness, (context) {
          // The team's own row keeps a 6% red wash over the panel.
          final ownRow = _over(scheme.primary, 0.06, glass.fill);
          for (final (surfaceName, surface) in [
            ('card', glass.fill),
            ('emphasised card', glass.fillStrong),
            ('own-team row', ownRow),
          ]) {
            // Active sort header / phone sort label: the lamp's text grade.
            expectContrast('$label active sort label on $surfaceName',
                VortexColors.onTint(context, scheme.primary), surface, _text);
            // LIVE NOW / LIVE (lit values) in raw primary at title size.
            expectContrast('$label lit value on $surfaceName', scheme.primary,
                surface, _text);
            expectContrast('$label row ink on $surfaceName', glass.textPrimary,
                surface, _text);
            expectContrast('$label row secondary ink on $surfaceName',
                glass.textSecondary, surface, _text);
          }
          // Flat steel gauges: the fill must read against the frame-rule
          // track it grows along.
          expectContrast('$label steel gauge on its track',
              glass.textSecondary, glass.border, _graphical);
          expectContrast('$label strong gauge on its track', glass.textPrimary,
              glass.border, _graphical);
        });
      });

      test('IconChip: its glyph reads on every solid tint', () {
        for (final entry in {
          ..._semantics,
          'primary': scheme.primary,
        }.entries) {
          expectContrast('IconChip glyph on ${entry.key}',
              IconChip.glyphOn(entry.value), entry.value, _graphical);
        }
      });

      test('event levels are plain steel plates (green means live)', () {
        // Green is the lamp (on field, live); red is selected. No event level is
        // hue-coded, so a level tag can never be mistaken for a live state.
        for (final level in [
          'World',
          'Signature',
          'National',
          'Regional',
          'State',
        ]) {
          expect(VortexColors.levelColor(level), isNull,
              reason: '$level is a plain steel plate');
        }
      });
    });
  }
}

/// Runs [body] with a real [BuildContext] under the given appearance, so the
/// production `VortexColors.onTint` branch is the one under test rather than
/// a copy of its arithmetic.
Future<void> _withContext(
  WidgetTester tester,
  Brightness brightness,
  void Function(BuildContext context) body,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
      home: Builder(builder: (context) {
        body(context);
        return const SizedBox.shrink();
      }),
    ),
  );
}
