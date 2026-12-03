import '../utils/date_helpers.dart';
import 'id_info.dart';

class Season {
  final int id;
  final String name;
  final IdInfo? program;
  final DateTime? start;
  final DateTime? end;
  final int? yearsStart;
  final int? yearsEnd;

  const Season({
    required this.id,
    required this.name,
    this.program,
    this.start,
    this.end,
    this.yearsStart,
    this.yearsEnd,
  });

  factory Season.fromJson(Map<String, dynamic> json) => Season(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
        program: json['program'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['program'] as Map<String, dynamic>)
            : null,
        start: DateHelpers.tryParse(json['start']),
        end: DateHelpers.tryParse(json['end']),
        yearsStart: (json['years_start'] as num?)?.toInt(),
        yearsEnd: (json['years_end'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'program': program?.toJson(),
        'start': start?.toIso8601String(),
        'end': end?.toIso8601String(),
        'years_start': yearsStart,
        'years_end': yearsEnd,
      };

  /// Row shape for the Supabase `seasons` table. Stores the concatenated
  /// display name ("Override"), not the API's long-form name.
  Map<String, dynamic> toSupabaseRow() => {
        'id': id,
        'name': shortName,
        'program_id': program?.id ?? 0,
        'start': start?.toIso8601String(),
        'end': end?.toIso8601String(),
        'years': yearsStart == null ? null : '$yearsStart-$yearsEnd',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  /// Parse a Supabase `seasons` row. The row stores the short display name
  /// ("Override") and the year range as text ("2026-2027").
  factory Season.fromSupabaseRow(Map<String, dynamic> row) {
    final years = (row['years'] as String? ?? '')
        .split('-')
        .map((y) => int.tryParse(y.trim()))
        .toList();
    final programId = (row['program_id'] as num?)?.toInt();
    return Season(
      id: (row['id'] as num?)?.toInt() ?? 0,
      name: row['name'] as String? ?? '',
      program: programId == null ? null : IdInfo(id: programId, name: ''),
      start: DateHelpers.tryParse(row['start']),
      end: DateHelpers.tryParse(row['end']),
      yearsStart: years.isNotEmpty ? years.first : null,
      yearsEnd: years.length > 1 ? years[1] : null,
    );
  }

  /// Game name only: "V5RC 2026-2027: Override" → "Override".
  ///
  /// The API's season names carry the program and year range, which the UI
  /// already shows elsewhere. Take what follows the last colon; if a season
  /// has no colon, strip year ranges / program phrases and use what's left.
  String get shortName {
    final idx = name.lastIndexOf(':');
    if (idx != -1 && idx < name.length - 1) {
      final tail = name.substring(idx + 1).trim();
      if (tail.isNotEmpty) return tail;
    }
    var n = name
        .replaceAll(RegExp(r'\b20\d{2}\s*-\s*(20)?\d{2}\b'), '')
        .replaceAll(
          RegExp(r'VEX\s*(V5|IQ|U|AI)?\s*(Robotics)?\s*(Competition)?',
              caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\b(V5RC|VRC|VIQRC|VIQC|VURC|VEXU|VAIRC)\b'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return n.isEmpty ? name : n;
  }

  /// "2026–2027", when the API provides the year range.
  String? get yearsLabel =>
      yearsStart == null ? null : '$yearsStart–${yearsEnd ?? yearsStart! + 1}';

  bool get isActive {
    final now = DateTime.now();
    return start != null &&
        end != null &&
        now.isAfter(start!.toLocal()) &&
        now.isBefore(end!.toLocal());
  }
}
