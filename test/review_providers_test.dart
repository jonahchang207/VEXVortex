import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/season.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/data_providers.dart';
import 'package:vex_vortex/providers/leaderboard_providers.dart';
import 'package:vex_vortex/services/data_sync_service.dart';
import 'package:vex_vortex/services/hybrid_vex_api_service.dart';
import 'package:vex_vortex/services/supabase_service.dart';
import 'package:vex_vortex/services/vex_api_service.dart';

Season season(int id, {int? years, DateTime? start}) =>
    Season(id: id, name: 'S$id', yearsStart: years, start: start);

VexEvent event(int id, DateTime? start, {String? level}) => VexEvent(
  id: id,
  sku: 'RE-$id',
  name: 'Event $id',
  start: start,
  end: start,
  season: const IdInfo(id: 1, name: ''),
  program: const IdInfo(id: 1, name: ''),
  location: const Location(),
  level: level,
);

/// A data source whose season calls answer from fixtures, or fail.
class _FakeApi extends Fake implements VexApiService {
  List<Season> seasons = const [];
  List<Season> active;
  Object? failure;

  _FakeApi({this.active = const [], this.failure});

  @override
  Future<List<Season>> getSeasons({int? programId, int? teamId}) async {
    if (failure != null) throw failure!;
    return seasons;
  }

  /// Season events always fail, to prove the Signature rail reports it.
  @override
  Future<List<VexEvent>> getSeasonEvents(
    int seasonId, {
    String? level,
    int? maxPages,
  }) async => throw Exception('events down');

  @override
  Future<List<Season>> getActiveSeasons({int? programId}) async {
    if (failure != null) throw failure!;
    return active;
  }
}

ProviderContainer containerFor(VexApiService api) {
  final c = ProviderContainer(
    overrides: [
      vexApiProvider.overrideWithValue(api),
      // No Supabase: the cache fallback reads as "nothing cached".
      dataSyncProvider.overrideWithValue(
        DataSyncService(SupabaseService(enabled: false)),
      ),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('season ordering', () {
    test('newest year first, falling back to start year then id', () {
      final sorted = newestSeasonFirst([
        season(190, years: 2024),
        season(197, years: 2025),
        season(5), // undated: last
        season(204, start: DateTime(2026, 5)), // year from start
        season(200, years: 2024), // same year as 190: higher id first
      ]);
      expect(sorted.map((s) => s.id), [204, 197, 200, 190, 5]);
    });

    test('activeSeasonProvider picks the newest of several actives', () async {
      final c = containerFor(
        _FakeApi(
          active: [
            season(190, years: 2024),
            season(204, years: 2026),
            season(197, years: 2025),
          ],
        ),
      );
      expect((await c.read(activeSeasonProvider.future))?.id, 204);
    });

    test(
      'activeSeasonProvider is null (not an error) with no active season',
      () async {
        final c = containerFor(_FakeApi());
        expect(await c.read(activeSeasonProvider.future), isNull);
      },
    );
  });

  group('failures surface instead of reading as "nothing found"', () {
    test('seasonsProvider and activeSeasonProvider are AsyncError', () async {
      final c = containerFor(_FakeApi(failure: Exception('offline')));
      await expectLater(c.read(seasonsProvider.future), throwsException);
      await expectLater(c.read(activeSeasonProvider.future), throwsException);
      expect(c.read(seasonsProvider).hasError, isTrue);
    });

    test(
      'a failed seasonsProvider is not cached as [] — it recovers',
      () async {
        final api = _FakeApi(failure: Exception('offline'));
        final c = containerFor(api);
        await expectLater(c.read(seasonsProvider.future), throwsException);
        api
          ..failure = null
          ..seasons = [season(204, years: 2026)];
        c.invalidate(seasonsProvider);
        expect((await c.read(seasonsProvider.future)).single.id, 204);
      },
    );

    test('signatureEventsProvider propagates the failure', () async {
      final c = containerFor(_FakeApi(active: [season(204, years: 2026)]));
      // The active season resolves, then the event call throws: the provider
      // must end in an error, not [].
      await expectLater(
        c.read(signatureEventsProvider.future),
        throwsException,
      );
      expect(c.read(signatureEventsProvider).hasError, isTrue);
    });

    test('no team number is a legitimate null, not an error', () async {
      final c = containerFor(_FakeApi());
      expect(await c.read(myTeamProvider.future), isNull);
      expect(await c.read(myRankingsProvider.future), isEmpty);
    });
  });

  group('event ordering', () {
    test('compareEventStart: earliest first, undated last, total', () {
      final a = event(1, DateTime(2026, 3));
      final b = event(2, DateTime(2026, 1));
      final u1 = event(3, null), u2 = event(4, null);
      final list = [u2, a, u1, b]..sort(compareEventStart);
      expect(list.map((e) => e.id), [2, 1, 3, 4]);
      // Same answer from any input order, and antisymmetric around nulls.
      final other = [b, u1, u2, a]..sort(compareEventStart);
      expect(other.map((e) => e.id), [2, 1, 3, 4]);
      expect(compareEventStart(a, u1), lessThan(0));
      expect(compareEventStart(u1, a), greaterThan(0));
      expect(compareEventStart(u1, u2), lessThan(0));
      expect(compareEventStart(u2, u1), greaterThan(0));
    });

    test('startedSkillsTargets drops events that have not started', () {
      final now = DateTime(2026, 12, 14, 12);
      final past = event(1, DateTime(2026, 11, 1));
      final today = event(2, DateTime(2026, 12, 14, 8));
      final future = event(3, DateTime(2026, 12, 20));
      final undated = event(4, null);
      final out = startedSkillsTargets([
        undated,
        future,
        today,
        past,
      ], now: now);
      expect(out.map((e) => e.id), [1, 2, 4]);
      expect(startedSkillsTargets([future], now: now), isEmpty);
    });
  });

  group('signature mirror trust', () {
    test('hasUpcomingEvent counts today and later, not the past', () {
      final now = DateTime(2026, 12, 14, 18);
      expect(
        HybridVexApiService.hasUpcomingEvent([
          event(1, DateTime(2026, 12, 13)),
        ], now: now),
        isFalse,
      );
      expect(
        HybridVexApiService.hasUpcomingEvent([
          event(1, DateTime(2026, 12, 14, 8)),
        ], now: now),
        isTrue,
      );
      expect(
        HybridVexApiService.hasUpcomingEvent([
          event(1, DateTime(2026, 11, 1)),
          event(2, DateTime(2027, 1, 9)),
        ], now: now),
        isTrue,
      );
      expect(HybridVexApiService.hasUpcomingEvent(const [], now: now), isFalse);
    });
  });
}
