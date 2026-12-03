import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/models/event.dart';
import 'package:vex_vortex/models/id_info.dart';
import 'package:vex_vortex/models/match.dart';
import 'package:vex_vortex/services/team_outlook_service.dart';
import 'package:vex_vortex/utils/trueskill.dart';

VexEvent ev(int id, int daysFromNow) {
  final d = DateTime.now().add(Duration(days: daysFromNow));
  return VexEvent(
    id: id,
    sku: 'RE-$id',
    name: 'Event $id',
    start: d,
    end: d,
    season: const IdInfo(id: 204, name: ''),
    program: const IdInfo(id: 1, name: ''),
    location: const Location(),
  );
}

VexMatch qual(int id, List<int> red, List<int> blue, int rs, int bs) =>
    VexMatch.fromJson({
      'id': id,
      'round': 2,
      'instance': 1,
      'matchnum': id,
      'scored': true,
      'started': '2026-10-01T10:00:00Z',
      'name': 'Q$id',
      'alliances': [
        {
          'color': 'red',
          'score': rs,
          'teams': [for (final t in red) {'team': {'id': t, 'name': 'T$t'}}],
        },
        {
          'color': 'blue',
          'score': bs,
          'teams': [for (final t in blue) {'team': {'id': t, 'name': 'T$t'}}],
        },
      ],
    });

void main() {
  group('TeamOutlook.buildForm', () {
    test('orders by date, starts unrated teams at the origin, skips future',
        () {
      final events = [ev(3, -10), ev(1, -40), ev(2, -25), ev(9, 14)];
      final form = TeamOutlook.buildForm(events, {
        2: (const TrueSkillRating(mu: 27, sigma: 6), 8),
        3: (const TrueSkillRating(mu: 30, sigma: 4), 16),
      });
      expect([for (final p in form) p.event.id], [1, 2, 3]);
      expect(form.first.played, 0);
      expect(form.first.conservative, closeTo(0, 1e-9));
      expect(form.last.conservative, closeTo(18, 1e-9));
    });

    test('a missing row after a rated event is skipped, not plotted as 0', () {
      final form = TeamOutlook.buildForm([ev(1, -40), ev(2, -25), ev(3, -10)], {
        1: (const TrueSkillRating(mu: 26, sigma: 7), 6),
        3: (const TrueSkillRating(mu: 29, sigma: 5), 14),
      });
      expect([for (final p in form) p.event.id], [1, 3]);
    });

    test('several leading unrated events collapse to one origin point', () {
      final form = TeamOutlook.buildForm([ev(1, -60), ev(2, -40), ev(3, -20)], {
        3: (const TrueSkillRating(mu: 28, sigma: 6), 9),
      });
      expect([for (final p in form) p.event.id], [2, 3]);
    });
  });

  test('nextEvent prefers today, else the soonest upcoming', () {
    expect(TeamOutlook.nextEvent([ev(1, -5), ev(2, 20), ev(3, 6)])!.id, 3);
    expect(TeamOutlook.nextEvent([ev(1, -5), ev(2, 0), ev(3, 6)])!.id, 2);
    expect(TeamOutlook.nextEvent([ev(1, -5)]), isNull);
  });

  test('rankInField ranks by conservative and ignores the unrated', () {
    final field = {
      1: const TrueSkillRating(mu: 30, sigma: 3), // 21
      2: const TrueSkillRating(mu: 35, sigma: 6), // 17
      3: const TrueSkillRating(mu: 25, sigma: 1), // 22
    };
    expect(TeamOutlook.rankInField(2, field), 3);
    expect(TeamOutlook.rankInField(3, field), 1);
    expect(TeamOutlook.rankInField(99, field), isNull);
  });

  test('percentile: #1 of many is the top, last is the bottom', () {
    expect(const TeamOutlook(rank: 1, ratedTeams: 100).percentile, 1.0);
    expect(const TeamOutlook(rank: 100, ratedTeams: 100).percentile, 0.0);
    expect(const TeamOutlook(rank: 1, ratedTeams: 1).percentile, isNull);
  });

  group('TeamOutlook.ratingAfter', () {
    final entering = {
      1: const TrueSkillRating(mu: 25, sigma: 6),
      2: const TrueSkillRating(mu: 25, sigma: 6),
      3: const TrueSkillRating(mu: 25, sigma: 6),
      4: const TrueSkillRating(mu: 25, sigma: 6),
    };
    final played = {1: 5, 2: 5, 3: 5, 4: 5};

    test('winning every match raises the rating and narrows sigma', () {
      final matches = [
        for (var i = 0; i < 4; i++) qual(i + 1, [1, 2], [3, 4], 80, 40),
      ];
      final after = TeamOutlook.ratingAfter(1, matches, entering, played)!;
      expect(after.mu, greaterThan(25));
      expect(after.sigma, lessThan(6));
      final loser = TeamOutlook.ratingAfter(3, matches, entering, played)!;
      expect(loser.mu, lessThan(25));
    });

    test('null when the team played no qualification match there', () {
      expect(
          TeamOutlook.ratingAfter(
              9, [qual(1, [1, 2], [3, 4], 80, 40)], entering, played),
          isNull);
    });
  });
}
