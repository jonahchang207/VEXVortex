import '../utils/date_helpers.dart';
import 'id_info.dart';

class VexEvent {
  final int id;
  final String sku;
  final String name;
  final DateTime? start;
  final DateTime? end;
  final IdInfo season;
  final IdInfo program;
  final Location location;
  final List<Division> divisions;
  final String? level;
  final bool? ongoing;
  final bool? awardsFinalized;
  final String? eventType;

  const VexEvent({
    required this.id,
    required this.sku,
    required this.name,
    this.start,
    this.end,
    required this.season,
    required this.program,
    required this.location,
    this.divisions = const [],
    this.level,
    this.ongoing,
    this.awardsFinalized,
    this.eventType,
  });

  factory VexEvent.fromJson(Map<String, dynamic> json) => VexEvent(
        id: (json['id'] as num?)?.toInt() ?? 0,
        sku: json['sku'] as String? ?? '',
        name: json['name'] as String? ?? 'Unnamed Event',
        start: DateHelpers.tryParse(json['start']),
        end: DateHelpers.tryParse(json['end']),
        season: json['season'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['season'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        program: json['program'] is Map<String, dynamic>
            ? IdInfo.fromJson(json['program'] as Map<String, dynamic>)
            : const IdInfo(id: 0, name: ''),
        location: json['location'] is Map<String, dynamic>
            ? Location.fromJson(json['location'] as Map<String, dynamic>)
            : const Location(),
        divisions: (json['divisions'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Division.fromJson)
            .toList(growable: false),
        level: json['level'] as String?,
        ongoing: json['ongoing'] as bool?,
        awardsFinalized: json['awards_finalized'] as bool?,
        eventType: json['event_type'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'sku': sku,
        'name': name,
        'start': start?.toIso8601String(),
        'end': end?.toIso8601String(),
        'season': season.toJson(),
        'program': program.toJson(),
        'location': location.toJson(),
        'divisions': divisions.map((d) => d.toJson()).toList(),
        'level': level,
        'ongoing': ongoing,
        'awards_finalized': awardsFinalized,
        'event_type': eventType,
      };

  /// Row shape for the Supabase `events` table.
  Map<String, dynamic> toSupabaseRow() => {
        'id': id,
        'sku': sku,
        'name': name,
        'start': start?.toIso8601String(),
        'end': end?.toIso8601String(),
        'season_id': season.id == 0 ? null : season.id,
        'program_id': program.id == 0 ? null : program.id,
        'location': location.toJson(),
        'divisions': divisions.map((d) => d.toJson()).toList(),
        'level': level,
        'ongoing': ongoing,
        'awards_finalized': awardsFinalized,
        'event_type': eventType,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  /// Best-effort parse of a Supabase `events` row back into the API shape.
  factory VexEvent.fromSupabaseRow(Map<String, dynamic> row) => VexEvent(
        id: (row['id'] as num?)?.toInt() ?? 0,
        sku: row['sku'] as String? ?? '',
        name: row['name'] as String? ?? 'Unnamed Event',
        start: DateHelpers.tryParse(row['start']),
        end: DateHelpers.tryParse(row['end']),
        season: IdInfo(id: (row['season_id'] as num?)?.toInt() ?? 0, name: ''),
        program:
            IdInfo(id: (row['program_id'] as num?)?.toInt() ?? 0, name: ''),
        location: row['location'] is Map<String, dynamic>
            ? Location.fromJson(row['location'] as Map<String, dynamic>)
            : const Location(),
        divisions: (row['divisions'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Division.fromJson)
            .toList(growable: false),
        level: row['level'] as String?,
        ongoing: row['ongoing'] as bool?,
        awardsFinalized: row['awards_finalized'] as bool?,
        eventType: row['event_type'] as String?,
      );

  bool get isToday => DateHelpers.isToday(start, end);

  bool get isUpcoming =>
      start != null && start!.toLocal().isAfter(DateTime.now());

  bool get isPast {
    final e = (end ?? start)?.toLocal();
    if (e == null) return false;
    final endOfDay = DateTime(e.year, e.month, e.day, 23, 59, 59);
    return endOfDay.isBefore(DateTime.now());
  }

  String get dateLabel => DateHelpers.eventRange(start, end);

  /// Longer than a weekend — a league or a season-long series, which is
  /// "on" for weeks but only plays on some of those days.
  bool get isMultiWeek {
    final s = start, e = end;
    if (s == null || e == null) return false;
    return e.difference(s).inDays > 3;
  }

  /// Where the event sits relative to today: 0 on now, 1 upcoming,
  /// 2 finished, 3 undated.
  int get timePhase {
    if (isToday) return 0;
    if (isPast) return 2;
    return start == null ? 3 : 1;
  }

  /// The one time order for lists of events: what's on now, then upcoming
  /// soonest first, then finished most recent first, then anything undated.
  /// A total order (ties fall back to name, then id) so a list never
  /// reshuffles between rebuilds.
  static int byTime(VexEvent a, VexEvent b) {
    final phase = a.timePhase.compareTo(b.timePhase);
    if (phase != 0) return phase;
    if (a.timePhase == 2) {
      final ae = a.end ?? a.start, be = b.end ?? b.start;
      if (ae != null && be != null && ae != be) return be.compareTo(ae);
    } else {
      final as = a.start, bs = b.start;
      if (as != null && bs != null && as != bs) return as.compareTo(bs);
    }
    final name = a.name.compareTo(b.name);
    return name != 0 ? name : a.id.compareTo(b.id);
  }
}
