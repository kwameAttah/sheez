import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/application/cart_controller.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';
import 'package:foodbase_mobile/src/models/product.dart';

/// An online order the cashier accepts into the POS register is served exactly
/// like a walk-in sale — but the money has to keep behaving like an ONLINE
/// order: the customer pays what they were quoted, their tax/fee/coupon ride
/// along, and anything they already paid is credited (never over-credited).
///
/// These pin the client-side math. The server recomputes the same way and is
/// authoritative; see `server/scripts/test-online-order-settle-edit.ts`.
void main() {
  Product product(String id, double price, {String? name}) => Product.fromJson({
        'id': id,
        'name': name ?? 'Product $id',
        'costPrice': 0,
        'sellingPrice': price,
        'quantity': 100,
        'minStock': 0,
        'isActive': true,
      });

  /// A public storefront order as the API returns it.
  DeliveryOrder order({
    List<Map<String, dynamic>>? items,
    double subtotal = 40,
    double tax = 0,
    double deliveryFee = 0,
    double couponDiscount = 0,
    double? total,
    String paymentStatus = 'PENDING',
    double amountPaid = 0,
  }) =>
      DeliveryOrder.fromJson({
        'id': 'order-1',
        'orderNumber': '#902777',
        'deliveryAddress': 'PICKUP',
        'orderType': 'TAKE_AWAY',
        'channel': 'ONLINE',
        'status': 'PENDING',
        'subtotal': subtotal,
        'deliveryFee': deliveryFee,
        'tax': tax,
        'couponDiscount': couponDiscount,
        'total': total ?? (subtotal + deliveryFee + tax - couponDiscount),
        'amountPaid': amountPaid,
        'paymentMethod': 'CASH',
        'paymentStatus': paymentStatus,
        'createdAt': '2026-07-28T13:45:00.000Z',
        'items': items ??
            [
              {
                'id': 'i1',
                'productId': 'p1',
                'productName': 'Beef Shawarma (Large)',
                'quantity': 1,
                'unitPrice': 40,
                'total': 40,
              },
            ],
      });

  CartController controllerWith(DeliveryOrder o, List<Product> catalog) {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final c = container.read(cartControllerProvider.notifier);
    c.openOnlineOrder(o, catalog);
    return c;
  }

  group('accepting an online order into the register', () {
    test('seeds the cart at the QUOTED price, not today’s catalog price', () {
      // The dish has gone up to ₵45 since the customer ordered at ₵40.
      final c = controllerWith(order(), [product('p1', 45)]);

      expect(c.state.lines.single.unitPrice, 40);
      expect(c.state.subtotal, 40);
      // The real catalog product is attached, so stock/category still work.
      expect(c.state.lines.single.product.sellingPrice, 45);
    });

    test('a product missing from the catalog still loads, from the snapshot',
        () {
      final c = controllerWith(order(), const []);

      expect(c.state.lines.single.product.name, 'Beef Shawarma (Large)');
      expect(c.state.subtotal, 40);
      // Nothing local knows its stock — it must not block the sale.
      expect(c.state.lines.single.product.trackStock, isFalse);
    });

    test('repeat lines of one product merge into a single cart line', () {
      final o = order(items: [
        {
          'id': 'i1',
          'productId': 'p1',
          'productName': 'Shawarma',
          'quantity': 1,
          'unitPrice': 40,
          'total': 40,
        },
        {
          'id': 'i2',
          'productId': 'p1',
          'productName': 'Shawarma',
          'quantity': 2,
          'unitPrice': 40,
          'total': 80,
        },
      ], subtotal: 120);
      final c = controllerWith(o, [product('p1', 40)]);

      expect(c.state.lines.length, 1);
      expect(c.state.lines.single.quantity, 3);
      expect(c.state.subtotal, 120);
    });

    test('takes over an empty register instead of leaving a stray tab', () {
      final c = controllerWith(order(), [product('p1', 40)]);

      expect(c.state.tabs.length, 1);
      expect(c.state.activeTab.label, '#902777');
    });

    test('accepting twice focuses the same tab and keeps edits', () {
      final o = order();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(cartControllerProvider.notifier);

      c.openOnlineOrder(o, [product('p1', 40)]);
      c.increment('p1');
      c.openOnlineOrder(o, [product('p1', 40)]);

      expect(c.state.tabs.where((t) => t.isOnlineOrder).length, 1);
      expect(c.state.lines.single.quantity, 2);
    });

    test('a walk-in order in progress is parked, not overwritten', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(cartControllerProvider.notifier);
      c.add(product('walk-in', 5));

      c.openOnlineOrder(order(), [product('p1', 40)]);

      expect(c.state.tabs.length, 2);
      expect(c.state.activeTab.isOnlineOrder, isTrue);
      expect(c.state.tabs.first.lines.single.product.id, 'walk-in');
    });
  });

  group('online order totals', () {
    test('an untouched order reports the customer’s own figures exactly', () {
      final o = order(subtotal: 40, tax: 2, deliveryFee: 5, total: 47);
      final c = controllerWith(o, [product('p1', 45)]);
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.isEdited, isFalse);
      expect(totals.subtotal, 40);
      expect(totals.tax, 2);
      expect(totals.deliveryFee, 5);
      expect(totals.total, 47);
    });

    test('adding an item re-prices goods and carries tax + delivery fee', () {
      // 5% tax on ₵40 = ₵2, plus a ₵5 delivery fee.
      final o = order(subtotal: 40, tax: 2, deliveryFee: 5, total: 47);
      final c = controllerWith(o, [product('p1', 40), product('p2', 8)]);

      c.add(product('p2', 8));
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.isEdited, isTrue);
      expect(totals.subtotal, 48);
      // Same 5% rate the order was priced at.
      expect(totals.tax, closeTo(2.4, 0.001));
      expect(totals.deliveryFee, 5);
      expect(totals.total, closeTo(55.4, 0.001));
    });

    test('the coupon is preserved and capped so a total can’t go negative', () {
      final o = order(subtotal: 40, couponDiscount: 15, total: 25);
      final c = controllerWith(o, [product('p1', 40)]);

      // Cashier strips the order down to a ₵40 line at quantity… nothing else,
      // then removes it and adds a ₵5 item instead.
      c.remove('p1');
      c.add(product('p2', 5));
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.subtotal, 5);
      expect(totals.couponDiscount, 5, reason: 'capped at the new goods total');
      expect(totals.total, 0);
    });

    test('an edit back to the original line-up is not an edit', () {
      final c = controllerWith(order(), [product('p1', 40)]);

      c.increment('p1');
      expect(c.state.activeTab.isEditedFromOnlineOrder, isTrue);
      c.decrement('p1');

      expect(c.state.activeTab.isEditedFromOnlineOrder, isFalse);
    });
  });

  group('prepaid credit', () {
    test('a fully prepaid order leaves nothing to collect', () {
      final o = order(paymentStatus: 'COMPLETED', amountPaid: 40);
      final c = controllerWith(o, [product('p1', 40)]);
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.alreadyPaid, 40);
      expect(totals.amountDue, 0);
      expect(totals.needsRefund, isFalse);
    });

    test('the processing fee is NOT credited — only the goods portion is', () {
      // Charged ₵40.30 for a ₵40.00 order: ₵0.30 is platform revenue, and must
      // not pay for food added at the counter.
      final o = order(paymentStatus: 'COMPLETED', amountPaid: 40.30);
      final c = controllerWith(o, [product('p1', 40), product('p2', 8)]);

      c.add(product('p2', 8));
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.alreadyPaid, 40);
      expect(totals.amountDue, closeTo(8, 0.001));
    });

    test('a COMPLETED order with no recorded amount credits its full total', () {
      final o = order(paymentStatus: 'COMPLETED');
      final c = controllerWith(o, [product('p1', 40)]);

      expect(OnlineOrderTotals.of(c.state.activeTab).alreadyPaid, 40);
    });

    test('shrinking a prepaid order below what was paid needs a refund', () {
      final o = order(paymentStatus: 'COMPLETED', amountPaid: 40);
      final c = controllerWith(o, [product('p1', 40), product('p2', 8)]);

      c.remove('p1');
      c.add(product('p2', 8));
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.amountDue, closeTo(-32, 0.001));
      expect(totals.needsRefund, isTrue);
    });

    test('an unpaid order credits nothing', () {
      final c = controllerWith(order(), [product('p1', 40)]);

      expect(OnlineOrderTotals.of(c.state.activeTab).alreadyPaid, 0);
      expect(OnlineOrderTotals.of(c.state.activeTab).amountDue, 40);
    });
  });

  group('what can be served from the register', () {
    test('a normal catalog order can', () {
      expect(order().isRegisterEditable, isTrue);
    });

    test('a gift order (package lines, no catalog product) cannot', () {
      final gift = order(items: [
        {
          'id': 'g1',
          'productName': 'Gift box',
          'quantity': 1,
          'unitPrice': 60,
          'total': 60,
        },
      ]);

      expect(gift.isRegisterEditable, isFalse);
    });
  });

  group('resetting an edit', () {
    test('restores exactly the customer’s order', () {
      final c = controllerWith(order(), [product('p1', 40), product('p2', 8)]);

      c.add(product('p2', 8));
      c.increment('p1');
      c.resetOnlineOrder([product('p1', 40), product('p2', 8)]);

      expect(c.state.activeTab.isEditedFromOnlineOrder, isFalse);
      expect(c.state.lines.single.quantity, 1);
      expect(c.state.subtotal, 40);
    });
  });
}
