import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';

/// Port of the finance APIs: `finance-transactions`, `finance-categories`,
/// `daily-cash`, `budgets`, `vendors`, `vendor-invoices`.
class FinanceRepository {
  FinanceRepository(this._api);
  final ApiClient _api;

  // ---- transactions ----
  Future<Paginated<FinanceTransaction>> listTransactions({int page = 1}) =>
      _api.getPaginated('/finance-transactions',
          query: {'page': page, 'limit': 25},
          parseItem: FinanceTransaction.fromJson);

  Future<TransactionSummary> summary() => _api.get<TransactionSummary>(
        '/finance-transactions/summary',
        parse: (d) => TransactionSummary.fromJson(d as Map<String, dynamic>),
      );

  Future<FinanceTransaction> createTransaction({
    required TransactionType type,
    required String categoryId,
    required double amount,
    required String description,
    DateTime? date,
  }) =>
      _api.post<FinanceTransaction>('/finance-transactions',
          body: {
            'type': type.wire,
            'categoryId': categoryId,
            'amount': amount,
            'description': description,
            'transactionDate': (date ?? DateTime.now()).toIso8601String(),
          },
          parse: (d) => FinanceTransaction.fromJson(d as Map<String, dynamic>));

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

  // ---- daily cash ----
  Future<DailyCashRecord?> today() => _api.get<DailyCashRecord?>(
        '/daily-cash/today',
        parse: (d) =>
            d is Map<String, dynamic> ? DailyCashRecord.fromJson(d) : null,
      );

  Future<DailyCashRecord> reconcile(String date, double actualCash, {String? notes}) =>
      _api.put<DailyCashRecord>('/daily-cash/$date/reconcile',
          body: {'actualCash': actualCash, if (notes != null) 'varianceNotes': notes},
          parse: (d) => DailyCashRecord.fromJson(d as Map<String, dynamic>));

  // ---- budgets ----
  Future<List<BudgetVsActual>> budgetVsActual() => _api.get<List<BudgetVsActual>>(
        '/budgets/vs-actual',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BudgetVsActual.fromJson)
            .toList(),
      );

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

final financeTransactionsProvider =
    FutureProvider.autoDispose<Paginated<FinanceTransaction>>(
  (ref) => ref.watch(financeRepositoryProvider).listTransactions(),
);
final financeSummaryProvider = FutureProvider.autoDispose<TransactionSummary>(
  (ref) => ref.watch(financeRepositoryProvider).summary(),
);
final financeCategoriesProvider =
    FutureProvider.autoDispose<List<FinanceCategory>>(
  (ref) => ref.watch(financeRepositoryProvider).categories(),
);
final dailyCashProvider = FutureProvider.autoDispose<DailyCashRecord?>(
  (ref) => ref.watch(financeRepositoryProvider).today(),
);
final budgetVsActualProvider =
    FutureProvider.autoDispose<List<BudgetVsActual>>(
  (ref) => ref.watch(financeRepositoryProvider).budgetVsActual(),
);
final vendorsProvider = FutureProvider.autoDispose<Paginated<Vendor>>(
  (ref) => ref.watch(financeRepositoryProvider).listVendors(),
);
final vendorInvoicesProvider =
    FutureProvider.autoDispose<Paginated<VendorInvoice>>(
  (ref) => ref.watch(financeRepositoryProvider).listInvoices(),
);
