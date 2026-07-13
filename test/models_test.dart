import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/payouts/data/payout_repository.dart';
import 'package:foodbase_mobile/src/features/pos/application/cart_controller.dart';
import 'package:foodbase_mobile/src/models/models.dart';
import 'package:foodbase_mobile/src/models/provider_test_result.dart';

void main() {
  group('payout gateway status', () {
    // The four other providers (Hubtel, Resend, Paystack keys) send no severity.
    // They must keep working, falling back to `ok`.
    test('ProviderTestResult tolerates a missing severity', () {
      final r = ProviderTestResult.fromJson({'ok': true, 'message': 'fine'});
      expect(r.ok, isTrue);
      expect(r.severity, isNull);
    });

    // The live case: transfers ARE enabled (so ok: true) but the balance is empty,
    // which is a warning, not a green tick.
    test('ProviderTestResult carries a warning severity alongside ok: true', () {
      final r = ProviderTestResult.fromJson({
        'ok': true,
        'severity': 'warning',
        'funded': false,
        'message': 'Transfers ARE enabled — BUT the Paystack balance is GHS 0.00',
      });
      expect(r.ok, isTrue);
      expect(r.severity, 'warning');
    });

    // Shop owners get `gateway: null` — the central balance is platform money.
    // Parsing must not throw for them.
    test('PayoutStatus tolerates a null gateway (the shop owner response)', () {
      final s = PayoutStatus.fromJson({
        'config': {'enabled': true, 'platformFeePercent': 0, 'minPayoutCents': 1000},
        'balance': {'pendingCents': 1470, 'lifetimePaidCents': 0},
        'collectsCentrally': true,
        'gateway': null,
      });
      expect(s.gateway, isNull);
      expect(s.balance.pendingCents, 1470);
    });

    test('PayoutStatus parses a blocked gateway for platform staff', () {
      final s = PayoutStatus.fromJson({
        'config': {'enabled': true, 'platformFeePercent': 0, 'minPayoutCents': 1000},
        'balance': {'pendingCents': 1470, 'lifetimePaidCents': 0},
        'collectsCentrally': true,
        'gateway': {
          'availableCents': 0,
          'currency': 'GHS',
          'requiredCents': 1570, // 1470 + the GH₵1 momo transfer fee
          'funded': false,
          'blocked': true,
          'readable': true,
        },
      });
      expect(s.gateway, isNotNull);
      expect(s.gateway!.blocked, isTrue);
      expect(s.gateway!.requiredCents, 1570);
    });
  });

  group('lenient JSON parsing', () {
    test('Product parses string + numeric money fields', () {
      final p = Product.fromJson({
        'id': 'p1',
        'name': 'Jollof Rice',
        'costPrice': '8.5', // string decimal (backend sometimes does this)
        'sellingPrice': 15,
        'quantity': '3',
        'minStock': 5,
        'isActive': true,
        'category': {'id': 'c1', 'name': 'Mains', 'color': '#fff'},
      });

      expect(p.costPrice, 8.5);
      expect(p.sellingPrice, 15);
      expect(p.quantity, 3);
      expect(p.isLowStock, isTrue); // 3 <= 5
      expect(p.category?.name, 'Mains');
    });

    test('Sale parses items and totals', () {
      final sale = Sale.fromJson({
        'id': 's1',
        'receiptNumber': 'RCP-20260602-0001',
        'subtotal': '30',
        'discount': 0,
        'tax': '0',
        'total': 30,
        'paymentMethod': 'CASH',
        'paymentStatus': 'COMPLETED',
        'amountPaid': 50,
        'change': 20,
        'isVoided': false,
        'orderType': 'DINE_IN',
        'kitchenStatus': 'NEW',
        'userId': 'u1',
        'couponDiscount': 0,
        'createdAt': '2026-06-02T10:00:00.000Z',
        'items': [
          {
            'id': 'i1',
            'quantity': 2,
            'unitPrice': 15,
            'total': 30,
            'productId': 'p1',
            'productName': 'Jollof Rice',
          }
        ],
      });

      expect(sale.total, 30);
      expect(sale.paymentMethod, PaymentMethod.cash);
      expect(sale.itemCount, 2);
      expect(sale.items.single.productName, 'Jollof Rice');
    });
  });

  group('cart math', () {
    Product product(String id, double price) => Product.fromJson({
          'id': id,
          'name': 'P$id',
          'costPrice': 0,
          'sellingPrice': price,
          'quantity': 100,
          'minStock': 0,
          'isActive': true,
        });

    test('subtotal and item count aggregate across lines', () {
      final state = CartState.singleTab(const []);
      expect(state.isEmpty, isTrue);

      final withLines = CartState.singleTab([
        CartLine(product: product('1', 10), quantity: 2),
        CartLine(product: product('2', 5.5), quantity: 3),
      ]);

      expect(withLines.itemCount, 5);
      expect(withLines.subtotal, 10 * 2 + 5.5 * 3);
    });
  });
}
