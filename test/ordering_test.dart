import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';

// One clock reading for every fixture: events built a few microseconds
// apart must still share a start when their day offsets are equal.
final _now = DateTime.now();

VexEvent ev(int id, int? startDays, [int? endDays]) {
  final now = _now;
  DateTime? at(int? d) => d == null ? null : now.add(Duration(days: d));
  return VexEvent(
    id: id,
    sku: 'RE-$id',
    name: 'Event $id',
    start: at(startDays),
    end: at(endDays ?? startDays),
    season: const IdInfo(id: 1, name: ''),
    program: const IdInfo(id: 1, name: ''),
    location: const Location(),
  );
}

VexMatch m(int id, int round, int matchnum, {int instance = 1, DateTime? at}) =>
    VexMatch(
      id: id,
      event: const IdInfo(id: 1, name: ''),
      division: const IdInfo(id: 1, name: ''),
      round: round,
      instance: instance,
      matchnum: matchnum,
      scheduled: at,
      scored: false,
      name: 'M$id',
      alliances: const [],
    );

void main() {
  test('events: on now, then upcoming soonest first, then past newest first',
      () {
    final events = [
      ev(1, -30), // finished a month ago
      ev(2, 40), // far future
      ev(3, null), // undated
      ev(4, -3), // finished this week
      ev(5, -10, 60), // league running now
      ev(6, 5), // next week
    ]..sort(VexEvent.byTime);
    expect(events.map((e) => e.id), [5, 6, 2, 4, 1, 3]);
  });

  test('events: the order is total, so equal dates never shuffle', () {
    final a = [ev(9, 5), ev(7, 5), ev(8, 5)]..sort(VexEvent.byTime);
    final b = [ev(8, 5), ev(9, 5), ev(7, 5)]..sort(VexEvent.byTime);
    expect(a.map((e) => e.id), b.map((e) => e.id));
  });

  test('events: multi-week means a league, not a weekend tournament', () {
    expect(ev(1, -10, 60).isMultiWeek, isTrue);
    expect(ev(2, 0, 1).isMultiWeek, isFalse);
  });

  test('matches: eliminations follow play order, not the API round code', () {
    // Round codes: 2 qual, 6 R16, 3 QF, 4 SF, 5 F, 1 practice.
    final matches = [
      m(1, 5, 1),
      m(2, 3, 1),
      m(3, 6, 1),
      m(4, 2, 2),
      m(5, 4, 1),
      m(6, 2, 1),
      m(7, 1, 1),
    ]..sort(VexMatch.chronological);
    expect(matches.map((x) => x.id), [7, 6, 4, 3, 2, 5, 1]);
  });

  test('matches: match numbers win over a disagreeing clock', () {
    // League night 2 replays Q2 after Q11 was scheduled.
    final t = DateTime(2026, 10, 18, 9);
    final matches = [
      m(1, 2, 11, at: t),
      m(2, 2, 2, at: t.add(const Duration(days: 7))),
    ]..sort(VexMatch.chronological);
    expect(matches.map((x) => x.id), [2, 1]);
  });

  test('matches: an elim round plays every bracket game 1 before game 2', () {
    final matches = [
      m(1, 3, 2, instance: 1),
      m(2, 3, 1, instance: 2),
      m(3, 3, 1, instance: 1),
    ]..sort(VexMatch.chronological);
    expect(matches.map((x) => x.id), [3, 2, 1]);
  });
}
