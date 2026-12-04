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

    test('repeat lines of one product stay one cart line per order line', () {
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

      expect(c.state.lines.length, 2);
      expect([for (final l in c.state.lines) l.quantity], [1, 2]);
      expect(c.state.subtotal, 120);
      expect(c.state.activeTab.isEditedFromOnlineOrder, isFalse);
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
      c.increment(c.state.lines.single.key);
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
      c.remove(c.state.lines.single.key);
      c.add(product('p2', 5));
      final totals = OnlineOrderTotals.of(c.state.activeTab);

      expect(totals.subtotal, 5);
      expect(totals.couponDiscount, 5, reason: 'capped at the new goods total');
      expect(totals.total, 0);
    });

    test('an edit back to the original line-up is not an edit', () {
      final c = controllerWith(order(), [product('p1', 40)]);

      final key = c.state.lines.single.key;
      c.increment(key);
      expect(c.state.activeTab.isEditedFromOnlineOrder, isTrue);
      c.decrement(key);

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

      c.remove(c.state.lines.single.key);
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

  group('options and notes the customer chose', () {
    // Jollof ₵50 plain, and Jollof with Extra chicken (+₵15) and a note.
    Map<String, dynamic> plainJollof() => {
          'id': 'i1',
          'productId': 'p1',
          'productName': 'Jollof',
          'quantity': 1,
          'unitPrice': 50,
          'total': 50,
        };
    Map<String, dynamic> jollofWithChicken() => {
          'id': 'i2',
          'productId': 'p1',
          'productName': 'Jollof',
          'quantity': 1,
          'unitPrice': 65,
          'total': 65,
          'notes': '  No pepper  ',
          'modifiers': [
            {
              'groupName': 'Extras',
              'modifierName': 'Extra chicken',
              'priceAdjustment': 15,
            },
          ],
        };
    DeliveryOrder twoJollofs() =>
        order(items: [plainJollof(), jollofWithChicken()], subtotal: 115);
    final jollof = product('p1', 50, name: 'Jollof');

    test('the same dish twice stays two lines, each as the customer ordered it',
        () {
      final c = controllerWith(twoJollofs(), [jollof]);
      final lines = c.state.lines;

      expect(lines.length, 2);
      expect(lines[0].unitPrice, 50);
      expect(lines[0].modifierNames, isEmpty);
      expect(lines[0].note, isNull);
      expect(lines[0].isPlain, isTrue);
      expect(lines[1].unitPrice, 65);
      expect(lines[1].modifierNames, ['Extra chicken']);
      expect(lines[1].note, 'No pepper', reason: 'trimmed for display');
      expect(lines[1].isPlain, isFalse);
      // The lines now add up to what the order says (merged, they read ₵100).
      expect(c.state.subtotal, 115);
      expect(c.state.activeTab.isEditedFromOnlineOrder, isFalse);
      expect(c.state.activeTab.settleItems, isNull,
          reason: 'untouched: settled verbatim');
    });

    test('+ on the plate with options grows that plate only', () {
      final c = controllerWith(twoJollofs(), [jollof]);

      c.increment(c.state.lines[1].key);

      expect([for (final l in c.state.lines) l.quantity], [1, 2]);
      expect(c.state.lines[1].modifierNames, ['Extra chicken']);
      final totals = OnlineOrderTotals.of(c.state.activeTab);
      expect(totals.isEdited, isTrue);
      expect(totals.subtotal, 50 + 2 * 65);
    });

    test('one more from the grid joins the plain plate at its quoted price', () {
      final c = controllerWith(twoJollofs(), [jollof]);

      // The menu price has moved to ₵55 since the customer ordered.
      c.add(product('p1', 55, name: 'Jollof'));

      expect(c.state.lines.length, 2);
      expect([for (final l in c.state.lines) l.quantity], [2, 1]);
      expect(c.state.subtotal, 2 * 50 + 65);
    });

    test('with no plain plate, one more from the grid is a new plain line', () {
      final c = controllerWith(
          order(items: [jollofWithChicken()], subtotal: 65), [jollof]);

      c.add(product('p1', 55, name: 'Jollof'));

      expect(c.state.lines.length, 2);
      final added = c.state.lines[1];
      expect(added.orderItemId, isNull);
      expect(added.unitPrice, 55, reason: 'added at the counter: today’s price');
      expect(added.isPlain, isTrue);
      expect(c.state.lines[0].quantity, 1,
          reason: 'the customer’s plate with options is left alone');
    });

    test('removing one plate leaves the other', () {
      final c = controllerWith(twoJollofs(), [jollof]);

      c.decrement(c.state.lines[0].key);

      expect(c.state.lines.single.modifierNames, ['Extra chicken']);
      expect(c.state.subtotal, 65);
    });

    test('the settle call names each order line, so the server keeps its options',
        () {
      final c =
          controllerWith(twoJollofs(), [jollof, product('p2', 8, name: 'Coke')]);

      c.increment(c.state.lines[1].key);
      c.add(product('p2', 8, name: 'Coke'));

      expect(
        [for (final i in c.state.activeTab.settleItems!) i.toJson()],
        [
          {'orderItemId': 'i1', 'productId': 'p1', 'quantity': 1},
          {'orderItemId': 'i2', 'productId': 'p1', 'quantity': 2},
          {'productId': 'p2', 'quantity': 1},
        ],
      );
    });

    test('a walk-in sale is keyed by product, as it always was', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(cartControllerProvider.notifier);

      c.add(product('p2', 8));
      c.add(product('p2', 8));
      c.increment('p2');
      c.decrement('p2');

      expect(c.state.lines.single.key, 'p2');
      expect(c.state.lines.single.quantity, 2);
      expect(c.state.activeTab.settleItems, isNull);
    });
  });

  group('resetting an edit', () {
    test('restores exactly the customer’s order', () {
      final c = controllerWith(order(), [product('p1', 40), product('p2', 8)]);

      c.add(product('p2', 8));
      c.increment(c.state.lines.first.key);
      c.resetOnlineOrder([product('p1', 40), product('p2', 8)]);

      expect(c.state.activeTab.isEditedFromOnlineOrder, isFalse);
      expect(c.state.lines.single.quantity, 1);
      expect(c.state.subtotal, 40);
    });
  });
}
