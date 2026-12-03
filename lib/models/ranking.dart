import 'id_info.dart';

class Ranking {
  final int id;
  final IdInfo event;
  final IdInfo division;
  final int rank;
  final IdInfo team;
  final int wins;
  final int losses;
  final int ties;
  final int wp;
  final int ap;
  final int sp;
  final int? highScore;
  final double? averagePoints;
  final int? totalPoints;

  const Ranking({
    required this.id,
    required this.event,
    required this.division,
    required this.rank,
    required this.team,
    this.wins = 0,
    this.losses = 0,
    this.ties = 0,
    this.wp = 0,
    this.ap = 0,
    this.sp = 0,
    this.highScore,
    this.averagePoints,
    this.totalPoints,
  });

  factory Ranking.fromJson(Map<String, dynamic> json) => Ranking(
        id: (json['id'] as num?)?.toInt() ?? 0,
        event: json['event'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['event'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        division: json['division'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['division'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        rank: (json['rank'] as num?)?.toInt() ?? 0,
        team: json['team'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['team'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        wins: (json['wins'] as num?)?.toInt() ?? 0,
        losses: (json['losses'] as num?)?.toInt() ?? 0,
        ties: (json['ties'] as num?)?.toInt() ?? 0,
        wp: (json['wp'] as num?)?.toInt() ?? 0,
        ap: (json['ap'] as num?)?.toInt() ?? 0,
        sp: (json['sp'] as num?)?.toInt() ?? 0,
        highScore: (json['high_score'] as num?)?.toInt(),
        averagePoints: (json['average_points'] as num?)?.toDouble(),
        totalPoints: (json['total_points'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'event': event.toJson(),
        'division': division.toJson(),
        'rank': rank,
        'team': team.toJson(),
        'wins': wins,
        'losses': losses,
        'ties': ties,
        'wp': wp,
        'ap': ap,
        'sp': sp,
        'high_score': highScore,
        'average_points': averagePoints,
        'total_points': totalPoints,
      };

  String get record => '$wins-$losses-$ties';
}
