import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_module_gate.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/accounting.dart';
import 'package:foodbase_mobile/src/models/enums.dart';

/// Finance accounting (Phase 1) — the client half. The ledger rules themselves
/// are pinned server-side (`server/scripts/test-ledger-core.ts`,
/// `test-accounting-ledger.ts`); these pin what the app adds:
///   - amounts typed into a journal become integer pesewas WITHOUT a double
///     (a journal off by a pesewa is refused by the server),
///   - the module is OPT-IN: hidden from the menu and gated on deep links
///     until the server positively says `finance_accounting` is on.
void main() {
  group('parseCents', () {
    test('whole and decimal amounts', () {
      expect(parseCents('12'), 1200);
      expect(parseCents('12.5'), 1250);
      expect(parseCents('12.05'), 1205);
      expect(parseCents('0.01'), 1);
      expect(parseCents('.5'), 50);
    });
    test('what the app formats comes back exactly', () {
      expect(parseCents('₵ 16,155.00'), 1615500);
      expect(parseCents(formatCents(123456789)), 123456789);
    });
    test('no float drift (0.1 + 0.2 territory)', () {
      expect(parseCents('19.99'), 1999);
      expect(parseCents('1234567.89'), 123456789);
    });
    test('invalid input is null, never a guess', () {
      expect(parseCents(''), isNull);
      expect(parseCents('1.234'), isNull);
      expect(parseCents('1.2.3'), isNull);
    });
  });

  test('formatCents puts negatives in brackets', () {
    expect(formatCents(-123456), '(1,234.56)');
    expect(formatCents(-5, brackets: false), '-0.05');
    expect(formatCents(0), '0.00');
  });

  group('navigation', () {
    const keys = {'accounting.view', 'accounting.post'};
    bool hasAccounting(List<NavGroup> g) => g.any((x) => x.label == 'Accounting');

    test('hidden while the feature is off', () {
      final groups = visibleGroupsFor(UserRole.owner, keys, hiddenPaths: kAccountingModulePaths);
      expect(hasAccounting(groups), isFalse);
    });
    test('shown when on, to someone who may view the books', () {
      expect(hasAccounting(visibleGroupsFor(UserRole.owner, keys)), isTrue);
    });
    test('never shown to a cashier (no accounting.view)', () {
      expect(hasAccounting(visibleGroupsFor(UserRole.cashier, const {'pos.access'})), isFalse);
    });
    test('every accounting destination is covered by the hide set', () {
      final paths = navGroups.firstWhere((g) => g.label == 'Accounting').destinations.map((d) => d.path);
      expect(kAccountingModulePaths.containsAll(paths), isTrue);
    });
  });

  group('deep-link gate (opt-in)', () {
    Future<void> pump(WidgetTester t, Map<String, bool> flags) async {
      await t.pumpWidget(ProviderScope(
        overrides: [featureFlagsProvider.overrideWith((ref) async => flags)],
        child: const MaterialApp(
          home: FeatureModuleGate(
            flagKey: 'finance_accounting',
            defaultOn: false,
            title: 'Accounting',
            icon: Icons.menu_book_outlined,
            child: Text('THE BOOKS'),
          ),
        ),
      ));
      await t.pumpAndSettle();
    }

    testWidgets('a store that was never switched on sees "not enabled"', (t) async {
      await pump(t, const {});
      expect(find.text('THE BOOKS'), findsNothing);
      expect(find.textContaining("isn't enabled"), findsOneWidget);
    });
    testWidgets('an explicit OFF also blocks', (t) async {
      await pump(t, const {'finance_accounting': false});
      expect(find.text('THE BOOKS'), findsNothing);
    });
    testWidgets('ON lets the page through', (t) async {
      await pump(t, const {'finance_accounting': true});
      expect(find.text('THE BOOKS'), findsOneWidget);
    });
    testWidgets('the default-ON behaviour of other modules is unchanged', (t) async {
      await t.pumpWidget(ProviderScope(
        overrides: [featureFlagsProvider.overrideWith((ref) async => const <String, bool>{})],
        child: const MaterialApp(
          home: FeatureModuleGate(
            flagKey: 'gift_packages',
            title: 'Gifts',
            icon: Icons.card_giftcard,
            child: Text('GIFTS'),
          ),
        ),
      ));
      await t.pumpAndSettle();
      expect(find.text('GIFTS'), findsOneWidget);
    });
  });

  test('Journal.fromJson reads what the server sends', () {
    final j = Journal.fromJson({
      'id': 'j1',
      'number': 'JNL-000042',
      'date': '2026-11-03',
      'status': 'PENDING_APPROVAL',
      'source': 'TILL_CLOSE',
      'memo': 'Till close 20261103-001: short by 10.00',
      'lines': [
        {'accountCode': '6800', 'accountName': 'Cash over and short', 'debitCents': 1000, 'creditCents': 0},
        {'accountCode': '1000', 'accountName': 'Cash on hand (till)', 'debitCents': 0, 'creditCents': 1000},
      ],
      'totalCents': 1000,
      'createdById': 'system',
      'createdByName': 'FoodBase (automatic)',
      'meta': {'differenceCents': -1000},
    });
    expect(j.isPending, isTrue);
    expect(j.lines.length, 2);
    expect(j.lines.first.debitCents, 1000);
    expect(journalSourceLabel(j.source), 'Till close');
    // Every source the server can post has an owner-facing name.
    for (final src in const [
      'MANUAL', 'SALE', 'SALE_VOID', 'TILL_CLOSE', 'EXPENSE', 'INCOME', 'BILL', 'BILL_PAYMENT',
      'STOCK', 'OPENING_STOCK', 'ONLINE_ORDER', 'ORDER_PAYMENT', 'PAYOUT', 'PLATFORM_FEE', 'REVERSAL',
    ]) {
      expect(journalSourceLabel(src), isNot(src), reason: src);
    }
  });
}
