/// Envelope helpers matching the backend's response shape:
///
/// ```json
/// { "success": true, "data": <T>, "message": "...", "errors": [...] }
/// ```
///
/// and the paginated variant:
///
/// ```json
/// { "success": true, "data": [<T>...], "pagination": { page, limit, total, totalPages } }
/// ```
library;

class Pagination {
  const Pagination({
    required this.page,
    required this.limit,
    required this.total,
    required this.totalPages,
  });

  final int page;
  final int limit;
  final int total;
  final int totalPages;

  bool get hasMore => page < totalPages;

  factory Pagination.fromJson(Map<String, dynamic> json) => Pagination(
        page: (json['page'] as num?)?.toInt() ?? 1,
        limit: (json['limit'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        totalPages: (json['totalPages'] as num?)?.toInt() ?? 1,
      );
}

/// A list page: items plus pagination metadata.
class Paginated<T> {
  const Paginated({required this.items, required this.pagination});

  final List<T> items;
  final Pagination pagination;
}
