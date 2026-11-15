import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/accounting.dart';

/// `/api/accounting/*` — the double-entry ledger. Every route is behind the
/// `finance_accounting` platform feature (server 403s without it).
class AccountingRepository {
  AccountingRepository(this._api);
  final ApiClient _api;

  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String periodKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

  Future<AccountingStatus> status() => _api.get(
    '/accounting/status',
    parse: (d) => AccountingStatus.fromJson(d as Map<String, dynamic>),
  );

  Future<void> setup(String startDate) =>
      _api.post('/accounting/setup', body: {'startDate': startDate}, parse: (_) {});

  Future<AccountingSettings> settings() => _api.get(
    '/accounting/settings',
    parse: (d) => AccountingSettings.fromJson(d as Map<String, dynamic>),
  );

  Future<AccountingSettings> updateSettings(Map<String, dynamic> patch) => _api.put(
    '/accounting/settings',
    body: patch,
    parse: (d) => AccountingSettings.fromJson(d as Map<String, dynamic>),
  );

  Future<Map<String, dynamic>> sync() =>
      _api.post('/accounting/sync', parse: (d) => (d as Map<String, dynamic>? ?? const {}));

  Future<List<LedgerException>> exceptions() => _api.get(
    '/accounting/exceptions',
    parse: (d) => asList(d).map(LedgerException.fromJson).toList(),
  );

  Future<List<LedgerAccount>> accounts() => _api.get(
    '/accounting/accounts',
    parse: (d) => asList(d).map(LedgerAccount.fromJson).toList(),
  );

  Future<void> createAccount({
    required String code,
    required String name,
    required String type,
    required String group,
    bool isContra = false,
  }) => _api.post(
    '/accounting/accounts',
    body: {'code': code, 'name': name, 'type': type, 'group': group, 'isContra': isContra},
    parse: (_) {},
  );

  Future<void> updateAccount(String code, Map<String, dynamic> patch) =>
      _api.put('/accounting/accounts/$code', body: patch, parse: (_) {});

  Future<void> deleteAccount(String code) => _api.delete('/accounting/accounts/$code');

  Future<List<LedgerPeriod>> periods() =>
      _api.get('/accounting/periods', parse: (d) => asList(d).map(LedgerPeriod.fromJson).toList());

  Future<void> periodAction(String period, String action, {String? reason}) => _api.post(
    '/accounting/periods/$period/$action',
    body: {if (reason != null) 'reason': reason},
    parse: (_) {},
  );

  Future<Paginated<Journal>> journals({
    required String from,
    required String to,
    String? source,
    String? status,
    String? q,
    int page = 1,
  }) => _api.getPaginated(
    '/accounting/journals',
    query: {
      'from': from,
      'to': to,
      if (source != null) 'source': source,
      if (status != null) 'status': status,
      if (q != null && q.isNotEmpty) 'q': q,
      'page': page,
      'limit': 50,
    },
    parseItem: Journal.fromJson,
  );

  Future<Journal> journal(String id) => _api.get(
    '/accounting/journals/$id',
    parse: (d) => Journal.fromJson(d as Map<String, dynamic>),
  );

  Future<Journal> createJournal({
    required String date,
    required String memo,
    required String reason,
    required List<Map<String, dynamic>> lines,
  }) => _api.post(
    '/accounting/journals',
    body: {'date': date, 'memo': memo, 'reason': reason, 'lines': lines},
    parse: (d) => Journal.fromJson(d as Map<String, dynamic>),
  );

  Future<Journal> reverse(String id, {required String reason, String? date}) => _api.post(
    '/accounting/journals/$id/reverse',
    body: {'reason': reason, if (date != null) 'date': date},
    parse: (d) => Journal.fromJson(d as Map<String, dynamic>),
  );

  Future<List<Journal>> approvals() =>
      _api.get('/accounting/approvals', parse: (d) => asList(d).map(Journal.fromJson).toList());

  Future<void> approve(String id) => _api.post('/accounting/journals/$id/approve', parse: (_) {});

  Future<void> reject(String id, String comment) =>
      _api.post('/accounting/journals/$id/reject', body: {'comment': comment}, parse: (_) {});

  Future<TrialBalance> trialBalance({required String from, required String to}) => _api.get(
    '/accounting/trial-balance',
    query: {'from': from, 'to': to},
    parse: (d) => TrialBalance.fromJson(d as Map<String, dynamic>),
  );

  Future<Uint8List> trialBalanceCsv({required String from, required String to}) =>
      _api.getBytes('/accounting/trial-balance', query: {'from': from, 'to': to, 'format': 'csv'});

  Future<GeneralLedger> generalLedger({
    required String account,
    required String from,
    required String to,
  }) => _api.get(
    '/accounting/ledger',
    query: {'account': account, 'from': from, 'to': to},
    parse: (d) => GeneralLedger.fromJson(d as Map<String, dynamic>),
  );

  // ── Supplier bills (existing vendor-invoice API; posted by the sweep) ──

  Future<List<SupplierBill>> bills() async {
    final page = await _api.getPaginated(
      '/vendor-invoices',
      query: {'page': 1, 'limit': 200},
      parseItem: SupplierBill.fromJson,
    );
    return page.items;
  }

  Future<SupplierBill> bill(String id) => _api.get(
    '/vendor-invoices/$id',
    parse: (d) => SupplierBill.fromJson(d as Map<String, dynamic>),
  );

  Future<SupplierAging> supplierAging() => _api.get(
    '/vendor-invoices/aging',
    parse: (d) => SupplierAging.fromJson(d as Map<String, dynamic>),
  );

  Future<List<BillSupplier>> suppliers() async {
    final page = await _api.getPaginated(
      '/vendors',
      query: {'page': 1, 'limit': 200},
      parseItem: BillSupplier.fromJson,
    );
    return page.items;
  }

  Future<BillSupplier> createSupplier(String name, {String? phone}) => _api.post(
    '/vendors',
    body: {'name': name, if (phone != null && phone.isNotEmpty) 'phone': phone},
    parse: (d) => BillSupplier.fromJson(d as Map<String, dynamic>),
  );

  /// Amounts go over the wire as decimal cedis (the vendor-invoice API's
  /// format); the server converts them back to pesewas by string, not float.
  Future<SupplierBill> createBill({
    required String supplierId,
    required String invoiceNumber,
    required DateTime invoiceDate,
    required DateTime dueDate,
    required List<({String description, double quantity, int unitPriceCents, String? categoryId})>
    lines,
    required int taxCents,
    String? notes,
  }) => _api.post(
    '/vendor-invoices',
    body: {
      'vendorId': supplierId,
      'invoiceNumber': invoiceNumber,
      'invoiceDate': dateKey(invoiceDate),
      'dueDate': dateKey(dueDate),
      'items': [
        for (final l in lines)
          {
            'description': l.description,
            'quantity': l.quantity,
            'unitPrice': l.unitPriceCents / 100,
            if (l.categoryId != null) 'categoryId': l.categoryId,
          },
      ],
      'taxAmount': taxCents / 100,
      if (notes != null && notes.isNotEmpty) 'notes': notes,
    },
    parse: (d) => SupplierBill.fromJson(d as Map<String, dynamic>),
  );

  Future<SupplierBill> payBill(
    String id, {
    required int amountCents,
    required String method,
    String? reference,
  }) => _api.post(
    '/vendor-invoices/$id/payments',
    body: {
      'amount': amountCents / 100,
      'paymentMethod': method,
      if (reference != null && reference.isNotEmpty) 'reference': reference,
    },
    parse: (d) => SupplierBill.fromJson(d as Map<String, dynamic>),
  );

  Future<StockValueReport> stockReport() => _api.get(
    '/accounting/stock',
    parse: (d) => StockValueReport.fromJson(d as Map<String, dynamic>),
  );

  Future<Map<String, dynamic>> enableStockTracking() =>
      _api.post('/accounting/stock/enable', parse: (d) => (d as Map<String, dynamic>? ?? const {}));

  /// Meal programmes in the books: `{available, enabled, startAt}`.
  Future<Map<String, dynamic>> mealPostingStatus() =>
      _api.get('/accounting/meal-programmes', parse: (d) => (d as Map<String, dynamic>? ?? const {}));

  Future<Map<String, dynamic>> enableMealPosting() =>
      _api.post('/accounting/meal-programmes/enable', parse: (d) => (d as Map<String, dynamic>? ?? const {}));

  static List<Map<String, dynamic>> asList(dynamic d) =>
      d is List ? d.whereType<Map<String, dynamic>>().toList() : const [];
}

final accountingRepositoryProvider = Provider<AccountingRepository>(
  (ref) => AccountingRepository(ref.watch(apiClientProvider)),
);

final accountingStatusProvider = FutureProvider.autoDispose<AccountingStatus>(
  (ref) => ref.watch(accountingRepositoryProvider).status(),
);

final ledgerAccountsProvider = FutureProvider.autoDispose<List<LedgerAccount>>(
  (ref) => ref.watch(accountingRepositoryProvider).accounts(),
);

final ledgerExceptionsProvider = FutureProvider.autoDispose<List<LedgerException>>(
  (ref) => ref.watch(accountingRepositoryProvider).exceptions(),
);

final ledgerPeriodsProvider = FutureProvider.autoDispose<List<LedgerPeriod>>(
  (ref) => ref.watch(accountingRepositoryProvider).periods(),
);

final ledgerApprovalsProvider = FutureProvider.autoDispose<List<Journal>>(
  (ref) => ref.watch(accountingRepositoryProvider).approvals(),
);

final accountingSettingsProvider = FutureProvider.autoDispose<AccountingSettings>(
  (ref) => ref.watch(accountingRepositoryProvider).settings(),
);

/// Drop every cached ledger view after a write (post, approve, close…).
void invalidateLedger(WidgetRef ref) {
  ref.invalidate(accountingStatusProvider);
  ref.invalidate(ledgerAccountsProvider);
  ref.invalidate(ledgerExceptionsProvider);
  ref.invalidate(ledgerPeriodsProvider);
  ref.invalidate(ledgerApprovalsProvider);
  ref.invalidate(accountingSettingsProvider);
  ref.invalidate(supplierBillsProvider);
  ref.invalidate(supplierAgingProvider);
  ref.invalidate(stockValueProvider);
}

final supplierBillsProvider = FutureProvider.autoDispose<List<SupplierBill>>(
  (ref) => ref.watch(accountingRepositoryProvider).bills(),
);

final supplierAgingProvider = FutureProvider.autoDispose<SupplierAging>(
  (ref) => ref.watch(accountingRepositoryProvider).supplierAging(),
);

final billSuppliersProvider = FutureProvider.autoDispose<List<BillSupplier>>(
  (ref) => ref.watch(accountingRepositoryProvider).suppliers(),
);

final stockValueProvider = FutureProvider.autoDispose<StockValueReport>(
  (ref) => ref.watch(accountingRepositoryProvider).stockReport(),
);

final mealPostingStatusProvider = FutureProvider.autoDispose<Map<String, dynamic>>(
  (ref) => ref.watch(accountingRepositoryProvider).mealPostingStatus(),
);
