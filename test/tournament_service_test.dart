import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/app_settings.dart';
import 'package:vex_vortex/models/live_event_data.dart';
import 'package:vex_vortex/providers/app_providers.dart';
import 'package:vex_vortex/providers/tournament_provider.dart';
import 'package:vex_vortex/services/tournament_mode_service.dart';

import 'tournament_fixtures.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('refresh coalescing (D1)', () {
    test('overlapping refreshes share one fetch and notify once', () async {
      final rig = Rig();
      rig.api.matches = [match(5, red: [1, 2], blue: [3, 4])];
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);
      await flush();
      expect(rig.snapshots, hasLength(1));
      final callsBefore = rig.api.matchCalls;

      // Q5 gets its result; the button and the timer fire together while
      // the server is slow.
      rig.api.matches = [
        match(5, red: [1, 2], blue: [3, 4], redScore: 30, blueScore: 10),
      ];
      rig.api.gate = Completer<void>();
      final a = rig.service.refreshNow();
      final b = rig.service.refreshNow();
      expect(identical(a, b), isTrue, reason: 'the second call joins');
      rig.api.gate!.complete();
      await Future.wait([a, b]);
      await flush();

      expect(rig.api.matchCalls - callsBefore, 1);
      expect(rig.snapshots, hasLength(2));
      expect(rig.notifications.shown, hasLength(1));
      expect(rig.notifications.shown.single, startsWith('Q5: Win'));
      await rig.service.stop();
    });
  });

  group('platform push failure (D2)', () {
    test('a throwing Siri push still commits the snapshot', () async {
      final rig = Rig();
      rig.siri.throwOnUpdate = StateError('boom');
      rig.api.matches = [match(5, red: [1, 2], blue: [3, 4])];
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);

      rig.api.matches = [
        match(5, red: [1, 2], blue: [3, 4], redScore: 5, blueScore: 50),
      ];
      await rig.service.refreshNow();
      await rig.service.refreshNow();
      await rig.service.refreshNow();
      await flush();

      expect(rig.service.latest?.matches.single.hasResult, isTrue);
      expect(rig.notifications.shown, hasLength(1),
          reason: 'the result is announced once, not every cycle');
      expect(rig.service.status.error, isNull);
      await rig.service.stop();
    });
  });

  group('stop during start (D3)', () {
    test('a stop while start() awaits leaves nothing running', () async {
      final rig = Rig();
      rig.api.gate = Completer<void>();
      final starting = rig.service.start(
        event: event(divisions: 2),
        team: me,
        settings: const AppSettings(teamNumber: '1A'), // auto-refresh ON
      );
      await flush();
      await rig.service.stop();
      rig.api.gate!.complete();
      await starting;
      await flush();

      expect(rig.service.isActive, isFalse);
      expect(rig.service.nextRefreshAt, isNull, reason: 'no timer armed');
      expect(rig.snapshots, isEmpty);
      expect(rig.live.starts, 0);
    });

    test('a stop during the first refresh discards its result', () async {
      final rig = Rig();
      rig.api.gate = Completer<void>();
      final starting = rig.service.start(
        event: event(),
        team: me,
        settings: const AppSettings(teamNumber: '1A'),
      );
      await flush();
      await rig.service.stop();
      rig.api.gate!.complete();
      await starting;
      await flush();
      expect(rig.snapshots, isEmpty);
      expect(rig.service.nextRefreshAt, isNull);
      expect(rig.service.latest, isNull);
    });
  });

  group('settings (D4)', () {
    test('turning auto-refresh on arms it; 0 s falls back to 60 s', () async {
      final rig = Rig();
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);
      expect(rig.service.nextRefreshAt, isNull);

      rig.service.updateSettings(quietSettings.copyWith(
          tournamentAutoRefresh: true, refreshIntervalSeconds: 30));
      expect(rig.service.nextRefreshAt, base.add(const Duration(seconds: 30)));

      rig.service.updateSettings(quietSettings.copyWith(
          tournamentAutoRefresh: true, refreshIntervalSeconds: 0));
      expect(rig.service.nextRefreshAt, base.add(const Duration(seconds: 60)));

      rig.service.updateSettings(quietSettings);
      expect(rig.service.nextRefreshAt, isNull);
      await rig.service.stop();
    });

    test('a newly enabled Live Activity mode starts the activity', () async {
      final rig = Rig();
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);
      expect(rig.live.starts, 0);
      rig.service.updateSettings(quietSettings
          .copyWith(liveActivityModes: {LiveActivityMode.rankDelta}));
      await flush();
      await flush();
      expect(rig.live.starts, 1);
      expect(rig.live.modes, {LiveActivityMode.rankDelta});
      final endsBefore = rig.live.ends;
      rig.service.updateSettings(quietSettings);
      await flush();
      expect(rig.live.ends, endsBefore + 1);
      await rig.service.stop();
    });
  });

  group('failed first refresh (D5)', () {
    test('surfaces the error, advances the timer, recovers', () async {
      final rig = Rig();
      rig.api.failWith = Exception('server down');
      await rig.service.start(
          event: event(),
          team: me,
          settings: const AppSettings(teamNumber: '1A', liveActivityModes: {}));
      await flush();
      expect(rig.snapshots, isEmpty);
      expect(rig.service.status.error, isNotNull);
      expect(rig.service.status.refreshing, isFalse);
      expect(rig.service.nextRefreshAt, base.add(const Duration(seconds: 60)));

      rig.api.failWith = null;
      await rig.service.refreshNow();
      await flush();
      expect(rig.snapshots, hasLength(1));
      expect(rig.service.status.error, isNull);
      await rig.service.stop();
    });
  });

  group('rank tracking (D8)', () {
    test('the snapshot carries the last move, not build()', () async {
      final rig = Rig();
      rig.api.rankings = [ranking(1, 8), ranking(2, 1)];
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);
      expect(rig.service.latest?.rankMove, isNull);

      rig.api.rankings = [ranking(1, 5), ranking(2, 1)];
      await rig.service.refreshNow();
      expect(rig.service.latest?.rankMove?.delta, 3);
      expect(rig.service.latest?.rankMove?.from, 8);

      // A quiet refresh keeps showing the last move.
      await rig.service.refreshNow();
      expect(rig.service.latest?.rankMove?.delta, 3);
      expect(rig.live.lastRankDelta, 3);
      await rig.service.stop();
    });
  });

  group('Siri top team (D9)', () {
    test('picks the minimum rank from unordered rankings', () async {
      final rig = Rig();
      rig.api.rankings = [ranking(9, 3), ranking(4, 1), ranking(1, 2)];
      await rig.service
          .start(event: event(), team: me, settings: quietSettings);
      expect(rig.siri.last?['topTeamNumber'], '4A');
      expect(rig.siri.last?['topTeamName'], isNull);
      expect(rig.siri.last?['rank'], 2);
      await rig.service.stop();
    });
  });

  group('division re-probe (D12)', () {
    test('finds the team once its division posts data', () async {
      final rig = Rig();
      await rig.service
          .start(event: event(divisions: 2), team: me, settings: quietSettings);
      expect(rig.service.latest?.divisionId, 1);

      // Division 2 posts its schedule; the next refresh inside the throttle
      // window doesn't probe, the first one after it does.
      rig.api.matchesBy[2] = [match(1, red: [1, 2], blue: [3, 4], division: 2)];
      rig.now = base.add(const Duration(minutes: 1));
      await rig.service.refreshNow();
      expect(rig.service.latest?.divisionId, 1);
      rig.now = base.add(const Duration(minutes: 5));
      await rig.service.refreshNow();
      expect(rig.service.latest?.divisionId, 2);
      expect(rig.service.latest?.nextMatchFor(1, now: rig.now)?.matchnum, 1);
      await rig.service.stop();
    });
  });

  group('event keying (D13)', () {
    test('entering another event never shows the last one', () async {
      final rig = Rig();
      final container = ProviderContainer(overrides: [
        tournamentModeServiceProvider.overrideWithValue(rig.service),
      ]);
      addTearDown(container.dispose);
      final a = container.listen(tournamentDataProvider(77), (_, _) {});
      addTearDown(a.close);

      await rig.service
          .start(event: event(id: 77), team: me, settings: quietSettings);
      await flush();
      expect(container.read(tournamentDataProvider(77)).valueOrNull?.event.id,
          77);

      // Leave 77, open 88's board before its first refresh lands.
      await rig.service.stop();
      final b = container.listen(tournamentDataProvider(88), (_, _) {});
      addTearDown(b.close);
      await flush();
      expect(container.read(tournamentDataProvider(88)).valueOrNull, isNull);

      await rig.service
          .start(event: event(id: 88), team: me, settings: quietSettings);
      await flush();
      expect(container.read(tournamentDataProvider(88)).valueOrNull?.event.id,
          88);
      // ...and 77's board never receives 88's snapshots.
      expect(container.read(tournamentDataProvider(77)).valueOrNull?.event.id,
          77);
      await rig.service.stop();
    });
  });

  group('notices (D11)', () {
    LiveEventData snap(List matches,
            {List rankings = const [], List awards = const []}) =>
        LiveEventData(
          event: event(),
          divisionId: 1,
          teamId: 1,
          matches: [...matches.cast()],
          rankings: [...rankings.cast()],
          awards: [...awards.cast()],
          fetchedAt: base,
        );
    const settings = AppSettings(teamNumber: '1A');

    test('match results are keyed by round/instance/number, not id', () {
      final memory = NoticeMemory();
      final before = snap([match(5, red: [1, 2], blue: [3, 4], id: 10)]);
      expect(
          liveNotices(
              old: null,
              fresh: before,
              teamId: 1,
              teamNumber: '1A',
              settings: settings,
              memory: memory),
          isEmpty);
      // The event software regenerated the schedule: Q5 has a new id and
      // has just been scored.
      final after = snap([
        match(5,
            red: [1, 2], blue: [3, 4], id: 99, redScore: 3, blueScore: 9),
      ]);
      final notices = liveNotices(
          old: before,
          fresh: after,
          teamId: 1,
          teamNumber: '1A',
          settings: settings,
          memory: memory);
      expect(notices.map((n) => n.title), ['Q5: Loss']);
      // Seen again (or regenerated again): not re-announced.
      expect(
          liveNotices(
              old: after,
              fresh: snap([
                match(5,
                    red: [1, 2],
                    blue: [3, 4],
                    id: 123,
                    redScore: 3,
                    blueScore: 9),
              ]),
              teamId: 1,
              teamNumber: '1A',
              settings: settings,
              memory: memory),
          isEmpty);
    });

    test('a regenerated schedule of played matches announces nothing', () {
      final memory = NoticeMemory();
      final played = [
        for (var n = 1; n <= 4; n++)
          match(n,
              red: [1, 2], blue: [3, 4], redScore: 1, blueScore: 2, id: n),
      ];
      final regenerated = [
        for (var n = 1; n <= 4; n++)
          match(n,
              red: [1, 2],
              blue: [3, 4],
              redScore: 1,
              blueScore: 2,
              id: 500 + n),
      ];
      liveNotices(
          old: null,
          fresh: snap(played),
          teamId: 1,
          teamNumber: '1A',
          settings: settings,
          memory: memory);
      expect(
          liveNotices(
              old: snap(played),
              fresh: snap(regenerated),
              teamId: 1,
              teamNumber: '1A',
              settings: settings,
              memory: memory),
          isEmpty);
    });

    test('rank notices ignore ±1 jitter, fire on a 2-place move', () {
      final memory = NoticeMemory();
      List<String> step(int? oldRank, int newRank) => liveNotices(
            old: oldRank == null ? null : snap([], rankings: [ranking(1, oldRank)]),
            fresh: snap([], rankings: [ranking(1, newRank)]),
            teamId: 1,
            teamNumber: '1A',
            settings: settings,
            memory: memory,
          ).map((n) => n.title).toList();
      expect(step(null, 5), isEmpty);
      expect(step(5, 6), isEmpty);
      expect(step(6, 5), isEmpty);
      expect(step(5, 6), isEmpty);
      expect(step(6, 7), ['Down to #7']);
      expect(step(7, 6), isEmpty);
      expect(step(6, 4), ['Up to #4'], reason: 'three places from #7');
    });

    test('rank notices: drift from the last announced rank', () {
      final memory = NoticeMemory();
      List<String> step(int? oldRank, int newRank) => liveNotices(
            old: oldRank == null ? null : snap([], rankings: [ranking(1, oldRank)]),
            fresh: snap([], rankings: [ranking(1, newRank)]),
            teamId: 1,
            teamNumber: '1A',
            settings: settings,
            memory: memory,
          ).map((n) => n.title).toList();
      expect(step(null, 10), isEmpty);
      expect(step(10, 9), isEmpty);
      expect(step(9, 8), ['Up to #8'], reason: 'two places from #10');
      expect(step(8, 9), isEmpty);
    });

    test('an award announced later is announced once', () {
      final memory = NoticeMemory();
      final pending = snap([], awards: [award(3, 'Excellence Award')]);
      liveNotices(
          old: null,
          fresh: pending,
          teamId: 1,
          teamNumber: '1A',
          settings: settings,
          memory: memory);
      final won = snap([], awards: [award(3, 'Excellence Award', winners: [1])]);
      final first = liveNotices(
          old: pending,
          fresh: won,
          teamId: 1,
          teamNumber: '1A',
          settings: settings,
          memory: memory);
      expect(first, hasLength(1));
      expect(
          liveNotices(
              old: won,
              fresh: won,
              teamId: 1,
              teamNumber: '1A',
              settings: settings,
              memory: memory),
          isEmpty);
    });
  });
}
