import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/sales/data/sales_repository.dart';
import 'package:foodbase_mobile/src/features/sales/presentation/sales_page.dart';
import 'package:foodbase_mobile/src/models/sale.dart';

/// Once an online order is settled it leaves the POS Online Orders board and
/// the kitchen ticket, so the SALE is the last record of it — and the sale is
/// what staff open when a customer rings about what they asked for.
///
/// The settle path writes its own provenance into `notes` ("Online order
/// #136931") and overwrites it on every settle, so the customer's words cannot
/// live there: they ride on `customerNotes`, copied off the order by
/// `settleOnlineOrder`. These pin the client half — that the sheet draws it,
/// and that a walk-in sale (no such field, and none of the older sales have one
/// either) draws nothing rather than an empty block.
const _note = 'Jollof with turkey and omelette\nkonkonte with groundnut';

Sale _sale({String? customerNotes}) => Sale.fromJson({
      'id': 'sale-1',
      'receiptNumber': 'RCP-20260912-0001',
      'subtotal': 318.0,
      'discount': 0.0,
      'tax': 0.0,
      'total': 318.0,
      'paymentMethod': 'MOBILE_MONEY',
      'paymentStatus': 'COMPLETED',
      'amountPaid': 318.0,
      'change': 0.0,
      'isVoided': false,
      'orderType': 'DELIVERY',
      'kitchenStatus': 'SERVED',
      'userId': 'u1',
      'couponDiscount': 0.0,
      'createdAt': '2026-09-12T13:48:00.000Z',
      'notes': 'Online order #136931',
      if (customerNotes != null) 'customerNotes': customerNotes,
      'items': [
        {
          'id': 'i1',
          'productId': 'p1',
          'productName': 'Jollof Rice',
          'quantity': 1,
          'unitPrice': 60.0,
          'total': 60.0,
        },
      ],
    });

Widget _harness(Sale sale) => ProviderScope(
      overrides: [
        salesListProvider.overrideWith(
          (ref) async => Paginated(
            items: [sale],
            pagination:
                const Pagination(page: 1, limit: 25, total: 1, totalPages: 1),
          ),
        ),
        salesStatsProvider.overrideWith(
          (ref) async => SalesStats.fromJson(const {
            'totalSales': 318.0,
            'transactionCount': 1,
            'averageSale': 318.0,
            'totalDiscount': 0.0,
            'totalTax': 0.0,
            'subtotal': 318.0,
          }),
        ),
      ],
      // SalesPage has no Scaffold of its own — the app shell supplies one, and
      // its InkWell rows need the Material ancestor that comes with it.
      child: const MaterialApp(home: Scaffold(body: SalesPage())),
    );

/// The LOADING SKELETON overflows its grid cell under the test binding
/// (Skeletonizer's bones are laid out without real font metrics), on every
/// surface size — pre-existing, and nothing to do with the note. Filter that
/// one error and nothing else: a real overflow introduced by the note card
/// still fails the test.
void _ignoreSkeletonOverflow() {
  final original = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.toString();
    if (text.contains('overflowed') && text.contains('skeletons.dart')) return;
    original?.call(details);
  };
  addTearDown(() => FlutterError.onError = original);
}

void main() {
  setUp(() => TestWidgetsFlutterBinding.ensureInitialized());

  group('the customer note on a settled online sale', () {
    testWidgets('the sale sheet shows what the customer asked for', (t) async {
      _ignoreSkeletonOverflow();
      await t.binding.setSurfaceSize(const Size(1200, 1800));
      addTearDown(() => t.binding.setSurfaceSize(null));

      await t.pumpWidget(_harness(_sale(customerNotes: _note)));
      await t.pumpAndSettle();

      await t.tap(find.text('RCP-20260912-0001'));
      await t.pumpAndSettle();

      expect(find.text('Customer note'), findsOneWidget);
      expect(find.text(_note), findsOneWidget);
    });

    testWidgets('a walk-in sale shows no empty note block', (t) async {
      _ignoreSkeletonOverflow();
      await t.binding.setSurfaceSize(const Size(1200, 1800));
      addTearDown(() => t.binding.setSurfaceSize(null));

      await t.pumpWidget(_harness(_sale()));
      await t.pumpAndSettle();

      await t.tap(find.text('RCP-20260912-0001'));
      await t.pumpAndSettle();

      expect(find.text('Customer note'), findsNothing);
    });
  });

  test('the model keeps the shop note and the customer note apart', () {
    final s = _sale(customerNotes: _note);
    expect(s.notes, 'Online order #136931');
    expect(s.customerNotes, _note);
    expect(_sale().customerNotes, isNull);
  });
}
