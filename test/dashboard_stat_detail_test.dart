import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/dashboard/data/dashboard_repository.dart';
import 'package:foodbase_mobile/src/features/dashboard/presentation/dashboard_page.dart';
import 'package:foodbase_mobile/src/features/dashboard/presentation/stat_detail_sheet.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/models/dashboard.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/user.dart';

/// The dashboard's stat cards are doorways, not decoration: each one opens the
/// detail behind its figure.
///
/// Two things are easy to get wrong and are pinned here.
///   1. A card that can't be told apart from a static tile never gets tapped —
///      so a tappable card must SHOW that it is tappable, and tapping it must
///      actually open the matching sheet.
///   2. The sheet must respect the same boundaries the rest of the app does:
///      a cashier's receipt list is their own and is labelled as such, a viewer
///      without `sales.view` is told why the receipts are missing instead of
///      being shown an empty section, and no sheet offers a shortcut to a page
///      the viewer can't open.
class _StubAuth extends AuthController {
  @override
  Future<AuthState> build() async => AuthState(
        user: User(
          id: 'u1',
          email: 'michael@smoovie.test',
          name: 'Michael Annan',
          role: UserRole.admin,
          isActive: true,
        ),
      );
}

DashboardTodayBreakdown _today({
  String scope = 'all',
  int receiptCount = 3,
  List<Map<String, dynamic>>? receipts,
}) =>
    DashboardTodayBreakdown.fromJson({
      'total': 64.5,
      'count': 3,
      'average': 21.5,
      'byPaymentMethod': [
        {'key': 'CASH', 'total': 49.0, 'count': 2},
        {'key': 'MOBILE_MONEY', 'total': 15.5, 'count': 1},
      ],
      'byOrderType': [
        {'key': 'DINE_IN', 'total': 40.0, 'count': 1},
        {'key': 'TAKE_AWAY', 'total': 24.5, 'count': 2},
      ],
      'receiptScope': scope,
      'receiptCount': receiptCount,
      'receipts': receipts ??
          [
            {
              'id': 's1',
              'receiptNumber': 'RCP-20260802-0003',
              'createdAt': '2026-08-02T11:20:00.000Z',
              'total': 9.0,
              'paymentMethod': 'CASH',
              'orderType': 'TAKE_AWAY',
              'cashier': 'Ama',
            },
            {
              'id': 's2',
              'receiptNumber': 'RCP-20260802-0002',
              'createdAt': '2026-08-02T10:40:00.000Z',
              'total': 15.5,
              'paymentMethod': 'MOBILE_MONEY',
              'orderType': 'TAKE_AWAY',
              'cashier': 'Kojo',
            },
          ],
    });

final _week = DashboardWeekBreakdown.fromJson({
  'total': 89.5,
  'count': 4,
  'average': 22.38,
  'days': [
    {'date': '2026-07-26', 'total': 25.0, 'count': 1},
    {'date': '2026-07-27', 'total': 0.0, 'count': 0},
    {'date': '2026-07-28', 'total': 64.5, 'count': 3},
  ],
  'byPaymentMethod': [
    {'key': 'CASH', 'total': 74.0, 'count': 3},
    {'key': 'MOBILE_MONEY', 'total': 15.5, 'count': 1},
  ],
  'previousTotal': 50.0,
  'previousCount': 1,
});

final _lowStock = DashboardLowStock.fromJson({
  'count': 2,
  'items': [
    {
      'name': 'Rice',
      'sku': 'RICE',
      'quantity': 0,
      'minStock': 10,
      'deficit': 10,
      'categoryName': 'Staples',
    },
    {
      'name': 'Cooking oil',
      'sku': 'OIL',
      'quantity': 4,
      'minStock': 6,
      'deficit': 2,
      'categoryName': null,
    },
  ],
});

Widget _harness(
  Widget child, {
  Set<String> keys = const {},
  List<Override> overrides = const [],
}) =>
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_StubAuth.new),
        // isAdmin: false so the key set under test is the one that decides —
        // an ADMIN bypass would make every gating assertion below vacuous.
        permissionsProvider
            .overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        ...overrides,
      ],
      child: MaterialApp(home: child),
    );

void main() {
  group("Today's sales sheet", () {
    testWidgets('decomposes the figure on the card', (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.todaySales)),
        keys: {'dashboard.sales_today', 'sales.view'},
        overrides: [todayBreakdownProvider.overrideWith((_) async => _today())],
      ));
      await t.pumpAndSettle();

      // The headline restates both halves of what was tapped.
      expect(find.text('₵64.50'), findsOneWidget);
      expect(find.text('Transactions'), findsOneWidget);
      expect(find.text('Average sale'), findsOneWidget);

      // …then explains it.
      expect(find.text('By payment method'), findsOneWidget);
      expect(find.text('Cash'), findsOneWidget);
      expect(find.text('Mobile Money'), findsOneWidget);
      expect(find.text('76% · 2 sales'), findsOneWidget); // 49.00 of 64.50
      expect(find.text('By order type'), findsOneWidget);

      // …down to the individual receipts, with the day's tail acknowledged.
      expect(find.text('Sales today'), findsOneWidget);
      expect(find.text('RCP-20260802-0003'), findsOneWidget);
      expect(find.text('+ 1 more sale today'), findsOneWidget);
      expect(find.text('Open Sales'), findsOneWidget);
    });

    testWidgets("labels a cashier's own list as theirs", (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.todaySales)),
        keys: {'dashboard.sales_today', 'sales.view'},
        overrides: [
          todayBreakdownProvider
              .overrideWith((_) async => _today(scope: 'own', receiptCount: 2))
        ],
      ));
      await t.pumpAndSettle();

      // Store-wide totals over a partial list would read as a contradiction
      // unless the list says whose it is.
      expect(find.text('Your sales today'), findsOneWidget);
      expect(find.text('Yours only'), findsOneWidget);
      expect(find.text('Sales today'), findsNothing);
    });

    testWidgets('explains withheld receipts instead of showing a gap',
        (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.todaySales)),
        keys: {'dashboard.sales_today'}, // no sales.view
        overrides: [
          todayBreakdownProvider.overrideWith(
              (_) async => _today(scope: 'none', receiptCount: 0, receipts: []))
        ],
      ));
      await t.pumpAndSettle();

      expect(find.textContaining('need the Sales permission'), findsOneWidget);
      expect(find.text('RCP-20260802-0003'), findsNothing);
      // No shortcut to a page this viewer cannot open.
      expect(find.text('Open Sales'), findsNothing);
      // The breakdown they ARE cleared for still renders.
      expect(find.text('By payment method'), findsOneWidget);
    });

    testWidgets('a quiet day says so rather than showing empty sections',
        (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.todaySales)),
        keys: {'dashboard.sales_today', 'sales.view'},
        overrides: [
          todayBreakdownProvider.overrideWith((_) async =>
              DashboardTodayBreakdown.fromJson({
                'total': 0,
                'count': 0,
                'average': 0,
                'byPaymentMethod': [],
                'byOrderType': [],
                'receiptScope': 'all',
                'receiptCount': 0,
                'receipts': [],
              }))
        ],
      ));
      await t.pumpAndSettle();

      expect(find.textContaining('No sales rung up yet today'), findsOneWidget);
      expect(find.text('By payment method'), findsNothing);
    });
  });

  group('This week sheet', () {
    testWidgets('shows the week day by day against the same point last week',
        (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.thisWeek)),
        keys: {'dashboard.sales_trends', 'reports.view'},
        overrides: [weekBreakdownProvider.overrideWith((_) async => _week)],
      ));
      await t.pumpAndSettle();

      expect(find.text('Week to date'), findsOneWidget);
      expect(find.text('₵89.50'), findsOneWidget);
      // 89.50 vs 50.00 at the same point last week = +79%.
      expect(
        find.textContaining('79% ahead of the same point last week'),
        findsOneWidget,
      );
      expect(find.text('Day by day'), findsOneWidget);
      expect(find.text('Sunday'), findsOneWidget);
      expect(find.text('Monday'), findsOneWidget);
      expect(find.text('0 sales'), findsNothing); // the quiet day reads "0 sales"
      expect(find.textContaining('27 Jul 2026 · 0 sales'), findsOneWidget);
      expect(find.text('Open Performance report'), findsOneWidget);
    });

    testWidgets('hides the report shortcut without reports.view', (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.thisWeek)),
        keys: {'dashboard.sales_trends'},
        overrides: [weekBreakdownProvider.overrideWith((_) async => _week)],
      ));
      await t.pumpAndSettle();

      expect(find.text('Day by day'), findsOneWidget);
      expect(find.text('Open Performance report'), findsNothing);
    });
  });

  group('Low stock sheet', () {
    testWidgets('names the products and how short they are', (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.lowStock)),
        keys: {'dashboard.low_stock', 'inventory.view'},
        overrides: [lowStockDetailProvider.overrideWith((_) async => _lowStock)],
      ));
      await t.pumpAndSettle();

      expect(find.text('Rice'), findsOneWidget);
      expect(find.text('Cooking oil'), findsOneWidget);
      expect(find.text('Out of stock'), findsOneWidget); // Rice, quantity 0
      expect(find.text('4 left'), findsOneWidget);
      expect(find.textContaining('RICE · Staples · min 10'), findsOneWidget);
      expect(find.text('Open Inventory'), findsOneWidget);
    });

    testWidgets('says all clear when nothing is low', (t) async {
      await t.pumpWidget(_harness(
        const Scaffold(
            body: StatDetailSheet(detail: DashboardStatDetail.lowStock)),
        keys: {'dashboard.low_stock', 'inventory.view'},
        overrides: [
          lowStockDetailProvider.overrideWith((_) async =>
              DashboardLowStock.fromJson({'count': 0, 'items': []}))
        ],
      ));
      await t.pumpAndSettle();

      expect(find.textContaining('Nothing is running low'), findsOneWidget);
    });
  });

  group('The cards themselves', () {
    final stats = DashboardStats.fromJson({
      'todaySales': 64.5,
      'weekSales': 89.5,
      'monthSales': 300,
      'todayTransactions': 3,
      'activeProducts': 12,
      'lowStockCount': 147,
      'activeSession': null,
    });

    // A dashboard-sized surface. The 800×600 default squeezes the stats grid
    // into tiles the LOADING SKELETON (unchanged by this work) overflows on its
    // first frame — a pre-existing quirk that has nothing to do with the cards
    // and would otherwise mask real failures here.
    Future<void> desktop(WidgetTester t) async {
      await t.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
    }

    testWidgets('advertise that they open something, and do', (t) async {
      await desktop(t);
      await t.pumpWidget(_harness(
        const DashboardPage(),
        keys: {'dashboard.sales_today', 'dashboard.low_stock', 'sales.view'},
        overrides: [
          dashboardStatsProvider.overrideWith((_) async => stats),
          todayBreakdownProvider.overrideWith((_) async => _today()),
        ],
      ));
      await t.pumpAndSettle();

      // One chevron per visible card (today's sales, transactions, low stock) —
      // the affordance that tells anyone these are worth touching.
      expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(3));

      await t.tap(find.text("Today's sales"));
      await t.pumpAndSettle();

      expect(find.text('By payment method'), findsOneWidget);
      expect(find.text('RCP-20260802-0003'), findsOneWidget);
    });

    testWidgets('a withheld card has no doorway either', (t) async {
      await desktop(t);
      await t.pumpWidget(_harness(
        const DashboardPage(),
        keys: {'dashboard.low_stock'}, // no sales keys at all
        overrides: [dashboardStatsProvider.overrideWith((_) async => stats)],
      ));
      await t.pumpAndSettle();

      expect(find.text("Today's sales"), findsNothing);
      expect(find.text('This week'), findsNothing);
      expect(find.text('Low stock'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    });
  });
}
