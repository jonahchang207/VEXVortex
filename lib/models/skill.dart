import 'id_info.dart';

class SkillRun {
  final int id;
  final IdInfo event;
  final IdInfo team;
  final String type; // driver | programming | package_delivery_time
  final IdInfo? season;
  final IdInfo? division;
  final int rank;
  final int score;
  final int attempts;

  const SkillRun({
    required this.id,
    required this.event,
    required this.team,
    required this.type,
    this.season,
    this.division,
    this.rank = 0,
    this.score = 0,
    this.attempts = 0,
  });

  factory SkillRun.fromJson(Map<String, dynamic> json) => SkillRun(
        id: (json['id'] as num?)?.toInt() ?? 0,
        event: json['event'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['event'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        team: json['team'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['team'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        type: json['type'] as String? ?? '',
        season: json['season'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['season'] as Map<String, dynamic>)
            : null,
        division: json['division'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['division'] as Map<String, dynamic>)
            : null,
        rank: (json['rank'] as num?)?.toInt() ?? 0,
        score: (json['score'] as num?)?.toInt() ?? 0,
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'event': event.toJson(),
        'team': team.toJson(),
        'type': type,
        'season': season?.toJson(),
        'division': division?.toJson(),
        'rank': rank,
        'score': score,
        'attempts': attempts,
      };

  Map<String, dynamic> toSupabaseRow() => {
        'id': id,
        'team_id': team.id == 0 ? null : team.id,
        'season_id': season?.id,
        'event_id': event.id == 0 ? null : event.id,
        'type': type,
        'rank': rank,
        'score': score,
        'attempts': attempts,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  String get typeLabel => switch (type) {
        'driver' => 'Driver',
        'programming' => 'Autonomous',
        _ => type,
      };
}

/// A team's combined skills standing (driver + programming best scores),
/// computed client-side from individual [SkillRun]s.
class SkillsStanding {
  final IdInfo team;
  final int driverBest;
  final int programmingBest;
  final int driverAttempts;
  final int programmingAttempts;

  const SkillsStanding({
    required this.team,
    this.driverBest = 0,
    this.programmingBest = 0,
    this.driverAttempts = 0,
    this.programmingAttempts = 0,
  });

  int get combined => driverBest + programmingBest;

  static List<SkillsStanding> fromRuns(Iterable<SkillRun> runs) {
    final byTeam = <int, SkillsStanding>{};
    for (final run in runs) {
      final prev = byTeam[run.team.id] ?? SkillsStanding(team: run.team);
      byTeam[run.team.id] = SkillsStanding(
        team: run.team,
        driverBest: run.type == 'driver' && run.score > prev.driverBest
            ? run.score
            : prev.driverBest,
        programmingBest:
            run.type == 'programming' && run.score > prev.programmingBest
                ? run.score
                : prev.programmingBest,
        driverAttempts:
            prev.driverAttempts + (run.type == 'driver' ? run.attempts : 0),
        programmingAttempts: prev.programmingAttempts +
            (run.type == 'programming' ? run.attempts : 0),
      );
    }
    final list = byTeam.values.toList()
      ..sort((a, b) {
        final c = b.combined.compareTo(a.combined);
        if (c != 0) return c;
        return b.programmingBest.compareTo(a.programmingBest);
      });
    return list;
  }
}
