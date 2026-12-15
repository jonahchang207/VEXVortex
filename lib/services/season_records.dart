/// One priced match from `match_predictions`, trimmed to what the season
/// records need. Flutter-free so the selection logic is unit-tested.
class RecordMatch {
  final int matchId;
  final int eventId;
  final int round;
  final List<int> redTeams;
  final List<int> blueTeams;
  final int redScore;
  final int blueScore;

  /// The frozen pre-match red win probability; null when not recorded.
  final double? preRedWinProb;

  const RecordMatch({
    required this.matchId,
    required this.eventId,
    required this.round,
    required this.redTeams,
    required this.blueTeams,
    required this.redScore,
    required this.blueScore,
    this.preRedWinProb,
  });

  /// Null when the row lacks a score or either alliance.
  static RecordMatch? fromRow(Map<String, dynamic> r) {
    List<int> ids(Object? v) => v is List
        ? [for (final x in v) if (x is num) x.toInt()]
        : const <int>[];
    final id = (r['match_id'] as num?)?.toInt();
    final event = (r['event_id'] as num?)?.toInt();
    final rs = (r['red_score'] as num?)?.toInt();
    final bs = (r['blue_score'] as num?)?.toInt();
    final red = ids(r['red_teams']);
    final blue = ids(r['blue_teams']);
    if (id == null || event == null || rs == null || bs == null) return null;
    if (red.isEmpty || blue.isEmpty) return null;
    return RecordMatch(
      matchId: id,
      eventId: event,
      round: (r['round'] as num?)?.toInt() ?? 0,
      redTeams: red,
      blueTeams: blue,
      redScore: rs,
      blueScore: bs,
      preRedWinProb: (r['pre_red_win_prob'] as num?)?.toDouble(),
    );
  }
}

/// The highest single-alliance score: that alliance, and what it faced.
class ScoreRecord {
  final int score;
  final int opposingScore;
  final List<int> teams;
  final int eventId;
  final int matchId;
  final bool onRed;

  const ScoreRecord({
    required this.score,
    required this.opposingScore,
    required this.teams,
    required this.eventId,
    required this.matchId,
    required this.onRed,
  });
}

/// A decided match the model gave the winner the least chance of taking.
class UpsetRecord {
  /// The winner's pre-match win probability, 0..1.
  final double winProb;
  final int winnerScore;
  final int loserScore;
  final List<int> winners;
  final List<int> losers;
  final int eventId;
  final int matchId;
  final bool winnerIsRed;

  const UpsetRecord({
    required this.winProb,
    required this.winnerScore,
    required this.loserScore,
    required this.winners,
    required this.losers,
    required this.eventId,
    required this.matchId,
    required this.winnerIsRed,
  });
}

class SeasonRecordPicks {
  const SeasonRecordPicks._();

  /// The best single-alliance score across [matches]; the earlier match wins a
  /// tie so the record doesn't flip between refreshes. Null when empty.
  static ScoreRecord? highestScore(Iterable<RecordMatch> matches) {
    ScoreRecord? best;
    for (final m in matches) {
      final onRed = m.redScore >= m.blueScore;
      final score = onRed ? m.redScore : m.blueScore;
      if (best != null && score < best.score) continue;
      if (best != null && score == best.score && m.matchId > best.matchId) {
        continue;
      }
      best = ScoreRecord(
        score: score,
        opposingScore: onRed ? m.blueScore : m.redScore,
        teams: onRed ? m.redTeams : m.blueTeams,
        eventId: m.eventId,
        matchId: m.matchId,
        onRed: onRed,
      );
    }
    return best;
  }

  /// The decided match whose winner had the lowest pre-match probability
  /// (`1 - pre` for a blue win). Ties and matches with no recorded odds are
  /// ignored. Null when nothing qualifies.
  static UpsetRecord? biggestUpset(Iterable<RecordMatch> matches) {
    UpsetRecord? best;
    for (final m in matches) {
      final pre = m.preRedWinProb;
      if (pre == null || m.redScore == m.blueScore) continue;
      final redWon = m.redScore > m.blueScore;
      final p = redWon ? pre : 1 - pre;
      if (best != null &&
          (p > best.winProb ||
              (p == best.winProb && m.matchId > best.matchId))) {
        continue;
      }
      best = UpsetRecord(
        winProb: p,
        winnerScore: redWon ? m.redScore : m.blueScore,
        loserScore: redWon ? m.blueScore : m.redScore,
        winners: redWon ? m.redTeams : m.blueTeams,
        losers: redWon ? m.blueTeams : m.redTeams,
        eventId: m.eventId,
        matchId: m.matchId,
        winnerIsRed: redWon,
      );
    }
    return best;
  }

  /// "8%" for a win probability; below 1% it reads "<1%" rather than "0%".
  static String percent(double p) {
    final pct = p * 100;
    if (pct < 1) return '<1%';
    return '${pct.round()}%';
  }
}
