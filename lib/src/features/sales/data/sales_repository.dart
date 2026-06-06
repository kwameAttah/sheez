import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/sale.dart';

class SalesFilters {
  const SalesFilters({this.startDate, this.endDate, this.isVoided, this.page = 1, this.limit = 25});
  final DateTime? startDate;
  final DateTime? endDate;
  final bool? isVoided;
  final int page;
  final int limit;

  Map<String, dynamic> toQuery() => {
        if (startDate != null) 'startDate': startDate!.toIso8601String(),
        if (endDate != null) 'endDate': endDate!.toIso8601String(),
        if (isVoided != null) 'isVoided': isVoided.toString(),
        'page': page,
        'limit': limit,
      };
}

/// Aggregate totals for the selected window, from `GET /api/sales/summary`.
/// The backend scopes this to the caller's own sales unless they're ADMIN/MANAGER
/// (voided sales are excluded server-side).
class SalesStats {
  const SalesStats({
    required this.revenue,
    required this.transactions,
    required this.avgSale,
    required this.discount,
    required this.tax,
    required this.subtotal,
  });

  final double revenue;
  final int transactions;
  final double avgSale;
  final double discount;
  final double tax;
  final double subtotal;

  factory SalesStats.fromJson(Map<String, dynamic> json) => SalesStats(
        revenue: asDouble(json['totalSales']),
        transactions: asInt(json['transactionCount']),
        avgSale: asDouble(json['averageSale']),
        discount: asDouble(json['totalDiscount']),
        tax: asDouble(json['totalTax']),
        subtotal: asDouble(json['subtotal']),
      );
}

/// Port of `../client/src/api/sales.ts`.
class SalesRepository {
  SalesRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Sale>> list(SalesFilters filters) => _api.getPaginated(
        '/sales',
        query: filters.toQuery(),
        parseItem: Sale.fromJson,
      );

  Future<SalesStats> summary({DateTime? startDate, DateTime? endDate}) =>
      _api.get<SalesStats>(
        '/sales/summary',
        query: {
          if (startDate != null) 'startDate': startDate.toIso8601String(),
          if (endDate != null) 'endDate': endDate.toIso8601String(),
        },
        parse: (d) => SalesStats.fromJson(d as Map<String, dynamic>),
      );

  Future<Sale> getById(String id) => _api.get<Sale>(
        '/sales/$id',
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );

  Future<Sale> voidSale(String id, String reason) => _api.post<Sale>(
        '/sales/$id/void',
        body: {'reason': reason},
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );
}

final salesRepositoryProvider = Provider<SalesRepository>(
  (ref) => SalesRepository(ref.watch(apiClientProvider)),
);

/// Date window the Sales screen is scoped to.
enum SalesPeriod { today, week, month, custom }

/// Filter + pagination state for the Sales screen.
class SalesQuery {
  const SalesQuery({
    this.period = SalesPeriod.today,
    this.customStart,
    this.customEnd,
    this.page = 1,
  });

  final SalesPeriod period;
  final DateTime? customStart;
  final DateTime? customEnd;
  final int page;

  SalesQuery copyWith({
    SalesPeriod? period,
    DateTime? customStart,
    DateTime? customEnd,
    int? page,
  }) =>
      SalesQuery(
        period: period ?? this.period,
        customStart: customStart ?? this.customStart,
        customEnd: customEnd ?? this.customEnd,
        page: page ?? this.page,
      );
}

/// Resolves a [SalesQuery] to a concrete date range. `week` starts on Monday;
/// `custom` runs from the start day's midnight to the end day's last second.
({DateTime start, DateTime end}) salesRangeFor(SalesQuery q) {
  final now = DateTime.now();
  final midnight = DateTime(now.year, now.month, now.day);
  switch (q.period) {
    case SalesPeriod.today:
      return (start: midnight, end: now);
    case SalesPeriod.week:
      return (start: midnight.subtract(Duration(days: now.weekday - 1)), end: now);
    case SalesPeriod.month:
      return (start: DateTime(now.year, now.month, 1), end: now);
    case SalesPeriod.custom:
      final s = q.customStart ?? midnight;
      final e = q.customEnd ?? now;
      return (
        start: DateTime(s.year, s.month, s.day),
        end: DateTime(e.year, e.month, e.day, 23, 59, 59),
      );
  }
}

/// Current filter/pagination selection for the Sales screen. Kept alive across
/// navigations (like the reports period) so the chosen window persists.
final salesQueryProvider = StateProvider<SalesQuery>((ref) => const SalesQuery());

/// The sales list for the selected window + page.
///
/// Kept under this exact name because `checkout_sheet` and `sync_controller`
/// invalidate it after a sale/sync to refresh the list.
final salesListProvider = FutureProvider.autoDispose<Paginated<Sale>>((ref) {
  final q = ref.watch(salesQueryProvider);
  final r = salesRangeFor(q);
  return ref.watch(salesRepositoryProvider).list(
        SalesFilters(startDate: r.start, endDate: r.end, page: q.page),
      );
});

/// Aggregate stats for the selected window. Depends only on the range-defining
/// fields (not `page`), so paging through the list doesn't refetch the stats.
final salesStatsProvider = FutureProvider.autoDispose<SalesStats>((ref) {
  final sel = ref.watch(
    salesQueryProvider.select((q) => (q.period, q.customStart, q.customEnd)),
  );
  final r = salesRangeFor(
    SalesQuery(period: sel.$1, customStart: sel.$2, customEnd: sel.$3),
  );
  return ref
      .watch(salesRepositoryProvider)
      .summary(startDate: r.start, endDate: r.end);
});
