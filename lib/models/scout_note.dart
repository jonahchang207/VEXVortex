/// Scouting: a group of scouts (one team's members) and the notes they keep
/// on other VEX teams. Shared through Supabase when signed in to a group
/// (`deploy/migrations/0002_scouting.sql`); kept on the device otherwise.
library;

class ScoutGroup {
  final String id;
  final String name;

  /// Shared with teammates to join; only members can read it.
  final String joinCode;

  const ScoutGroup({required this.id, required this.name, required this.joinCode});

  factory ScoutGroup.fromRow(Map<String, dynamic> row) => ScoutGroup(
        id: row['id'] as String,
        name: row['name'] as String? ?? '',
        joinCode: row['join_code'] as String? ?? '',
      );
}

class ScoutNote {
  /// A database uuid, or `local-…` for a note kept on this device.
  final String id;
  final int teamId;
  final String teamNumber;
  final int? eventId;

  /// The author's user id (null for local notes) and a display name.
  final String? author;
  final String authorName;
  final String body;
  final List<String> tags;

  /// 1–5, or null when the scout didn't rate.
  final int? rating;
  final DateTime updatedAt;

  const ScoutNote({
    required this.id,
    required this.teamId,
    required this.teamNumber,
    this.eventId,
    this.author,
    this.authorName = '',
    this.body = '',
    this.tags = const [],
    this.rating,
    required this.updatedAt,
  });

  bool get isLocal => id.startsWith('local-');

  /// Tags a scout can tick in one tap; free text covers the rest.
  static const quickTags = [
    'Strong auton',
    'Fast drive',
    'Good driver',
    'Consistent',
    'Plays defense',
    'Endgame',
    'Mechanical issues',
    'Connection issues',
  ];

  factory ScoutNote.fromRow(Map<String, dynamic> row) => ScoutNote(
        id: row['id'] as String,
        teamId: (row['team_id'] as num).toInt(),
        teamNumber: row['team_number'] as String? ?? '',
        eventId: (row['event_id'] as num?)?.toInt(),
        author: row['author'] as String?,
        authorName: row['author_name'] as String? ?? '',
        body: row['body'] as String? ?? '',
        tags: [for (final t in (row['tags'] as List? ?? const [])) '$t'],
        rating: (row['rating'] as num?)?.toInt(),
        updatedAt: DateTime.tryParse(row['updated_at'] as String? ?? '') ??
            DateTime.now(),
      );

  /// The columns a write sends (the server fills id, author and created_at).
  Map<String, dynamic> toRow(String groupId) => {
        'group_id': groupId,
        'team_id': teamId,
        'team_number': teamNumber,
        'event_id': eventId,
        'author_name': authorName,
        'body': body,
        'tags': tags,
        'rating': rating,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  /// Local storage keeps the full note.
  Map<String, dynamic> toJson() => {
        'id': id,
        'team_id': teamId,
        'team_number': teamNumber,
        'event_id': eventId,
        'author_name': authorName,
        'body': body,
        'tags': tags,
        'rating': rating,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  ScoutNote copyWith({
    String? id,
    String? author,
    String? body,
    List<String>? tags,
    int? Function()? rating,
    int? Function()? eventId,
    DateTime? updatedAt,
  }) =>
      ScoutNote(
        id: id ?? this.id,
        teamId: teamId,
        teamNumber: teamNumber,
        eventId: eventId == null ? this.eventId : eventId(),
        author: author ?? this.author,
        authorName: authorName,
        body: body ?? this.body,
        tags: tags ?? this.tags,
        rating: rating == null ? this.rating : rating(),
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// What the scouts think of one team, for a row badge.
class ScoutSummary {
  final int notes;

  /// Mean of the rated notes, or null when none were rated.
  final double? rating;

  /// The most-used tags, most common first.
  final List<String> topTags;

  const ScoutSummary({required this.notes, this.rating, this.topTags = const []});

  static ScoutSummary? of(Iterable<ScoutNote> notes) {
    final list = notes.toList();
    if (list.isEmpty) return null;
    final rated = [for (final n in list) ?n.rating];
    final counts = <String, int>{};
    for (final n in list) {
      for (final t in n.tags) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    final tags = counts.keys.toList()
      ..sort((a, b) {
        final c = counts[b]!.compareTo(counts[a]!);
        return c != 0 ? c : a.compareTo(b);
      });
    return ScoutSummary(
      notes: list.length,
      rating: rated.isEmpty ? null : rated.reduce((a, b) => a + b) / rated.length,
      topTags: tags.take(3).toList(),
    );
  }
}
