import 'id_info.dart';

class TeamAwardWinner {
  final IdInfo? division;
  final IdInfo team;

  const TeamAwardWinner({this.division, required this.team});

  factory TeamAwardWinner.fromJson(Map<String, dynamic> json) =>
      TeamAwardWinner(
        division: json['division'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['division'] as Map<String, dynamic>)
            : null,
        team: json['team'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['team'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
      );

  Map<String, dynamic> toJson() =>
      {'division': division?.toJson(), 'team': team.toJson()};
}

class Award {
  final int id;
  final IdInfo event;
  final int? order;
  final String title;
  final List<String> qualifications;
  final String? designation;
  final String? classification;
  final List<TeamAwardWinner> teamWinners;
  final List<String> individualWinners;

  const Award({
    required this.id,
    required this.event,
    this.order,
    required this.title,
    this.qualifications = const [],
    this.designation,
    this.classification,
    this.teamWinners = const [],
    this.individualWinners = const [],
  });

  factory Award.fromJson(Map<String, dynamic> json) => Award(
        id: (json['id'] as num?)?.toInt() ?? 0,
        event: json['event'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['event'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        order: (json['order'] as num?)?.toInt(),
        title: json['title'] as String? ?? '',
        qualifications: (json['qualifications'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
        designation: json['designation'] as String?,
        classification: json['classification'] as String?,
        teamWinners: (json['teamWinners'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TeamAwardWinner.fromJson)
            .toList(growable: false),
        individualWinners: (json['individualWinners'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'event': event.toJson(),
        'order': order,
        'title': title,
        'qualifications': qualifications,
        'designation': designation,
        'classification': classification,
        'teamWinners': teamWinners.map((w) => w.toJson()).toList(),
        'individualWinners': individualWinners,
      };

  /// Title without the trailing "(VRC/V5RC)" program suffix noise.
  String get cleanTitle => title.replaceAll(RegExp(r'\s*\([^)]*\)\s*$'), '');

  bool wonByTeam(int teamId) => teamWinners.any((w) => w.team.id == teamId);
}
