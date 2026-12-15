
import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/live_event_data.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/services/prediction_service.dart';
import 'package:vex_vortex/services/tournament_brief.dart';

import 'tournament_fixtures.dart';

Duration min(int m) => Duration(minutes: m);

void main() {
  group('next match ordering (D10)', () {
    test('play order, not the clock', () {
      // A league replayed Q3 on a later night: its time sorts after Q9.
      final matches = [
        match(9, red: [1, 2], blue: [3, 4], scheduled: base.add(min(40))),
        match(3, red: [1, 5], blue: [6, 7], scheduled: base.add(min(90))),
        match(6, red: [8, 1], blue: [3, 4], scheduled: base.add(min(20))),
      ];
      final up = LiveEventData.upcomingIn(matches, 1, now: base);
      expect(up.map((m) => m.matchnum), [3, 6, 9]);
    });

    test('a match more than 12 h past its slot is not "next"', () {
      final now = base.add(const Duration(hours: 13));
      final matches = [
        match(1, red: [1, 2], blue: [3, 4], scheduled: base), // 13 h ago
        match(2,
            red: [1, 5],
            blue: [6, 7],
            scheduled: now.subtract(const Duration(hours: 11))),
        match(3, red: [1, 8], blue: [6, 7], scheduled: now.add(min(30))),
      ];
      expect(LiveEventData.upcomingIn(matches, 1, now: now).first.matchnum, 2);
    });

    test('unscored practice matches stop being next once quals begin', () {
      final matches = [
        match(1, round: 1, red: [1, 2], blue: [3, 4]),
        match(1, red: [5, 6], blue: [7, 8], redScore: 10, blueScore: 4),
        match(4, red: [1, 6], blue: [7, 8]),
      ];
      final next = LiveEventData.upcomingIn(matches, 1, now: base).first;
      expect(next.round, 2);
      expect(next.matchnum, 4);
    });

    test('top seed is the minimum rank, whatever the order', () {
      final top = LiveEventData.topSeedOf([
        ranking(3, 12),
        ranking(5, 0), // unranked
        ranking(7, 1),
        ranking(9, 2),
      ]);
      expect(top?.team.id, 7);
    });
  });

  group('schedule pace', () {
    VexMatch played(int n, int lateMinutes) => match(n,
        red: [1, 2],
        blue: [3, 4],
        redScore: 5,
        blueScore: 3,
        scheduled: base.add(min(n * 6)),
        started: base.add(min(n * 6 + lateMinutes)));

    test('median delay of the last five played quals', () {
      final pace = SchedulePace.of([
        played(1, 60), // older than the window
        played(2, 10),
        played(3, 12),
        played(4, 30), // one long field fault
        played(5, 11),
        played(6, 13),
      ]);
      expect(pace.sample, 5);
      expect(pace.minutes, 12);
      expect(pace.label, 'RUNNING +12 MIN');
      final next = match(9,
          red: [1, 2], blue: [3, 4], scheduled: base.add(min(54)));
      expect(pace.eta(next), base.add(min(66)));
    });

    test('on time, ahead, unknown, and replay outliers', () {
      expect(SchedulePace.of([played(1, 1), played(2, 0)]).label, 'ON TIME');
      expect(SchedulePace.of([played(1, -4), played(2, -4)]).label,
          'AHEAD 4 MIN');
      expect(SchedulePace.of(const []).label, 'NO PACE YET');
      // A league match replayed a week later says nothing about today.
      expect(SchedulePace.of([played(1, 7 * 24 * 60)]).known, isFalse);
    });
  });

  group('queue', () {
    test('counts unplayed matches after the last result, same stage', () {
      final matches = [
        match(1, round: 1, red: [9, 10], blue: [11, 12]), // practice
        for (var n = 1; n <= 3; n++)
          match(n, red: [5, 6], blue: [7, 8], redScore: 1, blueScore: 0),
        for (var n = 4; n <= 6; n++) match(n, red: [5, 6], blue: [7, 8]),
        match(7, red: [1, 2], blue: [3, 4]),
      ];
      final mine = matches.last;
      expect(TournamentBrief.countMatchesAhead(matches, mine, now: base), 3);
    });

    test('a skipped match (no result, later ones played) is not ahead', () {
      final matches = [
        match(1, red: [5, 6], blue: [7, 8]), // never entered
        match(2, red: [5, 6], blue: [7, 8], redScore: 1, blueScore: 0),
        match(3, red: [5, 6], blue: [7, 8]),
        match(4, red: [1, 2], blue: [3, 4]),
      ];
      expect(
          TournamentBrief.countMatchesAhead(matches, matches.last, now: base),
          1);
    });
  });

  group('next match clock', () {
    final m = match(7, red: [1, 2], blue: [3, 4], scheduled: base);

    test('states', () {
      NextMatchState s(int? ahead, Duration? left, {VexMatch? mm}) =>
          NextMatchClock.state(
            match: mm ?? m,
            matchesAhead: ahead,
            eta: left == null ? null : base.add(left),
            now: base,
          );
      final onField = match(7,
          red: [1, 2], blue: [3, 4], scheduled: base, started: base);
      expect(s(5, min(30), mm: onField), NextMatchState.onField);
      expect(s(2, min(30)), NextMatchState.queueNow);
      expect(s(6, min(8)), NextMatchState.queueNow);
      expect(s(6, min(30)), NextMatchState.upcoming);
      expect(s(6, -min(3)), NextMatchState.due);
      expect(NextMatchState.queueNow.lit, isTrue);
      expect(NextMatchState.upcoming.lit, isFalse);
    });

    test('countdown is minute-resolution and never reads 0 early', () {
      String c(Duration? left) => NextMatchClock.countdown(
              left == null ? null : base.add(left), base)
          .value;
      expect(c(const Duration(seconds: 20)), '1');
      expect(c(min(12)), '12');
      expect(c(const Duration(minutes: 11, seconds: 1)), '12');
      expect(c(min(65)), '1:05');
      expect(c(Duration.zero), 'DUE');
      expect(c(null), 'TBD');
      // Within one minute the value doesn't change: no per-second flaps.
      final a = NextMatchClock.countdown(base.add(min(12)), base);
      final b = NextMatchClock.countdown(
          base.add(min(12)), base.add(const Duration(seconds: 40)));
      expect(a.value, b.value);
    });
  });

  group('the brief', () {
    // A 16-team division: 40 played quals (12 minutes late), then the rest
    // of the schedule. Team 1 is us.
    ({LiveEventData data, PredictionEngine engine, DateTime now}) division() {
      final d = syntheticDivision();
      final data = LiveEventData(
        event: event(),
        divisionId: 1,
        teamId: 1,
        matches: d.matches,
        rankings: d.rankings,
        skills: d.skills,
        fetchedAt: base,
      );
      final engine =
          PredictionEngine.build(matches: d.matches, rankings: d.rankings);
      return (data: data, engine: engine, now: base.add(min(40 * 6 + 12)));
    }

    test('next match, brief rows and odds flipped to our side', () {
      final d = division();
      final b = TournamentBrief.build(
          data: d.data, teamId: 1, engine: d.engine, now: d.now);
      expect(b.next?.matchnum, 41);
      expect(b.matchesAhead, 0);
      expect(b.pace.label, 'RUNNING +12 MIN');
      expect(b.nextEta, base.add(min(41 * 6 + 12)));

      final brief = b.brief!;
      expect(brief.myColor, 'red');
      expect(brief.mine.first.isMe, isTrue);
      expect(brief.mine.last.isPartner, isTrue);
      expect(brief.mine.last.teamId, 2);
      expect(brief.opponents.map((t) => t.teamId).toSet(), {3, 4});
      expect(brief.opponents.any((t) => t.isPartner || t.isMe), isFalse);
      expect(brief.winProbability,
          closeTo(d.engine.redWinProbability(b.next!)!, 1e-12));
      for (final t in [...brief.mine, ...brief.opponents]) {
        expect(t.opr, isNotNull, reason: 'every team has played quals');
        expect(t.record, isNotNull);
        expect(t.rank, isNotNull);
      }

      final q45 = b.upcoming.firstWhere((u) => u.match.matchnum == 45);
      expect(q45.myColor, 'blue');
      expect(q45.winProbability,
          closeTo(1 - d.engine.redWinProbability(q45.match)!, 1e-12));
      expect(q45.partners, ['5A']);
      expect(q45.opponents, ['6A', '7A']);
    });

    test('expected win points cover every remaining qual', () {
      final d = division();
      final b = TournamentBrief.build(
          data: d.data, teamId: 1, engine: d.engine, now: d.now);
      final mine = d.data.matches
          .where((m) => !m.hasResult && m.involvesTeam(1))
          .toList();
      expect(b.remainingQuals, mine.length);
      var expected = 0.0;
      for (final m in mine) {
        final p = d.engine.redWinProbability(m)!;
        expected += 2 * (m.allianceOf(1) == 'red' ? p : 1 - p);
      }
      expect(b.remainingExpectedWp, closeTo(expected, 1e-9));
      expect(b.upcoming.length, lessThanOrEqualTo(4));
      expect(b.qualsComplete, isFalse);
    });

    test('projection, skills and the picks board', () {
      final d = division();
      final b = TournamentBrief.build(
          data: d.data, teamId: 1, engine: d.engine, now: d.now);
      final p = b.projection!;
      expect(p.projectedRank, inInclusiveRange(1, 16));
      expect(p.currentRank, d.data.rankingFor(1)!.rank);
      expect(p.odds, isNotNull);
      expect(p.captainSpots, 4);

      expect(b.skills?.rank, 2);
      expect(b.skills?.of, 3);
      expect(b.skills?.standing.combined, 160);

      final a = b.alliance!;
      final captains = {for (final x in a.alliances) x.captain.teamId};
      expect(a.bestAvailable.any((c) => captains.contains(c.teamId)), isFalse);
      for (var i = 1; i < a.bestAvailable.length; i++) {
        expect(a.bestAvailable[i - 1].score,
            greaterThanOrEqualTo(a.bestAvailable[i].score));
      }
      if (captains.contains(1)) {
        expect(a.iAmCaptain, isTrue);
        expect(a.myPickRank, isNull);
      } else {
        expect(a.myPickRank, isNotNull);
      }
    });

    test('no signal: no odds, no projection, still a next match', () {
      final matches = [
        match(1, red: [1, 2], blue: [3, 4], scheduled: base),
        match(2, red: [5, 6], blue: [1, 7], scheduled: base.add(min(6))),
      ];
      final data = LiveEventData(
          event: event(),
          divisionId: 1,
          teamId: 1,
          matches: matches,
          fetchedAt: base);
      final b = TournamentBrief.build(
        data: data,
        teamId: 1,
        engine: PredictionEngine.build(matches: matches),
        now: base.subtract(min(10)),
      );
      expect(b.predictive, isFalse);
      expect(b.next?.matchnum, 1);
      expect(b.brief?.winProbability, isNull);
      expect(b.projection, isNull);
      expect(b.alliance, isNull);
      expect(b.pace.known, isFalse);
      expect(b.upcoming.every((u) => u.winProbability == null), isTrue);
    });
  });
}
