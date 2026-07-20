import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../auth/application/auth_controller.dart';
import 'store_credit_models.dart';

/// Admin access to the customer store-credit ledger (`/api/store-credit`).
class StoreCreditRepository {
  StoreCreditRepository(this._api);
  final ApiClient _api;

  Future<Paginated<StoreCreditEntry>> list({
    String? status,
    String? customerId,
    int page = 1,
    int limit = 50,
  }) =>
      _api.getPaginated<StoreCreditEntry>(
        '/store-credit',
        query: {
          if (status != null) 'status': status,
          if (customerId != null) 'customerId': customerId,
          'page': page,
          'limit': limit,
        },
        parseItem: StoreCreditEntry.fromJson,
      );

  Future<StoreCreditSummary> summary() => _api.get<StoreCreditSummary>(
        '/store-credit/summary',
        parse: (d) => StoreCreditSummary.fromJson(d as Map<String, dynamic>),
      );

  /// Mark an issued credit as used/served (optionally noting where it was spent).
  Future<StoreCreditEntry> markRedeemed(String id, {String? note}) =>
      _api.post<StoreCreditEntry>(
        '/store-credit/$id/redeem',
        body: {if (note != null && note.trim().isNotEmpty) 'note': note.trim()},
        parse: (d) => StoreCreditEntry.fromJson(d as Map<String, dynamic>),
      );

  /// Manually grant credit to a customer (e.g. a staff-cancelled public order).
  Future<StoreCreditEntry> grant({
    required String customerId,
    required double amount,
    String? reason,
    String? orderNumber,
  }) =>
      _api.post<StoreCreditEntry>(
        '/store-credit/grant',
        body: {
          'customerId': customerId,
          'amount': amount,
          if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
          if (orderNumber != null) 'orderNumber': orderNumber,
        },
        parse: (d) => StoreCreditEntry.fromJson(d as Map<String, dynamic>),
      );
}

final storeCreditRepositoryProvider = Provider<StoreCreditRepository>(
  (ref) => StoreCreditRepository(ref.watch(apiClientProvider)),
);

/// The store-credit ledger for a given status filter ('OUTSTANDING' / 'REDEEMED'
/// / null for all). Auto-disposes so switching tabs refetches fresh.
final storeCreditListProvider = FutureProvider.autoDispose
    .family<Paginated<StoreCreditEntry>, String?>((ref, status) {
  ref.watch(currentTenantIdProvider);
  return ref.watch(storeCreditRepositoryProvider).list(status: status, limit: 100);
});

final storeCreditSummaryProvider =
    FutureProvider.autoDispose<StoreCreditSummary>((ref) {
  ref.watch(currentTenantIdProvider);
  return ref.watch(storeCreditRepositoryProvider).summary();
});
