import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/audit_log.dart';

/// Filters for the audit log list.
class AuditFilter {
  const AuditFilter({this.page = 1, this.category, this.action, this.userId});
  final int page;
  final String? category;
  final String? action;
  final String? userId;

  AuditFilter copyWith({
    int? page,
    Object? category = _keep,
    Object? action = _keep,
    Object? userId = _keep,
  }) =>
      AuditFilter(
        page: page ?? this.page,
        category: category == _keep ? this.category : category as String?,
        action: action == _keep ? this.action : action as String?,
        userId: userId == _keep ? this.userId : userId as String?,
      );

  static const _keep = Object();
}

/// Port of the admin `/audit` API (read) + `/audit/events` (client emit).
class AuditRepository {
  AuditRepository(this._api);
  final ApiClient _api;

  Future<Paginated<AuditEvent>> list(AuditFilter f) => _api.get<Paginated<AuditEvent>>(
        '/audit',
        query: {
          'page': f.page,
          'limit': 50,
          if (f.category != null) 'category': f.category,
          if (f.action != null) 'action': f.action,
          if (f.userId != null) 'userId': f.userId,
        },
        parse: (d) {
          final map = d as Map? ?? const {};
          final logs = (map['logs'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(AuditEvent.fromJson)
              .toList();
          final pag = map['pagination'] as Map<String, dynamic>?;
          return Paginated(
            items: logs,
            pagination: pag != null
                ? Pagination.fromJson(pag)
                : Pagination(
                    page: 1, limit: logs.length, total: logs.length, totalPages: 1),
          );
        },
      );

  /// Fire-and-forget client event (e.g. a page view). Never throws.
  Future<void> logClientEvent({
    required String action,
    required String category,
    Map<String, dynamic>? details,
  }) async {
    try {
      await _api.post<void>(
        '/audit/events',
        body: {
          'action': action,
          'category': category,
          if (details != null) 'details': details,
        },
        parse: (_) {},
      );
    } catch (_) {
      // best-effort
    }
  }
}

final auditRepositoryProvider = Provider<AuditRepository>(
  (ref) => AuditRepository(ref.watch(apiClientProvider)),
);

final auditFilterProvider =
    StateProvider.autoDispose<AuditFilter>((ref) => const AuditFilter());

final auditLogProvider = FutureProvider.autoDispose<Paginated<AuditEvent>>(
  (ref) => ref.watch(auditRepositoryProvider).list(ref.watch(auditFilterProvider)),
);
