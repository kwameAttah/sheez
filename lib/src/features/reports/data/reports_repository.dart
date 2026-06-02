import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Port of the read-only `../client/src/api/reports.ts` endpoints. Report rows
/// are returned as decoded maps and rendered by the reports screen — the web
/// app likewise treats them as loosely-typed report data.
class ReportsRepository {
  ReportsRepository(this._api);
  final ApiClient _api;

  Map<String, dynamic> _range(DateTime start, DateTime end) => {
        'startDate': start.toIso8601String(),
        'endDate': end.toIso8601String(),
      };

  Future<List<Map<String, dynamic>>> _list(String path,
          [Map<String, dynamic>? query]) =>
      _api.get<List<Map<String, dynamic>>>(
        path,
        query: query,
        parse: (d) =>
            (d as List? ?? const []).whereType<Map<String, dynamic>>().toList(),
      );

  Future<List<Map<String, dynamic>>> salesByProduct(DateTime s, DateTime e) =>
      _list('/reports/sales/by-product', _range(s, e));

  Future<List<Map<String, dynamic>>> salesByCategory(DateTime s, DateTime e) =>
      _list('/reports/sales/by-category', _range(s, e));

  Future<List<Map<String, dynamic>>> paymentMethods(DateTime s, DateTime e) =>
      _list('/reports/sales/payment-methods', _range(s, e));

  Future<List<Map<String, dynamic>>> lowStock() =>
      _list('/reports/inventory/low-stock');

  Future<List<Map<String, dynamic>>> topCustomers(DateTime s, DateTime e) =>
      _list('/reports/customers/top', _range(s, e));
}

final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) => ReportsRepository(ref.watch(apiClientProvider)),
);

({DateTime start, DateTime end}) _defaultRange() {
  final end = DateTime.now();
  return (start: end.subtract(const Duration(days: 30)), end: end);
}

final salesByProductReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = _defaultRange();
  return ref.watch(reportsRepositoryProvider).salesByProduct(r.start, r.end);
});
final salesByCategoryReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = _defaultRange();
  return ref.watch(reportsRepositoryProvider).salesByCategory(r.start, r.end);
});
final paymentMethodsReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = _defaultRange();
  return ref.watch(reportsRepositoryProvider).paymentMethods(r.start, r.end);
});
final lowStockReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>(
  (ref) => ref.watch(reportsRepositoryProvider).lowStock(),
);
final topCustomersReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = _defaultRange();
  return ref.watch(reportsRepositoryProvider).topCustomers(r.start, r.end);
});
