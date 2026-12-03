import 'event.dart';
import 'team.dart';

/// A saved team or event. The full API payload is snapshotted in `data` so
/// saved items render instantly without refetching.
class Favorite {
  final String kind; // 'team' | 'event'
  final int refId;
  final Map<String, dynamic> data;
  final DateTime? createdAt;

  const Favorite({
    required this.kind,
    required this.refId,
    this.data = const {},
    this.createdAt,
  });

  factory Favorite.fromRow(Map<String, dynamic> row) => Favorite(
        kind: row['kind'] as String? ?? '',
        refId: (row['ref_id'] as num?)?.toInt() ?? 0,
        data: row['data'] is Map<String, dynamic>
            ? row['data'] as Map<String, dynamic>
            : const {},
        createdAt: DateTime.tryParse(row['created_at'] as String? ?? ''),
      );

  String get key => '$kind:$refId';

  Team? get asTeam => kind == 'team' && data.isNotEmpty
      ? Team.fromJson(data)
      : null;

  VexEvent? get asEvent => kind == 'event' && data.isNotEmpty
      ? VexEvent.fromJson(data)
      : null;
}
