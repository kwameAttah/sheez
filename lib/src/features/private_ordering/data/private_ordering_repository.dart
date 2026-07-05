import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';

/// One private (link-only) pre-ordering link, trimmed to what the Daily Menus
/// admin needs (id, display name, active flag). Ported from the `PrivateLink`
/// shape in `../client/src/api/private-orders.ts`.
class PrivateLinkSummary {
  const PrivateLinkSummary({
    required this.id,
    required this.name,
    required this.isActive,
  });

  final String id;
  final String name;
  final bool isActive;

  factory PrivateLinkSummary.fromJson(Map<String, dynamic> json) =>
      PrivateLinkSummary(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
      );
}

/// Admin API for the private (link-only) pre-ordering module. Only the two
/// endpoints the Daily Menus page needs are ported — listing links and copying
/// one week of day menus onto another. Port of `../client/src/api/
/// private-orders.ts` (`listLinks` + `duplicateWeek`).
class PrivateOrderingRepository {
  PrivateOrderingRepository(this._api);
  final ApiClient _api;

  Future<List<PrivateLinkSummary>> listLinks() =>
      _api.get<List<PrivateLinkSummary>>(
        '/private-ordering/links',
        parse: (d) => (d as List)
            .map((e) => PrivateLinkSummary.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// Copy a link's 7 date overrides (each day's open/closed state, cutoffs and
  /// dish menu) from one week onto another. Both week-starts must be Sundays in
  /// `YYYY-MM-DD`. Returns the number of days copied.
  Future<int> duplicateWeek(
    String linkId,
    String fromWeekStart,
    String toWeekStart,
  ) =>
      _api.post<int>(
        '/private-ordering/links/$linkId/overrides/duplicate',
        body: {'fromWeekStart': fromWeekStart, 'toWeekStart': toWeekStart},
        parse: (d) => asInt((d as Map<String, dynamic>)['copied']),
      );
}

final privateOrderingRepositoryProvider = Provider<PrivateOrderingRepository>(
  (ref) => PrivateOrderingRepository(ref.watch(apiClientProvider)),
);

final privateLinksProvider =
    FutureProvider.autoDispose<List<PrivateLinkSummary>>(
  (ref) => ref.watch(privateOrderingRepositoryProvider).listLinks(),
);
