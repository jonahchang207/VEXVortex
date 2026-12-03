import 'id_info.dart';

class Team {
  final int id;
  final String number;
  final String? teamName;
  final String? robotName;
  final String? organization;
  final Location location;
  final bool? registered;
  final IdInfo? program;
  final String? grade;

  const Team({
    required this.id,
    required this.number,
    this.teamName,
    this.robotName,
    this.organization,
    this.location = const Location(),
    this.registered,
    this.program,
    this.grade,
  });

  factory Team.fromJson(Map<String, dynamic> json) => Team(
        id: (json['id'] as num?)?.toInt() ?? 0,
        number: json['number'] as String? ?? '',
        teamName: json['team_name'] as String?,
        robotName: json['robot_name'] as String?,
        organization: json['organization'] as String?,
        location: json['location'] is Map<String, dynamic>
            ? Location.fromJson(json['location'] as Map<String, dynamic>)
            : const Location(),
        registered: json['registered'] as bool?,
        program: json['program'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['program'] as Map<String, dynamic>)
            : null,
        grade: json['grade'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        'team_name': teamName,
        'robot_name': robotName,
        'organization': organization,
        'location': location.toJson(),
        'registered': registered,
        'program': program?.toJson(),
        'grade': grade,
      };

  Map<String, dynamic> toSupabaseRow() => {
        'id': id,
        'number': number,
        'team_name': teamName,
        'robot_name': robotName,
        'organization': organization,
        'location': location.toJson(),
        'grade': grade,
        'registered': registered ?? false,
        'program_id': program?.id,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  factory Team.fromSupabaseRow(Map<String, dynamic> row) => Team(
        id: (row['id'] as num?)?.toInt() ?? 0,
        number: row['number'] as String? ?? '',
        teamName: row['team_name'] as String?,
        robotName: row['robot_name'] as String?,
        organization: row['organization'] as String?,
        location: row['location'] is Map<String, dynamic>
            ? Location.fromJson(row['location'] as Map<String, dynamic>)
            : const Location(),
        registered: row['registered'] as bool?,
        program: row['program_id'] != null
            ? IdInfo(id: (row['program_id'] as num).toInt(), name: '')
            : null,
        grade: row['grade'] as String?,
      );

  String get displayName =>
      teamName == null || teamName!.isEmpty ? number : '$number · $teamName';
}
