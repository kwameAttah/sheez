import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/session.dart';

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

  /// `/reports/pre-orders/revenue` → `{ revenue, collected, outstanding, orders,
  /// cancelled, avgOrder }`. Pre-order revenue for the period (by delivery date).
  Future<PreOrderRevenue> preOrderRevenue(DateTime s, DateTime e) =>
      _api.get<PreOrderRevenue>(
        '/reports/pre-orders/revenue',
        query: _range(s, e),
        parse: (d) => PreOrderRevenue.fromJson(
            (d as Map<String, dynamic>?) ?? const {}),
      );

  /// `/reports/sales/payment-methods` returns an object `{ summary, trend }`
  /// (unlike the other endpoints, which return flat lists), so it needs its own
  /// parse — feeding it through [_list] would throw a cast error.
  Future<PaymentMethodsReport> paymentMethods(DateTime s, DateTime e) =>
      _api.get<PaymentMethodsReport>(
        '/reports/sales/payment-methods',
        query: _range(s, e),
        parse: (d) {
          final m = d as Map<String, dynamic>?;
          return PaymentMethodsReport(
            summary: asMapList(m?['summary']),
            trend: asMapList(m?['trend']),
          );
        },
      );

  Future<List<Map<String, dynamic>>> lowStock() =>
      _list('/reports/inventory/low-stock');

  /// `/reports/branch-comparison` → `{ startDate, endDate, rows: [...] }`.
  /// Each row: `{ branchId, branchName, branchCode, revenue, orders, avgOrder,
  /// voids }`. Tenant-wide (every branch), requires `branches.view_all`.
  Future<List<Map<String, dynamic>>> branchComparison(DateTime s, DateTime e) =>
      _api.get<List<Map<String, dynamic>>>(
        '/reports/branch-comparison',
        query: _range(s, e),
        parse: (d) => asMapList((d as Map<String, dynamic>?)?['rows']),
      );

  Future<List<Map<String, dynamic>>> topCustomers(DateTime s, DateTime e) =>
      _list('/reports/customers/top', _range(s, e));

  /// `/reports/sales/trends` returns `{ current, prior }`; we only need the
  /// `current` period rows (`{ period, revenue, count, avgOrder }`).
  Future<List<Map<String, dynamic>>> salesTrends(DateTime s, DateTime e) =>
      _api.get<List<Map<String, dynamic>>>(
        '/reports/sales/trends',
        query: _range(s, e),
        parse: (d) => asMapList((d as Map<String, dynamic>?)?['current']),
      );

  /// `/reports/kitchen/food-cost` → `{ totalIngredientCost, totalSalesRevenue,
  /// foodCostPercent, byIngredient: [{ingredientName, unit, totalCost,
  /// usageQuantity}] }`. Recipe-theoretical: what the sold dishes cost in
  /// ingredients vs what they sold for.
  Future<FoodCostReport> foodCost(DateTime s, DateTime e) =>
      _api.get<FoodCostReport>(
        '/reports/kitchen/food-cost',
        query: _range(s, e),
        parse: (d) {
          final m = d as Map<String, dynamic>?;
          return FoodCostReport(
            totalIngredientCost: asDouble(m?['totalIngredientCost']),
            totalSalesRevenue: asDouble(m?['totalSalesRevenue']),
            foodCostPercent: asDouble(m?['foodCostPercent']),
            byIngredient: asMapList(m?['byIngredient']),
          );
        },
      );

  /// `/reports/kitchen/waste` → `{ totalCost, totalLogs, byReason:
  /// [{reason, totalCost, count}], byIngredient: [...], trend: [...] }`.
  Future<WasteReport> waste(DateTime s, DateTime e) => _api.get<WasteReport>(
        '/reports/kitchen/waste',
        query: _range(s, e),
        parse: (d) {
          final m = d as Map<String, dynamic>?;
          return WasteReport(
            totalCost: asDouble(m?['totalCost']),
            totalLogs: asInt(m?['totalLogs']),
            byReason: asMapList(m?['byReason']),
            byIngredient: asMapList(m?['byIngredient']),
          );
        },
      );

  /// `/reports/sales/heatmap` returns `{ year, metric, days: [{date, value}] }`
  /// — one entry per calendar date for the whole [year].
  Future<List<Map<String, dynamic>>> salesHeatmap(int year, String metric) =>
      _api.get<List<Map<String, dynamic>>>(
        '/reports/sales/heatmap',
        query: {'year': year, 'metric': metric},
        parse: (d) => asMapList((d as Map<String, dynamic>?)?['days']),
      );

  /// Full shift / Z-report for one POS session — sales scoped by `sessionId`,
  /// so a shift that crosses midnight is reported as one unit.
  Future<SessionReport> sessionReport(String id) => _api.get<SessionReport>(
        '/reports/session/$id',
        parse: (d) => SessionReport.fromJson(d as Map<String, dynamic>),
      );

  /// Recent sessions for the session picker. Reuses the session-reconciliation
  /// endpoint (branch-scoped, `reports.view`-gated) over a wide default window
  /// so a shift that opened days ago still appears.
  Future<List<SessionListItem>> recentSessions() {
    final now = DateTime.now();
    final start = now.subtract(const Duration(days: 60));
    return _api.get<List<SessionListItem>>(
      '/reports/staff/session-reconciliation',
      query: {
        'startDate': start.toIso8601String(),
        'endDate': now.toIso8601String(),
      },
      parse: (d) => asMapList(d).map(SessionListItem.fromJson).toList(),
    );
  }
}

/// `{ summary, trend }` payload from `/reports/sales/payment-methods`.
class PaymentMethodsReport {
  const PaymentMethodsReport({required this.summary, required this.trend});

  /// One row per method: `{ method, total, count, percentage }`.
  final List<Map<String, dynamic>> summary;

  /// One row per period: `{ period, <method>: amount, ... }`.
  final List<Map<String, dynamic>> trend;
}

/// Kitchen food-cost report — recipe-theoretical ingredient cost vs sales.
class FoodCostReport {
  const FoodCostReport({
    required this.totalIngredientCost,
    required this.totalSalesRevenue,
    required this.foodCostPercent,
    required this.byIngredient,
  });

  final double totalIngredientCost;
  final double totalSalesRevenue;
  final double foodCostPercent;

  /// `{ ingredientName, unit, totalCost, usageQuantity }`, cost-descending.
  final List<Map<String, dynamic>> byIngredient;

  bool get isEmpty => totalSalesRevenue <= 0 && byIngredient.isEmpty;
}

/// Kitchen waste report — value of ingredients logged as waste.
class WasteReport {
  const WasteReport({
    required this.totalCost,
    required this.totalLogs,
    required this.byReason,
    required this.byIngredient,
  });

  final double totalCost;
  final int totalLogs;

  /// `{ reason, totalCost, count }`.
  final List<Map<String, dynamic>> byReason;

  /// `{ ingredientName, totalCost, count }`, cost-descending.
  final List<Map<String, dynamic>> byIngredient;

  bool get isEmpty => totalLogs == 0;
}

/// Totals for the selected period, derived from the sales-trends rows.
class SalesSummary {
  const SalesSummary({
    required this.revenue,
    required this.orders,
    required this.avgOrder,
  });

  final double revenue;
  final int orders;
  final double avgOrder;
}

/// Pre-order (link-only) revenue for the period, from
/// `/reports/pre-orders/revenue`. These are private delivery orders that never
/// become POS `sales`, so they're reported separately and added into the P&L.
class PreOrderRevenue {
  const PreOrderRevenue({
    required this.revenue,
    required this.collected,
    required this.outstanding,
    required this.orders,
    required this.cancelled,
    required this.avgOrder,
  });

  final double revenue;
  final double collected;
  final double outstanding;
  final int orders;
  final int cancelled;
  final double avgOrder;

  factory PreOrderRevenue.fromJson(Map<String, dynamic> j) => PreOrderRevenue(
        revenue: asDouble(j['revenue']),
        collected: asDouble(j['collected']),
        outstanding: asDouble(j['outstanding']),
        orders: asInt(j['orders']),
        cancelled: asInt(j['cancelled']),
        avgOrder: asDouble(j['avgOrder']),
      );

  static const empty = PreOrderRevenue(
    revenue: 0,
    collected: 0,
    outstanding: 0,
    orders: 0,
    cancelled: 0,
    avgOrder: 0,
  );
}

/// One row in the session picker, from `/reports/staff/session-reconciliation`.
/// `openedBy`/`closedBy` are resolved display names (strings), not refs.
class SessionListItem {
  const SessionListItem({
    required this.id,
    required this.sessionNumber,
    required this.status,
    required this.openedAt,
    required this.openedBy,
    required this.totalSales,
    required this.totalTransactions,
    this.closedAt,
    this.closedBy,
  });

  final String id;
  final String sessionNumber;
  final String status; // 'OPEN' | 'CLOSED'
  final DateTime openedAt;
  final String openedBy;
  final double totalSales;
  final int totalTransactions;
  final DateTime? closedAt;
  final String? closedBy;

  bool get isOpen => status == 'OPEN';

  factory SessionListItem.fromJson(Map<String, dynamic> j) => SessionListItem(
        id: (j['id'] ?? '').toString(),
        sessionNumber: (j['sessionNumber'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        openedAt: asDate(j['openedAt']),
        openedBy: (j['openedBy'] ?? '').toString(),
        totalSales: asDouble(j['totalSales']),
        totalTransactions: asInt(j['totalTransactions']),
        closedAt: asDateOrNull(j['closedAt']),
        closedBy: j['closedBy']?.toString(),
      );
}

/// Full shift / Z-report for one session, from `/reports/session/:id`.
/// Headline figures use the recomputed `summary` (voids excluded); the
/// [session]'s own `totalSales`/`totalTransactions` counters are secondary
/// (never decremented on void) and used only for cash reconciliation context.
class SessionReport {
  const SessionReport({
    required this.session,
    required this.revenue,
    required this.orders,
    required this.avgOrder,
    required this.voidedCount,
    required this.topProducts,
    required this.byCategory,
    required this.paymentMethods,
  });

  final POSSession session;
  final double revenue;
  final int orders;
  final double avgOrder;
  final int voidedCount;
  final List<Map<String, dynamic>> topProducts;
  final List<Map<String, dynamic>> byCategory;
  final List<Map<String, dynamic>> paymentMethods;

  factory SessionReport.fromJson(Map<String, dynamic> j) {
    final summary = (j['summary'] as Map<String, dynamic>?) ?? const {};
    return SessionReport(
      session: POSSession.fromJson(j['session'] as Map<String, dynamic>),
      revenue: asDouble(summary['revenue']),
      orders: asInt(summary['orders']),
      avgOrder: asDouble(summary['avgOrder']),
      voidedCount: asInt(summary['voidedCount']),
      topProducts: asMapList(j['topProducts']),
      byCategory: asMapList(j['byCategory']),
      paymentMethods: asMapList(j['paymentMethods']),
    );
  }
}

/// One calendar month of daily order counts for the busiest-days heatmap.
class MonthHeatmap {
  const MonthHeatmap({
    required this.month,
    required this.values,
    required this.max,
    required this.firstInRangeDay,
    required this.lastInRangeDay,
    required this.canPrev,
    required this.canNext,
  });

  /// First day of the month being shown.
  final DateTime month;

  /// Day-of-month → order count, for days inside the report range only.
  final Map<int, double> values;
  final double max;

  /// Days outside `[firstInRangeDay, lastInRangeDay]` fall outside the
  /// selected report range (e.g. the rest of the current month) and render
  /// disabled. The range is contiguous, so two bounds are enough.
  final int firstInRangeDay;
  final int lastInRangeDay;

  /// Whether the month pager can move within the report range.
  final bool canPrev;
  final bool canNext;

  int get daysInMonth => DateTime(month.year, month.month + 1, 0).day;

  /// Day with the highest count, or null when the month has no orders.
  int? get busiestDay {
    int? day;
    var best = 0.0;
    values.forEach((d, v) {
      if (v > best) {
        best = v;
        day = d;
      }
    });
    return day;
  }
}

final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) => ReportsRepository(ref.watch(apiClientProvider)),
);

/// Period the reports screen is scoped to. `session` is not a calendar window —
/// it scopes the report to one POS shift (which may cross midnight); the data
/// comes from [sessionReportProvider], not the date-range providers.
enum ReportPeriod { day, month, year, allTime, custom, session }

/// The currently selected report period (drives every date-based provider).
/// Defaults to `month` — the closest calendar equivalent to the old
/// hard-coded "last 30 days" window.
final reportPeriodProvider =
    StateProvider<ReportPeriod>((ref) => ReportPeriod.month);

/// Explicit start/end window used when [reportPeriodProvider] is
/// [ReportPeriod.custom]. Null until the user picks a range. Stored as a plain
/// record so this data layer needs no Flutter import; the UI converts the
/// picked `DateTimeRange`.
final reportCustomRangeProvider =
    StateProvider<({DateTime start, DateTime end})?>((ref) => null);

/// Session selected when [reportPeriodProvider] is [ReportPeriod.session].
/// Holds the session id (drives the report fetch) and a display label. Null
/// until the user picks one from the session picker.
final reportSelectedSessionProvider =
    StateProvider<({String id, String label})?>((ref) => null);

/// Calendar-period date range. `day` = since midnight today, `month` = since
/// the 1st, `year` = since Jan 1, `allTime` = everything, `custom` = the
/// [custom] window (whole days, end-inclusive).
({DateTime start, DateTime end}) rangeFor(ReportPeriod p,
    [({DateTime start, DateTime end})? custom]) {
  final now = DateTime.now();
  if (p == ReportPeriod.custom) {
    final s = custom?.start ?? DateTime(now.year, now.month, now.day);
    final e = custom?.end ?? now;
    return (
      start: DateTime(s.year, s.month, s.day),
      end: DateTime(e.year, e.month, e.day, 23, 59, 59),
    );
  }
  final start = switch (p) {
    ReportPeriod.day => DateTime(now.year, now.month, now.day),
    ReportPeriod.month => DateTime(now.year, now.month, 1),
    ReportPeriod.year => DateTime(now.year, 1, 1),
    ReportPeriod.allTime => DateTime(2000),
    ReportPeriod.custom => DateTime(now.year, now.month, now.day),
    // session never uses the calendar range (the session view reads
    // sessionReportProvider); this case only keeps the switch exhaustive.
    ReportPeriod.session => DateTime(now.year, now.month, now.day),
  };
  return (start: start, end: now);
}

final salesByProductReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).salesByProduct(r.start, r.end);
});
final salesByCategoryReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).salesByCategory(r.start, r.end);
});
final paymentMethodsReportProvider =
    FutureProvider.autoDispose<PaymentMethodsReport>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).paymentMethods(r.start, r.end);
});
final lowStockReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>(
  (ref) => ref.watch(reportsRepositoryProvider).lowStock(),
);
final branchComparisonReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).branchComparison(r.start, r.end);
});
final topCustomersReportProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).topCustomers(r.start, r.end);
});
final foodCostReportProvider =
    FutureProvider.autoDispose<FoodCostReport>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).foodCost(r.start, r.end);
});
final wasteReportProvider = FutureProvider.autoDispose<WasteReport>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).waste(r.start, r.end);
});

/// Period totals (revenue / orders / avg order) summed from the trend rows.
final salesSummaryProvider =
    FutureProvider.autoDispose<SalesSummary>((ref) async {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  final rows = await ref.watch(reportsRepositoryProvider).salesTrends(r.start, r.end);
  var revenue = 0.0;
  var orders = 0;
  for (final row in rows) {
    revenue += asDouble(row['revenue']);
    orders += asInt(row['count']);
  }
  return SalesSummary(
    revenue: revenue,
    orders: orders,
    avgOrder: orders > 0 ? revenue / orders : 0,
  );
});

/// Pre-order revenue for the selected period — surfaced on the Performance
/// report so the P&L reflects link-only pre-orders (which never become sales).
final preOrderRevenueProvider =
    FutureProvider.autoDispose<PreOrderRevenue>((ref) {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  return ref.watch(reportsRepositoryProvider).preOrderRevenue(r.start, r.end);
});

/// Month the busiest-days calendar is paged to (null = the last month of the
/// current report range). Clamped into the range by [monthHeatmapProvider],
/// so a stale pick survives a range change harmlessly.
final heatmapMonthOverrideProvider =
    StateProvider.autoDispose<DateTime?>((ref) => null);

/// Daily order counts for one calendar month of the selected period.
///
/// Reuses the year-scoped `/reports/sales/heatmap` endpoint, fetching the year
/// of the month being shown — so paging into a previous year works. Days are
/// filtered to the report range. The store runs in Ghana (UTC+0, no DST), so
/// the server's UTC dates map cleanly onto local calendar days.
final monthHeatmapProvider =
    FutureProvider.autoDispose<MonthHeatmap>((ref) async {
  final r = rangeFor(ref.watch(reportPeriodProvider), ref.watch(reportCustomRangeProvider));
  DateTime monthOf(DateTime d) => DateTime(d.year, d.month, 1);
  final minMonth = monthOf(r.start);
  final maxMonth = monthOf(r.end);
  var month = monthOf(ref.watch(heatmapMonthOverrideProvider) ?? maxMonth);
  if (month.isBefore(minMonth)) month = minMonth;
  if (month.isAfter(maxMonth)) month = maxMonth;

  final days = await ref
      .watch(reportsRepositoryProvider)
      .salesHeatmap(month.year, 'count');
  final values = <int, double>{};
  for (final day in days) {
    final date = asDateOrNull(day['date']);
    if (date == null || date.year != month.year || date.month != month.month) {
      continue;
    }
    if (date.isBefore(DateTime(r.start.year, r.start.month, r.start.day)) ||
        date.isAfter(r.end)) {
      continue;
    }
    values[date.day] = (values[date.day] ?? 0) + asDouble(day['value']);
  }
  final max = values.values.fold<double>(0, (m, v) => v > m ? v : m);
  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  return MonthHeatmap(
    month: month,
    values: values,
    max: max,
    firstInRangeDay: month == minMonth ? r.start.day : 1,
    lastInRangeDay: month == maxMonth ? r.end.day : daysInMonth,
    canPrev: month.isAfter(minMonth),
    canNext: month.isBefore(maxMonth),
  );
});

/// Recent sessions for the session picker (bottom sheet).
final recentSessionsProvider =
    FutureProvider.autoDispose<List<SessionListItem>>(
  (ref) => ref.watch(reportsRepositoryProvider).recentSessions(),
);

/// Full shift / Z-report for the session in [reportSelectedSessionProvider].
/// The session view guards on a null selection before watching this, so the
/// thrown state is never surfaced in practice.
final sessionReportProvider =
    FutureProvider.autoDispose<SessionReport>((ref) {
  final sel = ref.watch(reportSelectedSessionProvider);
  if (sel == null) {
    throw StateError('No session selected');
  }
  return ref.watch(reportsRepositoryProvider).sessionReport(sel.id);
});
