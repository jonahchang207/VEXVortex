import '../utils/date_helpers.dart';
import 'id_info.dart';

class AllianceTeam {
  final IdInfo team;
  final bool? sitting;

  const AllianceTeam({required this.team, this.sitting});

  factory AllianceTeam.fromJson(Map<String, dynamic> json) => AllianceTeam(
        team: json['team'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['team'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        sitting: json['sitting'] as bool?,
      );

  Map<String, dynamic> toJson() =>
      {'team': team.toJson(), 'sitting': sitting};
}

class Alliance {
  final String color; // 'red' | 'blue'
  final int? score;
  final List<AllianceTeam> teams;

  const Alliance({required this.color, this.score, this.teams = const []});

  factory Alliance.fromJson(Map<String, dynamic> json) => Alliance(
        color: json['color'] as String? ?? '',
        score: (json['score'] as num?)?.toInt(),
        teams: (json['teams'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(AllianceTeam.fromJson)
            .toList(growable: false),
      );

  Map<String, dynamic> toJson() => {
        'color': color,
        'score': score,
        'teams': teams.map((t) => t.toJson()).toList(),
      };
}

class VexMatch {
  final int id;
  final IdInfo event;
  final IdInfo division;
  final int round;
  final int instance;
  final int matchnum;
  final DateTime? scheduled;
  final DateTime? started;
  final String? field;
  final bool scored;
  final String name;
  final List<Alliance> alliances;

  const VexMatch({
    required this.id,
    required this.event,
    required this.division,
    required this.round,
    required this.instance,
    required this.matchnum,
    this.scheduled,
    this.started,
    this.field,
    required this.scored,
    required this.name,
    this.alliances = const [],
  });

  factory VexMatch.fromJson(Map<String, dynamic> json) => VexMatch(
        id: (json['id'] as num?)?.toInt() ?? 0,
        event: json['event'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['event'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        division: json['division'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['division'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        round: (json['round'] as num?)?.toInt() ?? 0,
        instance: (json['instance'] as num?)?.toInt() ?? 0,
        matchnum: (json['matchnum'] as num?)?.toInt() ?? 0,
        scheduled: DateHelpers.tryParse(json['scheduled']),
        started: DateHelpers.tryParse(json['started']),
        field: json['field'] as String?,
        scored: json['scored'] as bool? ?? false,
        name: json['name'] as String? ?? '',
        alliances: (json['alliances'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Alliance.fromJson)
            .toList(growable: false),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'event': event.toJson(),
        'division': division.toJson(),
        'round': round,
        'instance': instance,
        'matchnum': matchnum,
        'scheduled': scheduled?.toIso8601String(),
        'started': started?.toIso8601String(),
        'field': field,
        'scored': scored,
        'name': name,
        'alliances': alliances.map((a) => a.toJson()).toList(),
      };

  /// Parse a Supabase `event_matches` row back into the API shape.
  factory VexMatch.fromSupabaseRow(Map<String, dynamic> row) => VexMatch(
        id: (row['id'] as num?)?.toInt() ?? 0,
        event: IdInfo(id: (row['event_id'] as num?)?.toInt() ?? 0, name: ''),
        division:
            IdInfo(id: (row['division_id'] as num?)?.toInt() ?? 0, name: ''),
        round: (row['round'] as num?)?.toInt() ?? 0,
        instance: (row['instance'] as num?)?.toInt() ?? 0,
        matchnum: (row['matchnum'] as num?)?.toInt() ?? 0,
        scheduled: DateHelpers.tryParse(row['scheduled']),
        started: DateHelpers.tryParse(row['started']),
        field: row['field'] as String?,
        scored: row['scored'] as bool? ?? false,
        name: row['name'] as String? ?? '',
        alliances: (row['alliances'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Alliance.fromJson)
            .toList(growable: false),
      );

  Map<String, dynamic> toSupabaseRow() => {
        'id': id,
        'event_id': event.id == 0 ? null : event.id,
        'division_id': division.id == 0 ? null : division.id,
        'round': round,
        'instance': instance,
        'matchnum': matchnum,
        'scheduled': scheduled?.toIso8601String(),
        'started': started?.toIso8601String(),
        'field': field,
        'scored': scored,
        'name': name,
        'alliances': alliances.map((a) => a.toJson()).toList(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  /// Whether this match has a real result. The API's `scored` flag is
  /// unreliable (events.vex.com returns false on finished matches), so a
  /// match also counts as played when both alliance scores exist and the
  /// match either started or has points on the board.
  bool get hasResult {
    if (scored) return true;
    final r = red?.score, b = blue?.score;
    if (r == null || b == null) return false;
    return started != null || r + b > 0;
  }

  Alliance? get red =>
      alliances.where((a) => a.color == 'red').cast<Alliance?>().firstWhere(
            (a) => true,
            orElse: () => null,
          );

  Alliance? get blue =>
      alliances.where((a) => a.color == 'blue').cast<Alliance?>().firstWhere(
            (a) => true,
            orElse: () => null,
          );

  bool involvesTeam(int teamId) => alliances
      .any((a) => a.teams.any((t) => t.team.id == teamId));

  /// Which alliance color a team plays on, or null.
  String? allianceOf(int teamId) {
    for (final a in alliances) {
      if (a.teams.any((t) => t.team.id == teamId)) return a.color;
    }
    return null;
  }

  /// Win/loss/tie from the perspective of [teamId]; null if unscored.
  String? resultFor(int teamId) {
    if (!hasResult) return null;
    final mine = allianceOf(teamId);
    if (mine == null) return null;
    final r = red?.score, b = blue?.score;
    if (r == null || b == null) return null;
    if (r == b) return 'T';
    final redWon = r > b;
    return (mine == 'red') == redWon ? 'W' : 'L';
  }

  static const Map<int, String> roundNames = {
    1: 'Practice',
    2: 'Qualification',
    3: 'Quarterfinal',
    4: 'Semifinal',
    5: 'Final',
    6: 'Round of 16',
  };

  String get roundLabel => roundNames[round] ?? 'Round $round';

  /// The board code for this match: Q11, P2, QF1-1, SF2-1, F1-2, R16 3-1.
  String get shortCode => switch (round) {
        1 => 'P$matchnum',
        2 => 'Q$matchnum',
        3 => 'QF$instance-$matchnum',
        4 => 'SF$instance-$matchnum',
        5 => 'F$instance-$matchnum',
        6 => 'R16 $instance-$matchnum',
        _ => name,
      };

  /// When the bracket stage is played: practice, quals, then eliminations
  /// from the widest round inwards. The API's round codes are NOT in play
  /// order (Round of 16 is 6, after the Final's 5), so never sort by them.
  int get stageOrder => switch (round) {
        1 => 0, // practice
        2 => 1, // qualification
        10 => 2, // round of 128
        9 => 3, // round of 64
        8 => 4, // round of 32
        6 => 5, // round of 16
        3 => 6, // quarterfinal
        4 => 7, // semifinal
        5 => 8, // final
        _ => 9,
      };

  /// Play order: stage, then match number, then bracket slot (an elim
  /// round plays every bracket's game 1 before any game 2). Never the clock:
  /// a league replays matches on later nights, so `started` disagrees with
  /// the schedule, and mixing the two scrambles the list. Use this for every
  /// match list — mirror reads come back in arbitrary row order.
  static int chronological(VexMatch a, VexMatch b) {
    final stage = a.stageOrder.compareTo(b.stageOrder);
    if (stage != 0) return stage;
    final num = a.matchnum.compareTo(b.matchnum);
    if (num != 0) return num;
    final slot = a.instance.compareTo(b.instance);
    return slot != 0 ? slot : a.id.compareTo(b.id);
  }

  /// True only for qualification matches — the ONLY matches a skill rating
  /// may learn from.
  ///
  /// Practice matches (round 1) are scrimmages whose scores mean nothing.
  /// Elimination matches (rounds 3+) are worse than useless for rating:
  /// alliances are hand-picked rather than randomly assigned, and the same
  /// alliance replays the same opponents, so TrueSkill counts one correlated
  /// outcome as several independent pieces of evidence and over-updates.
  /// Rating quals only is both the statistically defensible choice and the
  /// VEX-community convention (OPR/CCWM/EPA are all quals-only here).
  bool get isQualification => round == 2;
}
