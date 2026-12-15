import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Session;
import 'package:vex_vortex/models/scout_note.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/auth_provider.dart';
import 'package:vex_vortex/providers/scouting_provider.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/ui/theme/app_theme.dart';
import 'package:vex_vortex/ui/widgets/scouting.dart';

ScoutNote _note(int team, {int? rating, List<String> tags = const [], String body = ''}) =>
    ScoutNote(
      id: '',
      teamId: team,
      teamNumber: '${team}A',
      rating: rating,
      tags: tags,
      body: body,
      updatedAt: DateTime.utc(2026, 12, 13),
    );

void main() {
  group('summary', () {
    test('averages only rated notes and ranks tags by use', () {
      final s = ScoutSummary.of([
        _note(1, rating: 5, tags: ['Fast drive', 'Consistent']),
        _note(1, rating: 3, tags: ['Fast drive']),
        _note(1, tags: ['Endgame', 'Consistent', 'Fast drive']),
      ])!;
      expect(s.notes, 3);
      expect(s.rating, 4);
      expect(s.topTags, ['Fast drive', 'Consistent', 'Endgame']);
    });

    test('no notes, no summary; no ratings, no mean', () {
      expect(ScoutSummary.of(const []), isNull);
      expect(ScoutSummary.of([_note(1, body: 'ok')])!.rating, isNull);
    });
  });

  test('a note survives local storage', () {
    final n = _note(7, rating: 4, tags: ['Strong auton'], body: 'Hangs every match')
        .copyWith(id: 'local-1', eventId: () => 65812);
    final back = ScoutNote.fromRow(n.toJson());
    expect(back.id, 'local-1');
    expect(back.isLocal, isTrue);
    expect(back.teamId, 7);
    expect(back.eventId, 65812);
    expect(back.rating, 4);
    expect(back.tags, ['Strong auton']);
    expect(back.body, 'Hangs every match');
    expect(back.updatedAt, DateTime.utc(2026, 12, 13));
  });

  test('a write sends the group and leaves id, author and timestamps to the server', () {
    final row = _note(7, rating: 2).toRow('g-1');
    expect(row['group_id'], 'g-1');
    expect(row.containsKey('id'), isFalse);
    expect(row.containsKey('author'), isFalse);
    expect(row['rating'], 2);
  });

  group('signed out: notes stay on the device', () {
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        supabaseServiceProvider.overrideWithValue(SupabaseService(enabled: false)),
        authStateProvider.overrideWith((ref) => Stream<Session?>.value(null)),
        signedInProvider.overrideWithValue(false),
      ]);
      addTearDown(container.dispose);
      // Let the session settle first: the notifier is rebuilt when it does.
      container.listen(scoutingProvider, (_, _) {});
      await container.read(authStateProvider.future);
      await Future<void>.delayed(Duration.zero);
    });

    test('save, edit and delete', () async {
      final notifier = container.read(scoutingProvider.notifier);
      expect(await notifier.save(_note(3, rating: 4, body: 'Quick')), isTrue);
      var notes = container.read(scoutingProvider).forTeam(3);
      expect(notes, hasLength(1));
      final saved = notes.single;
      expect(saved.isLocal, isTrue);
      expect(notifier.canEdit(saved), isTrue);
      expect(container.read(scoutingProvider).shared, isFalse);

      await notifier.save(saved.copyWith(body: 'Quick and consistent'));
      notes = container.read(scoutingProvider).forTeam(3);
      expect(notes.single.body, 'Quick and consistent');

      expect(await notifier.delete(notes.single), isTrue);
      expect(container.read(scoutingProvider).forTeam(3), isEmpty);
    });

    test('notes persist across a reload', () async {
      final notifier = container.read(scoutingProvider.notifier);
      await notifier.save(_note(9, rating: 5));
      await notifier.refresh();
      expect(container.read(scoutingProvider).summaryFor(9)?.rating, 5);
    });

    test('creating or joining a group needs a name or a code', () async {
      final notifier = container.read(scoutingProvider.notifier);
      expect(await notifier.create('  '), isNotNull);
      expect(await notifier.join(''), isNotNull);
    });
  });

  testWidgets('add a note from the panel, signed out', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        supabaseServiceProvider.overrideWithValue(SupabaseService(enabled: false)),
        authStateProvider.overrideWith((ref) => Stream<Session?>.value(null)),
        signedInProvider.overrideWithValue(false),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: ScoutNotesPanel(teamId: 5, teamNumber: '252A'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No notes on 252A yet. What did you see?'), findsOneWidget);

    await tester.tap(find.text('+ ADD NOTE'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('4'));
    await tester.tap(find.text('FAST DRIVE'));
    await tester.enterText(find.byType(TextField), 'Quick cycles');
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Quick cycles'), findsOneWidget);
    expect(find.text('1 NOTE · RATED 4.0 OF 5 · FAST DRIVE'), findsOneWidget);
  });
}
