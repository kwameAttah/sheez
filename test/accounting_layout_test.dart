import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/accounting/data/accounting_repository.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/accounting_overview_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/accounting_settings_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/approvals_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/bill_editor_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/supplier_bills_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/stock_value_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/chart_of_accounts_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/general_ledger_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/journal_editor_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/journals_page.dart';
import 'package:foodbase_mobile/src/features/accounting/presentation/trial_balance_page.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/categories/data/categories_repository.dart';
import 'package:foodbase_mobile/src/features/finance/data/finance_repository.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/models/accounting.dart';

/// Every Accounting screen renders at 360 px (the PRD's smallest phone, T17)
/// and at desktop width without a layout overflow — Flutter fails the test on
/// any RenderFlex overflow. Data is a realistic small restaurant's books with
/// long names and large figures, the shapes that overflow in practice.

final _accounts = [
  for (final a in [
    ['1000', 'Cash on hand (till)', 'ASSET', 'Cash and bank', 'CASH_ON_HAND'],
    ['1130', 'Online payments clearing (Paystack)', 'ASSET', 'Cash and bank', 'ONLINE_CLEARING'],
    ['2100', 'Output VAT and levies', 'LIABILITY', 'Taxes', 'TAX_OUTPUT'],
    ['3000', "Owner's capital", 'EQUITY', 'Equity', null],
    ['4000', 'Food sales', 'REVENUE', 'Revenue', 'REVENUE_FOOD'],
    ['6800', 'Cash over and short', 'EXPENSE', 'Other expenses', 'CASH_OVER_SHORT'],
  ])
    LedgerAccount(
      code: a[0]!, name: a[1]!, type: a[2]!, group: a[3]!, isContra: false,
      normalSide: a[2] == 'ASSET' || a[2] == 'EXPENSE' ? 'DEBIT' : 'CREDIT',
      systemKey: a[4], isActive: true, hasPostings: true,
    ),
];

Map<String, dynamic> _journalJson(String id, String status, String source) => {
      'id': id,
      'number': 'JNL-0001$id',
      'date': '2026-11-03',
      'status': status,
      'source': source,
      'sourceRef': 'RCP-20261103-0001',
      'memo': 'Till close 20261103-001: short by 10.00 — a long description that wraps onto two lines',
      'reason': 'Counted twice, still short',
      'lines': [
        {'accountCode': '6800', 'accountName': 'Cash over and short', 'debitCents': 123456789, 'creditCents': 0},
        {'accountCode': '1000', 'accountName': 'Cash on hand (till)', 'debitCents': 0, 'creditCents': 123456789},
      ],
      'totalCents': 123456789,
      'createdById': 'system',
      'createdByName': 'FoodBase (automatic)',
      'createdAt': '2026-11-03T10:00:00Z',
      'meta': {'countedCashCents': 99000, 'expectedCashCents': 100000, 'differenceCents': -1000, 'posExpectedCashCents': 95000},
    };

final _settingsJson = {
  'initialized': true,
  'startDate': '2026-10-01',
  'limits': {'journalApprovalThresholdCents': 100000, 'backdateDays': 31, 'tillToleranceCents': 500},
  'receiptAccounts': {'CASH': '1000', 'MOBILE_MONEY': '1100', 'CARD': '1120', 'OTHER': '1130'},
  'paymentAccounts': {'CASH': '1000', 'MOBILE_MONEY': '1110', 'CARD': '1020', 'OTHER': '1020'},
  'categoryAccounts': <String, String>{},
  'revenueAccounts': <String, String>{},
  'sweep': {'lastRunAt': '2026-11-03T10:15:00Z'},
};

class _FakeRepo implements AccountingRepository {
  @override
  Future<AccountingStatus> status() async => AccountingStatus.fromJson({
        'initialized': true,
        'settings': _settingsJson,
        'booksBalanced': true,
        'differenceCents': 0,
        'pendingApprovals': 2,
        'exceptions': 1,
        'currentPeriod': '2026-11',
        'currentPeriodStatus': 'OPEN',
      });
  @override
  Future<AccountingSettings> settings() async => AccountingSettings.fromJson(_settingsJson);
  @override
  Future<List<LedgerAccount>> accounts() async => _accounts;
  @override
  Future<List<LedgerException>> exceptions() async => [
        LedgerException.fromJson({
          'key': 'sale_x', 'sourceType': 'sale', 'sourceRef': 'RCP-20261103-0042',
          'message': 'Account 1100 (Mobile money clearing (sales)) is inactive.', 'attempts': 3,
        }),
      ];
  @override
  Future<List<Journal>> approvals() async =>
      [Journal.fromJson(_journalJson('1', 'PENDING_APPROVAL', 'TILL_CLOSE'))];
  @override
  Future<Journal> journal(String id) async => Journal.fromJson(_journalJson(id, 'POSTED', 'MANUAL'));
  @override
  Future<Paginated<Journal>> journals({
    required String from, required String to, String? source, String? status, String? q, int page = 1,
  }) async {
    final items = [
      for (var i = 0; i < 6; i++) Journal.fromJson(_journalJson('$i', i == 0 ? 'PENDING_APPROVAL' : 'POSTED', 'SALE')),
    ];
    return Paginated(items: items, pagination: Pagination(page: 1, limit: 50, total: 80, totalPages: 2));
  }
  @override
  Future<List<LedgerPeriod>> periods() async => [
        for (final p in [['2026-11', 'OPEN'], ['2026-10', 'LOCKED'], ['2026-09', 'CLOSED']])
          LedgerPeriod.fromJson({'period': p[0], 'status': p[1], 'pendingApprovals': 2, 'reopenReason': null}),
      ];
  @override
  Future<TrialBalance> trialBalance({required String from, required String to}) async => TrialBalance.fromJson({
        'from': from,
        'to': to,
        'balanced': true,
        'differenceCents': 0,
        'pendingApprovals': 1,
        'rows': [
          for (final a in _accounts)
            {
              'code': a.code, 'name': a.name, 'type': a.type,
              'openingDebitCents': 0, 'openingCreditCents': 0,
              'debitCents': 987654321, 'creditCents': 12345,
              'closingDebitCents': 987641976, 'closingCreditCents': 0,
            },
        ],
        'totals': {
          'openingDebitCents': 0, 'openingCreditCents': 0, 'debitCents': 9876543210,
          'creditCents': 9876543210, 'closingDebitCents': 9876543210, 'closingCreditCents': 9876543210,
        },
      });
  @override
  Future<GeneralLedger> generalLedger({required String account, required String from, required String to}) async =>
      GeneralLedger.fromJson({
        'account': {'code': '1000', 'name': 'Cash on hand (till)', 'type': 'ASSET', 'normalSide': 'DEBIT'},
        'from': from,
        'to': to,
        'openingBalanceCents': 2000000,
        'closingBalanceCents': -123456789,
        'totalDebitCents': 987654321,
        'totalCreditCents': 987654321,
        'entries': [
          for (var i = 0; i < 5; i++)
            {
              'journalId': 'j$i', 'number': 'JNL-00000$i', 'date': '2026-11-0${i + 1}',
              'memo': 'Sale RCP-20261103-000$i with a long description that wraps',
              'source': 'SALE', 'debitCents': i.isEven ? 123456789 : 0, 'creditCents': i.isOdd ? 98765 : 0,
              'balanceCents': -123456789,
            },
        ],
      });

  @override
  Future<List<SupplierBill>> bills() async => [
        for (final st in ['PENDING', 'PARTIALLY_PAID', 'PAID'])
          SupplierBill.fromJson({
            'id': 'b-$st',
            'vendor': {'name': 'Makola Wholesale Foods and Packaging Limited'},
            'invoiceNumber': 'MWF-2026-000123',
            'invoiceDate': '2026-10-20T00:00:00Z',
            'dueDate': '2026-11-01T00:00:00Z',
            'subtotal': 1234567.5, 'taxAmount': 185185.13, 'totalAmount': 1419752.63,
            'amountPaid': st == 'PAID' ? 1419752.63 : 100, 'balanceDue': st == 'PAID' ? 0 : 1419652.63,
            'status': st,
            'items': [
              {'description': 'Chicken thighs, frozen (kg) — long description', 'quantity': 2.5, 'unitPrice': 33.33, 'amount': 83.33, 'category': {'name': 'Food Purchases'}},
            ],
            'payments': [
              {'amount': 100, 'paymentMethod': 'MOBILE_MONEY', 'paymentDate': '2026-10-25T00:00:00Z', 'reference': 'MP2610.1234.A55', 'paidBy': {'name': 'Ama Mensah'}},
            ],
          }),
      ];
  @override
  Future<SupplierBill> bill(String id) async => (await bills()).first;
  @override
  Future<SupplierAging> supplierAging() async => SupplierAging.fromJson({
        'current': {'amount': 0, 'count': 0},
        'over30': {'amount': 1419652.63, 'count': 1},
        'over60': {'amount': 0, 'count': 0},
        'over90': {'amount': 0, 'count': 0},
        'total': {'amount': 2839305.26, 'count': 2},
      });
  @override
  Future<List<BillSupplier>> suppliers() async => [const BillSupplier(id: 's1', name: 'Makola Foods', paymentTermDays: 14)];

  @override
  Future<StockValueReport> stockReport() async => StockValueReport.fromJson({
        'inventoryMode': 'PERPETUAL',
        'inventoryStartAt': '2026-11-03T10:00:00Z',
        'totalValueCents': 123456789,
        'inventoryAccountCents': 123400000,
        'rows': [
          {'productId': 'p1', 'name': 'Jollof rice with grilled chicken and shito, family size', 'qty': 1234.5, 'valueCents': 98765432, 'averageCostCents': 80000, 'catalogCostCents': 75000, 'tillQty': 1230},
          {'productId': 'p2', 'name': 'Sobolo', 'qty': 12, 'valueCents': 5400, 'averageCostCents': 450, 'tillQty': 12},
        ],
      });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SignedOut extends AuthController {
  @override
  Future<AuthState> build() async => const AuthState();
}

Future<void> _pumpAt(WidgetTester t, Widget page, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(ProviderScope(
    overrides: [
      accountingRepositoryProvider.overrideWithValue(_FakeRepo()),
      permissionsProvider.overrideWithValue(const Permissions(isAdmin: true, keys: {})),
      authControllerProvider.overrideWith(_SignedOut.new),
      financeCategoriesProvider.overrideWith((_) async => const []),
      categoriesListProvider.overrideWith((_) async => const []),
    ],
    child: MaterialApp(home: page),
  ));
  await t.pumpAndSettle();
}

void main() {
  final pages = <String, Widget Function()>{
    'Overview': () => const AccountingOverviewPage(),
    'Journals': () => const JournalsPage(),
    'Approvals': () => const ApprovalsPage(),
    'Trial balance': () => const TrialBalancePage(),
    'General ledger': () => const GeneralLedgerPage(),
    'Chart of accounts': () => const ChartOfAccountsPage(),
    'New journal': () => const JournalEditorPage(),
    'Periods & settings': () => const AccountingSettingsPage(),
    'Supplier bills': () => const SupplierBillsPage(),
    'New supplier bill': () => const BillEditorPage(),
    'Stock value': () => const StockValuePage(),
  };
  for (final size in const [Size(360, 780), Size(1280, 900)]) {
    for (final e in pages.entries) {
      testWidgets('${e.key} renders at ${size.width.toInt()} px without overflow', (t) async {
        // Any overflow is reported by the framework and fails the test.
        await _pumpAt(t, e.value(), size);
      });
    }
  }

  testWidgets('the journal sheet (lines, till figures, actions) fits a phone', (t) async {
    await _pumpAt(t, const ApprovalsPage(), const Size(360, 780));
    await t.tap(find.text('See lines'));
    await t.pumpAndSettle();
    expect(find.text('Total'), findsOneWidget);
  });

  testWidgets('a supplier bill sheet (lines, payments, pay button) fits a phone', (t) async {
    await _pumpAt(t, const SupplierBillsPage(), const Size(360, 780));
    await t.tap(find.textContaining('Makola').first);
    await t.pumpAndSettle();
    expect(find.text('Still owed'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Record a payment'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('Record a payment'), findsOneWidget);
  });

  testWidgets('the overview tells the owner what to do in words', (t) async {
    await _pumpAt(t, const AccountingOverviewPage(), const Size(360, 780));
    expect(find.textContaining('could not be posted'), findsOneWidget);
    expect(find.text('Act'), findsOneWidget);
  });
}
