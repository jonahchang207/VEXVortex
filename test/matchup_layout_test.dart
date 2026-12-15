import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vex_vortex/models/season.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/services/vex_api_service.dart';
import 'package:vex_vortex/ui/screens/matchup_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/utils/trueskill.dart';

/// The Matchup page at a 320 px phone and a 1440 px desktop window, empty and
/// with four teams (one of them unrated). An overflow anywhere fails.

class _FakeApi extends VexApiService {
  _FakeApi() : super(ApiKeyRotator());

  @override
  Future<Team?> getTeamByNumber(String number, {int? programId}) async =>
      number.startsWith('9') && number != '90210'
          ? null
          : Team(
              id: number == '90210' ? 10 : number.hashCode & 0xffff | 1,
              number: number,
              teamName: 'An Unreasonably Long Robotics Team Name For $number',
            );
}

class _FakeSupabase extends SupabaseService {
  _FakeSupabase() : super(enabled: false);

  @override
  Future<(TrueSkillRating?, int, int?, int)> getTeamSeasonRating(
      int seasonId, int teamId) async {
    // Team id 10 is unrated this season.
    if (teamId == 10) return (null, 0, null, 0);
    return (
      TrueSkillRating(mu: 20.0 + teamId % 17, sigma: 3.5),
      12,
      166,
      7038,
    );
  }
}

Future<void> _pump(WidgetTester tester, double width, Widget screen) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      supabaseEnabledProvider.overrideWithValue(false),
      sharedPreferencesProvider.overrideWithValue(prefs),
      vexApiProvider.overrideWithValue(_FakeApi()),
      supabaseServiceProvider.overrideWithValue(_FakeSupabase()),
      activeSeasonProvider
          .overrideWith((ref) async => const Season(id: 205, name: 'Override')),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: screen,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  for (final width in [320.0, 1440.0]) {
    testWidgets('empty matchup page fits at ${width.toInt()} px',
        (tester) async {
      await _pump(tester, width, const MatchupScreen());
      expect(find.textContaining('Add at least one team'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('four-team matchup page fits at ${width.toInt()} px',
        (tester) async {
      await _pump(
        tester,
        width,
        const MatchupScreen(red: ['1698V', '252A'], blue: ['90210', '4444X']),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('%'), findsWidgets);
      expect(find.text('NO RESULTS THIS SEASON'), findsWidgets);
      await tester.fling(
          find.byType(Scrollable).last, const Offset(0, -2000), 2000);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an unknown team number shows an inline error', (tester) async {
    await _pump(tester, 390, const MatchupScreen(red: ['9999Z']));
    expect(find.text('No team 9999Z'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
