import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/delivery/data/delivery_repository.dart';
import 'package:foodbase_mobile/src/features/delivery/presentation/delivery_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';
import 'package:foodbase_mobile/src/models/driver.dart';

/// The note a customer types into "Add a note for the kitchen" at storefront
/// checkout is the only free text they can send the shop — it is where the
/// protein, the spice level and "no onions" arrive. It rode all the way to
/// `customerNotes` on the order and was parsed by the app, but the Delivery →
/// Orders screen never drew it: staff could read it on the POS Online Orders
/// settle sheet and on the kitchen ticket, and nowhere else. An order that had
/// been settled was gone from both, so the instruction became unreadable the
/// moment it mattered for a complaint.
///
/// Pinned here because this is display-only code, which is exactly what gets
/// dropped in a tidy-up: the list must ADVERTISE that a note exists, and the
/// sheet must show it in full.
const _note = 'Jollof with turkey and omelette\nkonkonte with groundnut';

DeliveryOrder _order({String? notes}) => DeliveryOrder.fromJson({
      'id': 'order-1',
      'orderNumber': '#136931',
      'deliveryAddress': 'Spintex, behind the filling station',
      'orderType': 'DELIVERY',
      'channel': 'ONLINE',
      'status': 'DELIVERED',
      'subtotal': 318.0,
      'deliveryFee': 0.0,
      'tax': 0.0,
      'couponDiscount': 0.0,
      'total': 318.0,
      'amountPaid': 318.0,
      'paymentMethod': 'MOBILE_MONEY',
      'paymentStatus': 'COMPLETED',
      'createdAt': '2026-09-12T13:45:59.000Z',
      'customer': {'id': 'c1', 'name': 'Kingsley', 'phone': '0240201016'},
      if (notes != null) 'customerNotes': notes,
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

/// The real notifier polls every 12s; the fake just serves the fixture so the
/// test never holds a live timer.
class _FakeOrders extends DeliveryOrdersNotifier {
  _FakeOrders(this.order);
  final DeliveryOrder order;

  @override
  Future<Paginated<DeliveryOrder>> build() async => Paginated(
        items: [order],
        pagination:
            const Pagination(page: 1, limit: 25, total: 1, totalPages: 1),
      );
}

Widget _harness(DeliveryOrder order) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(
          Permissions(isAdmin: false, keys: {'delivery.view'}),
        ),
        deliveryOrdersProvider.overrideWith(() => _FakeOrders(order)),
        deliveryStatsProvider.overrideWith(
          (ref) async => DeliveryStats.fromJson(const {
            'totalOrders': 1,
            'totalRevenue': 318.0,
            'totalDeliveryFees': 0.0,
            'avgDeliveryTime': 0.0,
            'active': 0,
            'delivered': 1,
            'cancelled': 0,
          }),
        ),
        driversProvider.overrideWith((ref) async => <Driver>[]),
      ],
      child: const MaterialApp(home: DeliveryPage()),
    );

void main() {
  group('the customer note on Delivery → Orders', () {
    testWidgets('the list says an order carries one', (t) async {
      await t.pumpWidget(_harness(_order(notes: _note)));
      await t.pumpAndSettle();

      // One line on the tile — newlines flattened so a two-line note cannot
      // stretch the row.
      expect(
        find.text('Jollof with turkey and omelette · konkonte with groundnut'),
        findsOneWidget,
      );
    });

    testWidgets('the sheet shows it in full, labelled', (t) async {
      await t.pumpWidget(_harness(_order(notes: _note)));
      await t.pumpAndSettle();

      await t.tap(find.text('#136931'));
      await t.pumpAndSettle();

      expect(find.text('Customer note'), findsOneWidget);
      expect(find.text(_note), findsOneWidget);
    });

    testWidgets('an order without one shows no empty note block', (t) async {
      await t.pumpWidget(_harness(_order()));
      await t.pumpAndSettle();

      await t.tap(find.text('#136931'));
      await t.pumpAndSettle();

      expect(find.text('Customer note'), findsNothing);
      expect(find.byIcon(Icons.sticky_note_2_outlined), findsNothing);
    });
  });
}
