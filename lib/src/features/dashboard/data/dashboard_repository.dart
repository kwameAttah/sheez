import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/dashboard.dart';
import '../../../models/setup_status.dart';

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

  /// Detail behind the "Today's sales" / "Transactions" cards. Guarded by the
  /// same `dashboard.sales_today` key as the cards themselves, so any role that
  /// can see the figure can open what's behind it.
  Future<DashboardTodayBreakdown> getTodayBreakdown() =>
      _api.get<DashboardTodayBreakdown>(
        '/dashboard/today',
        parse: (d) =>
            DashboardTodayBreakdown.fromJson(d as Map<String, dynamic>),
      );

  /// Detail behind the "This week" card (`dashboard.sales_trends`).
  Future<DashboardWeekBreakdown> getWeekBreakdown() =>
      _api.get<DashboardWeekBreakdown>(
        '/dashboard/week',
        parse: (d) => DashboardWeekBreakdown.fromJson(d as Map<String, dynamic>),
      );

  /// Detail behind the "Low stock" card (`dashboard.low_stock`).
  Future<DashboardLowStock> getLowStock() => _api.get<DashboardLowStock>(
        '/dashboard/low-stock',
        parse: (d) => DashboardLowStock.fromJson(d as Map<String, dynamic>),
      );

  Future<List<TopProduct>> getTopProducts({int limit = 5, int days = 30}) =>
      _api.get<List<TopProduct>>(
        '/dashboard/top-products',
        query: {'limit': limit, 'days': days},
        parse: (d) => asMapListDynamic(d).map(TopProduct.fromJson).toList(),
      );

  /// The store's onboarding progress, owner-visible items only (staff-only
  /// steps like the billing line are filtered server-side). Powers the
  /// dashboard's getting-started card; admin-gated on the server.
  Future<SetupStatus> getSetupStatus() => _api.get<SetupStatus>(
        '/setup-status',
        parse: (d) => SetupStatus.fromJson(d as Map<String, dynamic>),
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

// Stat-card drill-downs. autoDispose so each one is fetched when its sheet
// opens and dropped when it closes — the dashboard itself must stay a single
// request, and these are the detail nobody has asked for until they tap.
final todayBreakdownProvider =
    FutureProvider.autoDispose<DashboardTodayBreakdown>(
  (ref) => ref.watch(dashboardRepositoryProvider).getTodayBreakdown(),
);

final weekBreakdownProvider = FutureProvider.autoDispose<DashboardWeekBreakdown>(
  (ref) => ref.watch(dashboardRepositoryProvider).getWeekBreakdown(),
);

final lowStockDetailProvider = FutureProvider.autoDispose<DashboardLowStock>(
  (ref) => ref.watch(dashboardRepositoryProvider).getLowStock(),
);

/// Fails soft by design: the getting-started card renders nothing while this
/// loads or errors — a broken checklist must never break the dashboard.
final setupStatusProvider = FutureProvider.autoDispose<SetupStatus>(
  (ref) => ref.watch(dashboardRepositoryProvider).getSetupStatus(),
);

/// Session-scoped dismissal of the getting-started card. No persistence
/// needed: the card retires itself for good once the required items complete.
final gettingStartedDismissedProvider = StateProvider<bool>((_) => false);
