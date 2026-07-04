import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../../reports/data/reports_repository.dart';

/// Port of the finance APIs: `finance-transactions`, `finance-categories`,
/// `daily-cash`, `budgets`, `vendors`, `vendor-invoices`.
class FinanceRepository {
  FinanceRepository(this._api);
  final ApiClient _api;

  /// The server's date-only format (`YYYY-MM-DD`), shared by the summary
  /// window, budget periods and daily-cash paths.
  static String _dateKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Inclusive end-of-day bound. The server parses date strings to midnight
  /// and compares `transactionDate <= end`, while transactions carry a real
  /// time of day — a date-only end bound would silently exclude the entire
  /// final day of every window.
  static String _endOfDayKey(DateTime d) => '${_dateKey(d)}T23:59:59.999';

  // ---- transactions ----
  Future<Paginated<FinanceTransaction>> listTransactions({
    int page = 1,
    TransactionType? type,
    String? categoryId,
  }) =>
      _api.getPaginated('/finance-transactions',
          query: {
            'page': page,
            'limit': 25,
            if (type != null) 'type': type.wire,
            if (categoryId != null) 'categoryId': categoryId,
          },
          parseItem: FinanceTransaction.fromJson);

  /// Income/expense totals for a window. The server 400s without both dates.
  Future<TransactionSummary> summary({
    required DateTime start,
    required DateTime end,
  }) =>
      _api.get<TransactionSummary>(
        '/finance-transactions/summary',
        query: {'startDate': _dateKey(start), 'endDate': _endOfDayKey(end)},
        parse: (d) => TransactionSummary.fromJson(d as Map<String, dynamic>),
      );

  Future<FinanceTransaction> createTransaction({
    required TransactionType type,
    required String categoryId,
    required double amount,
    required String description,
    DateTime? date,
    String? notes,
    String? vendor,
    String? invoiceNumber,
    PaymentMethod? paymentMethod,
    bool? isPaid,
  }) =>
      _api.post<FinanceTransaction>('/finance-transactions',
          body: {
            'type': type.wire,
            'categoryId': categoryId,
            'amount': amount,
            'description': description,
            'transactionDate': (date ?? DateTime.now()).toIso8601String(),
            if (notes != null && notes.isNotEmpty) 'notes': notes,
            if (vendor != null && vendor.isNotEmpty) 'vendor': vendor,
            if (invoiceNumber != null && invoiceNumber.isNotEmpty)
              'invoiceNumber': invoiceNumber,
            if (paymentMethod != null) 'paymentMethod': paymentMethod.wire,
            if (isPaid != null) 'isPaid': isPaid,
          },
          parse: (d) => FinanceTransaction.fromJson(d as Map<String, dynamic>));

  /// Partial update — send only the changed keys. Never send `type`; the
  /// server forbids changing a transaction's type.
  Future<FinanceTransaction> updateTransaction(
          String id, Map<String, dynamic> patch) =>
      _api.put<FinanceTransaction>('/finance-transactions/$id',
          body: patch,
          parse: (d) => FinanceTransaction.fromJson(d as Map<String, dynamic>));

  Future<void> deleteTransaction(String id) =>
      _api.delete('/finance-transactions/$id');

  // ---- categories ----
  Future<List<FinanceCategory>> categories() => _api.get<List<FinanceCategory>>(
        '/finance-categories',
        query: {'limit': 200},
        parse: (d) {
          // /finance-categories is paginated; unwrap either shape.
          if (d is List) {
            return d
                .whereType<Map<String, dynamic>>()
                .map(FinanceCategory.fromJson)
                .toList();
          }
          return const [];
        },
      );

  /// 409 when the name already exists (case-insensitive).
  Future<FinanceCategory> createCategory({
    required String name,
    required TransactionType type,
    String? parentCategory,
    String? description,
  }) =>
      _api.post<FinanceCategory>('/finance-categories',
          body: {
            'name': name,
            'type': type.wire,
            if (parentCategory != null) 'parentCategory': parentCategory,
            if (description != null && description.isNotEmpty)
              'description': description,
          },
          parse: (d) => FinanceCategory.fromJson(d as Map<String, dynamic>));

  /// Partial update — send only the changed keys (`name`, `parentCategory`,
  /// `description`, `isActive`; nullable keys accept explicit null to clear).
  Future<FinanceCategory> updateCategory(String id, Map<String, dynamic> patch) =>
      _api.put<FinanceCategory>('/finance-categories/$id',
          body: patch,
          parse: (d) => FinanceCategory.fromJson(d as Map<String, dynamic>));

  /// Deletes a category — or deactivates it when transactions reference it.
  /// Returns the server's message ("Category deleted" vs "Category
  /// deactivated") so the UI can say which actually happened.
  Future<String> deleteCategory(String id) async =>
      await _api.deleteWithMessage('/finance-categories/$id') ??
      'Category deleted';

  // ---- daily cash ----
  Future<DailyCashRecord?> today() => _api.get<DailyCashRecord?>(
        '/daily-cash/today',
        parse: (d) =>
            d is Map<String, dynamic> ? DailyCashRecord.fromJson(d) : null,
      );

  /// Reconciliation history, newest first.
  Future<Paginated<DailyCashRecord>> listDailyCash({int page = 1}) =>
      _api.getPaginated('/daily-cash',
          query: {'page': page, 'limit': 30},
          parseItem: DailyCashRecord.fromJson);

  /// Opens a day's record ("Start day"). 409 when the date already has one.
  Future<DailyCashRecord> createDailyCash({
    required DateTime recordDate,
    required double openingCash,
  }) =>
      _api.post<DailyCashRecord>('/daily-cash',
          body: {
            'recordDate': _dateKey(recordDate),
            'openingCash': openingCash,
          },
          parse: (d) => DailyCashRecord.fromJson(d as Map<String, dynamic>));

  /// Recomputes a day's POS/delivery/expense totals without reconciling.
  Future<DailyCashRecord> updateDailyCashTotals(String dateKey) =>
      _api.put<DailyCashRecord>('/daily-cash/$dateKey/update-totals',
          parse: (d) => DailyCashRecord.fromJson(d as Map<String, dynamic>));

  Future<DailyCashRecord> reconcile(String date, double actualCash, {String? notes}) =>
      _api.put<DailyCashRecord>('/daily-cash/$date/reconcile',
          body: {'actualCash': actualCash, if (notes != null) 'notes': notes},
          parse: (d) => DailyCashRecord.fromJson(d as Map<String, dynamic>));

  // ---- budgets ----
  /// Budget-vs-actual for one period. The server matches `periodStart`/
  /// `periodEnd` by EXACT equality, so callers must pass the same canonical
  /// calendar-month bounds the budgets were created with (see
  /// [budgetVsActualProvider]).
  Future<BudgetVsActualResult> budgetVsActual({
    required DateTime periodStart,
    required DateTime periodEnd,
  }) =>
      _api.get<BudgetVsActualResult>(
        '/budgets/vs-actual',
        query: {
          'periodStart': _dateKey(periodStart),
          'periodEnd': _endOfDayKey(periodEnd),
        },
        parse: (d) => BudgetVsActualResult.fromJson(d as Map<String, dynamic>),
      );

  /// 409 when the category already has a budget for the period.
  Future<Budget> createBudget({
    required String categoryId,
    required double budgetAmount,
    required DateTime periodStart,
    required DateTime periodEnd,
    String? notes,
  }) =>
      _api.post<Budget>('/budgets',
          body: {
            'categoryId': categoryId,
            'period': 'MONTHLY',
            'periodStart': _dateKey(periodStart),
            // Must serialize identically to [budgetVsActual]'s periodEnd —
            // the server matches budget periods by exact timestamp equality.
            'periodEnd': _endOfDayKey(periodEnd),
            'budgetAmount': budgetAmount,
            if (notes != null && notes.isNotEmpty) 'notes': notes,
          },
          parse: (d) => Budget.fromJson(d as Map<String, dynamic>));

  Future<Budget> updateBudget(String id, {double? budgetAmount, String? notes}) =>
      _api.put<Budget>('/budgets/$id',
          body: {
            if (budgetAmount != null) 'budgetAmount': budgetAmount,
            if (notes != null) 'notes': notes,
          },
          parse: (d) => Budget.fromJson(d as Map<String, dynamic>));

  Future<void> deleteBudget(String id) => _api.delete('/budgets/$id');

  // ---- vendors ----
  Future<Paginated<Vendor>> listVendors({int page = 1}) => _api.getPaginated(
        '/vendors',
        query: {'page': page, 'limit': 50},
        parseItem: Vendor.fromJson,
      );

  Future<Vendor> createVendor(
          {required String name, String? contactPerson, String? phone, String? email}) =>
      _api.post<Vendor>('/vendors',
          body: {
            'name': name,
            if (contactPerson != null && contactPerson.isNotEmpty)
              'contactPerson': contactPerson,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            if (email != null && email.isNotEmpty) 'email': email,
          },
          parse: (d) => Vendor.fromJson(d as Map<String, dynamic>));

  // ---- invoices ----
  Future<Paginated<VendorInvoice>> listInvoices({int page = 1}) =>
      _api.getPaginated('/vendor-invoices',
          query: {'page': page, 'limit': 50}, parseItem: VendorInvoice.fromJson);
}

final financeRepositoryProvider = Provider<FinanceRepository>(
  (ref) => FinanceRepository(ref.watch(apiClientProvider)),
);

/// Filters for the Expenses → Transactions list. Equality filters only
/// (`type`, `categoryId`) with the default `transactionDate desc` ordering —
/// exactly the query shapes the `finance_transactions` composite indexes
/// cover. autoDispose so the filters reset when the page unmounts.
final financeTransactionFiltersProvider = StateProvider.autoDispose<
    ({TransactionType? type, String? categoryId})>(
  (ref) => (type: null, categoryId: null),
);

final financeTransactionsProvider =
    FutureProvider.autoDispose<Paginated<FinanceTransaction>>((ref) {
  final filters = ref.watch(financeTransactionFiltersProvider);
  return ref
      .watch(financeRepositoryProvider)
      .listTransactions(type: filters.type, categoryId: filters.categoryId);
});

/// Month-to-date income/expense totals (the server requires a date window).
final financeSummaryProvider = FutureProvider.autoDispose<TransactionSummary>((ref) {
  final now = DateTime.now();
  return ref
      .watch(financeRepositoryProvider)
      .summary(start: DateTime(now.year, now.month, 1), end: now);
});
final financeCategoriesProvider =
    FutureProvider.autoDispose<List<FinanceCategory>>(
  (ref) => ref.watch(financeRepositoryProvider).categories(),
);
final dailyCashProvider = FutureProvider.autoDispose<DailyCashRecord?>(
  (ref) => ref.watch(financeRepositoryProvider).today(),
);

/// Daily-cash reconciliation history (`GET /daily-cash`), newest first.
final dailyCashRecordsProvider =
    FutureProvider.autoDispose<Paginated<DailyCashRecord>>(
  (ref) => ref.watch(financeRepositoryProvider).listDailyCash(),
);

// ---- expense report (P&L / breakdown) range ----

/// Window the expense report is scoped to (mirrors `ReportPeriod`, but only
/// the presets the report card offers).
enum ExpenseReportPeriod { thisMonth, lastMonth, ytd, custom }

/// The currently selected expense-report period.
final expenseReportPeriodProvider =
    StateProvider<ExpenseReportPeriod>((ref) => ExpenseReportPeriod.thisMonth);

/// Explicit window used when [expenseReportPeriodProvider] is `custom`. Null
/// until the user picks a range. Stored as a plain record so this data layer
/// needs no Flutter import (same idiom as `reportCustomRangeProvider`).
final expenseReportCustomRangeProvider =
    StateProvider<({DateTime start, DateTime end})?>((ref) => null);

/// Resolved start/end window for the selected [ExpenseReportPeriod].
final expenseReportRangeProvider =
    Provider.autoDispose<({DateTime start, DateTime end})>((ref) {
  final now = DateTime.now();
  switch (ref.watch(expenseReportPeriodProvider)) {
    case ExpenseReportPeriod.thisMonth:
      return (start: DateTime(now.year, now.month, 1), end: now);
    case ExpenseReportPeriod.lastMonth:
      return (
        start: DateTime(now.year, now.month - 1, 1),
        end: DateTime(now.year, now.month, 0),
      );
    case ExpenseReportPeriod.ytd:
      return (start: DateTime(now.year, 1, 1), end: now);
    case ExpenseReportPeriod.custom:
      final custom = ref.watch(expenseReportCustomRangeProvider);
      return (
        start: custom?.start ?? DateTime(now.year, now.month, 1),
        end: custom?.end ?? now,
      );
  }
});

/// P&L + per-category breakdown for the selected report window.
final expenseSummaryProvider =
    FutureProvider.autoDispose<TransactionSummary>((ref) {
  final r = ref.watch(expenseReportRangeProvider);
  return ref.watch(financeRepositoryProvider).summary(start: r.start, end: r.end);
});

/// POS sales revenue for the same window the Expenses report is scoped to, so
/// the P&L reflects real takings — not just manually logged finance income.
/// Summed from `/reports/sales/trends` (mirrors `salesSummaryProvider`).
final expensePosRevenueProvider =
    FutureProvider.autoDispose<double>((ref) async {
  final r = ref.watch(expenseReportRangeProvider);
  final rows =
      await ref.watch(reportsRepositoryProvider).salesTrends(r.start, r.end);
  var revenue = 0.0;
  for (final row in rows) {
    revenue += asDouble(row['revenue']);
  }
  return revenue;
});

// ---- budgets ----

/// First day of the month the Budgets page is showing. Keeping every query —
/// and every mobile-created budget — on canonical calendar-month boundaries
/// sidesteps the server's exact-equality period matching. autoDispose so it
/// re-defaults to the current month whenever the page is reopened (and can't
/// carry a stale month across a month rollover or a tenant switch).
final budgetsMonthProvider = StateProvider.autoDispose<DateTime>((ref) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, 1);
});

/// Budget-vs-actual for [budgetsMonthProvider]'s calendar month.
final budgetVsActualProvider =
    FutureProvider.autoDispose<BudgetVsActualResult>((ref) {
  final month = ref.watch(budgetsMonthProvider);
  return ref.watch(financeRepositoryProvider).budgetVsActual(
        periodStart: month,
        periodEnd: DateTime(month.year, month.month + 1, 0),
      );
});
final vendorsProvider = FutureProvider.autoDispose<Paginated<Vendor>>(
  (ref) => ref.watch(financeRepositoryProvider).listVendors(),
);
final vendorInvoicesProvider =
    FutureProvider.autoDispose<Paginated<VendorInvoice>>(
  (ref) => ref.watch(financeRepositoryProvider).listInvoices(),
);
