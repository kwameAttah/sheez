import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/application/cart_controller.dart';
import 'package:foodbase_mobile/src/models/models.dart';

void main() {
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
