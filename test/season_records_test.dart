import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/services/season_records.dart';

RecordMatch m(int id, int rs, int bs,
        {double? pre, int event = 1, int round = 2}) =>
    RecordMatch(
      matchId: id,
      eventId: event,
      round: round,
      redTeams: [id * 10, id * 10 + 1],
      blueTeams: [id * 10 + 2, id * 10 + 3],
      redScore: rs,
      blueScore: bs,
      preRedWinProb: pre,
    );

void main() {
  group('highestScore', () {
    test('empty is null', () {
      expect(SeasonRecordPicks.highestScore(const []), isNull);
    });

    test('takes the max over both alliances', () {
      final r = SeasonRecordPicks.highestScore(
          [m(1, 100, 90), m(2, 80, 250, event: 7), m(3, 200, 10)])!;
      expect(r.score, 250);
      expect(r.opposingScore, 80);
      expect(r.onRed, isFalse);
      expect(r.teams, [22, 23]);
      expect(r.eventId, 7);
    });

    test('a tie goes to the earlier match id', () {
      final r = SeasonRecordPicks.highestScore([m(5, 100, 0), m(2, 0, 100)])!;
      expect(r.matchId, 2);
    });
  });

  group('biggestUpset', () {
    test('red win from a low pre probability', () {
      final r = SeasonRecordPicks.biggestUpset(
          [m(1, 50, 40, pre: 0.08), m(2, 50, 40, pre: 0.6)])!;
      expect(r.winProb, closeTo(0.08, 1e-9));
      expect(r.winnerIsRed, isTrue);
      expect(r.winners, [10, 11]);
      expect(r.winnerScore, 50);
    });

    test('blue win uses 1 - pre', () {
      final r = SeasonRecordPicks.biggestUpset(
          [m(1, 30, 60, pre: 0.95), m(2, 50, 40, pre: 0.2)])!;
      expect(r.winProb, closeTo(0.05, 1e-9));
      expect(r.winnerIsRed, isFalse);
      expect(r.winners, [12, 13]);
      expect(r.loserScore, 30);
    });

    test('favourites that won are not upsets', () {
      final r = SeasonRecordPicks.biggestUpset(
          [m(1, 50, 40, pre: 0.9), m(2, 40, 50, pre: 0.1)])!;
      expect(r.winProb, closeTo(0.9, 1e-9));
    });

    test('ties and rows without odds are ignored', () {
      expect(
          SeasonRecordPicks.biggestUpset(
              [m(1, 40, 40, pre: 0.01), m(2, 50, 40)]),
          isNull);
    });
  });

  test('percent formats and floors tiny values', () {
    expect(SeasonRecordPicks.percent(0.0751), '8%');
    expect(SeasonRecordPicks.percent(0.004), '<1%');
    expect(SeasonRecordPicks.percent(0.5), '50%');
  });

  test('fromRow parses a PostgREST row and rejects incomplete ones', () {
    final r = RecordMatch.fromRow({
      'match_id': 9,
      'event_id': 4,
      'round': 2,
      'red_teams': [1, 2],
      'blue_teams': [3, 4],
      'red_score': 10,
      'blue_score': 20,
      'pre_red_win_prob': 0.25,
    })!;
    expect(r.blueTeams, [3, 4]);
    expect(r.preRedWinProb, 0.25);
    expect(
        RecordMatch.fromRow({'match_id': 9, 'event_id': 4, 'red_teams': [1]}),
        isNull);
  });
}
