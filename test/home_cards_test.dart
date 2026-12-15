import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Session;
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/team.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/auth_provider.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/providers/desktop_providers.dart';
import 'package:vex_vortex/providers/home_providers.dart';
import 'package:vex_vortex/providers/settings_provider.dart';
import 'package:vex_vortex/services/api_key_rotator.dart';
import 'package:vex_vortex/services/data_sync_service.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/services/team_outlook_service.dart';
import 'package:vex_vortex/ui/screens/home_screen.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/dashboard_cards.dart';
import 'package:vex_vortex/utils/trueskill.dart';

VexEvent _event(int id) {
  final now = DateTime.now();
  return VexEvent(
    id: id,
    sku: 'RE-$id',
    name: 'Live Event $id',
    start: now.subtract(const Duration(hours: 1)),
    end: now.add(const Duration(hours: 5)),
    season: const IdInfo(id: 1, name: ''),
    program: const IdInfo(id: 1, name: ''),
    location: const Location(),
  );
}

Future<void> _pump(WidgetTester tester, List<LiveEventSummary> rows) async {
  await tester.binding.setSurfaceSize(const Size(360, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [liveEventsProvider.overrideWith((ref) async => rows)],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: LiveNowCard()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('Live now card', () {
    testWidgets('one line per live event, at most five, with a +N caption', (
      tester,
    ) async {
      await _pump(tester, [
        for (var i = 1; i <= 7; i++) LiveEventSummary(_event(i), 40, i),
        // Finished schedules are not live and no longer listed.
        LiveEventSummary(_event(99), 40, 40),
      ]);
      expect(tester.takeException(), isNull);
      expect(find.text('Live Event 1'), findsOneWidget);
      expect(find.text('Live Event 5'), findsOneWidget);
      expect(find.text('Live Event 6'), findsNothing);
      expect(find.text('Live Event 99'), findsNothing);
      expect(find.text('+2 MORE LIVE'), findsOneWidget);
      expect(find.text('1/40'), findsOneWidget);
      expect(find.text('ALSO ON TODAY'), findsNothing);
    });

    testWidgets('says so in one line when nothing is live', (tester) async {
      await _pump(tester, const []);
      expect(find.text('No matches being played right now.'), findsOneWidget);
    });
  });

  group('Home board', () {
    VexEvent upcoming(int id, int days) {
      final start = DateTime.now().add(Duration(days: days));
      return VexEvent(
        id: id,
        sku: 'RE-$id',
        name: 'Upcoming Event $id',
        start: start,
        end: start,
        season: const IdInfo(id: 1, name: ''),
        program: const IdInfo(id: 1, name: ''),
        location: const Location(),
      );
    }

    Future<void> pumpHome(
      WidgetTester tester,
      Size size, {
      required TeamOutlook? outlook,
      required SeasonRecord? record,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.binding.setSurfaceSize(size);
      tester.view.devicePixelRatio = 1;
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const team = Team(id: 7, number: '252A', teamName: 'Iron Hawks');
      final events = [for (var i = 1; i <= 6; i++) upcoming(i, i * 3)];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            supabaseServiceProvider.overrideWithValue(
              SupabaseService(enabled: false),
            ),
            authStateProvider.overrideWith(
              (ref) => Stream<Session?>.value(null),
            ),
            apiKeyRotatorProvider.overrideWithValue(ApiKeyRotator()),
            signedInProvider.overrideWithValue(false),
            settingsProvider.overrideWith(
              (ref) => SettingsNotifier(ref)..setTeamNumber('252A'),
            ),
            myTeamProvider.overrideWith((ref) async => const SyncResult(team)),
            myEventsProvider.overrideWith((ref) async => SyncResult(events)),
            myOutlookProvider.overrideWith((ref) async => outlook),
            mySeasonRecordProvider.overrideWith((ref) async => record),
            seasonEventsProvider.overrideWith((ref) async => events),
            liveEventsProvider.overrideWith(
              (ref) async => const <LiveEventSummary>[],
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(body: HomeScreen()),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    }

    testWidgets('three stats, three upcoming events, a link, no greeting', (
      tester,
    ) async {
      await pumpHome(
        tester,
        const Size(1210, 900),
        outlook: const TeamOutlook(
          rating: TrueSkillRating(mu: 30, sigma: 3),
          rank: 166,
          ratedTeams: 7038,
        ),
        record: const SeasonRecord(wins: 28, losses: 11, events: 3),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('TRUESKILL'), findsOneWidget);
      expect(find.text('RANK'), findsOneWidget);
      expect(find.text('RECORD'), findsOneWidget);
      expect(find.text('#166'), findsOneWidget);
      expect(find.text('OF 7,038'), findsOneWidget);
      expect(find.text('28-11-0'), findsOneWidget);
      for (final gone in ['PERCENTILE', 'FORM', 'WIN RATE', 'BEST FINISH']) {
        expect(find.text(gone), findsNothing);
      }
      // The first event is the focused one; the next three follow, then a
      // link to the rest.
      expect(find.text('Upcoming Event 2'), findsOneWidget);
      expect(find.text('Upcoming Event 4'), findsOneWidget);
      expect(find.text('Upcoming Event 5'), findsNothing);
      expect(find.text('ALL 6 EVENTS →'), findsOneWidget);
      expect(find.text('EARLIER THIS SEASON'), findsNothing);
    });

    testWidgets('no data says so in one line; fits a phone', (tester) async {
      await pumpHome(tester, const Size(390, 844), outlook: null, record: null);
      expect(tester.takeException(), isNull);
      expect(find.text('No rated matches yet this season.'), findsOneWidget);
      expect(find.text('TRUESKILL'), findsNothing);
    });
  });
}
