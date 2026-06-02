import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/dashboard.dart';

/// Port of `../client/src/api/dashboard.ts`.
class DashboardRepository {
  DashboardRepository(this._api);
  final ApiClient _api;

  Future<DashboardStats> getStats() => _api.get<DashboardStats>(
        '/dashboard',
        parse: (d) => DashboardStats.fromJson(d as Map<String, dynamic>),
      );

  Future<List<SalesChartPoint>> getSalesChart({int days = 7}) =>
      _api.get<List<SalesChartPoint>>(
        '/dashboard/sales-chart',
        query: {'days': days},
        parse: (d) => asMapListDynamic(d).map(SalesChartPoint.fromJson).toList(),
      );

  Future<List<TopProduct>> getTopProducts({int limit = 5, int days = 30}) =>
      _api.get<List<TopProduct>>(
        '/dashboard/top-products',
        query: {'limit': limit, 'days': days},
        parse: (d) => asMapListDynamic(d).map(TopProduct.fromJson).toList(),
      );
}

List<Map<String, dynamic>> asMapListDynamic(dynamic v) =>
    v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

final dashboardRepositoryProvider = Provider<DashboardRepository>(
  (ref) => DashboardRepository(ref.watch(apiClientProvider)),
);

final dashboardStatsProvider = FutureProvider.autoDispose<DashboardStats>(
  (ref) => ref.watch(dashboardRepositoryProvider).getStats(),
);

final topProductsProvider = FutureProvider.autoDispose<List<TopProduct>>(
  (ref) => ref.watch(dashboardRepositoryProvider).getTopProducts(),
);
