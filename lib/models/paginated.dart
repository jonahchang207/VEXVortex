/// Pagination envelope used by every list endpoint of the VEX Events API.
class PageMeta {
  final int currentPage;
  final int lastPage;
  final int perPage;
  final int total;

  const PageMeta({
    this.currentPage = 1,
    this.lastPage = 1,
    this.perPage = 25,
    this.total = 0,
  });

  factory PageMeta.fromJson(Map<String, dynamic> json) => PageMeta(
        currentPage: (json['current_page'] as num?)?.toInt() ?? 1,
        lastPage: (json['last_page'] as num?)?.toInt() ?? 1,
        perPage: (json['per_page'] as num?)?.toInt() ?? 25,
        total: (json['total'] as num?)?.toInt() ?? 0,
      );

  bool get hasMore => currentPage < lastPage;
}

class Paginated<T> {
  final PageMeta meta;
  final List<T> data;

  const Paginated({required this.meta, required this.data});

  factory Paginated.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) itemParser,
  ) {
    final rawList = json['data'] as List? ?? const [];
    return Paginated(
      meta: json['meta'] is Map<String, dynamic>
          ? PageMeta.fromJson(json['meta'] as Map<String, dynamic>)
          : const PageMeta(),
      data: rawList
          .whereType<Map<String, dynamic>>()
          .map(itemParser)
          .toList(growable: false),
    );
  }
}
