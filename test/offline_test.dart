import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:foodbase_mobile/src/features/offline/data/cache_store.dart';
import 'package:foodbase_mobile/src/features/offline/data/sync_models.dart';
import 'package:foodbase_mobile/src/features/offline/application/offline_checkout.dart';
import 'package:foodbase_mobile/src/features/pos/application/cart_controller.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/models/models.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('foodbase_offline_test');
    Hive.init(tempDir.path);
  });

  tearDown(() async {
    await Hive.deleteFromDisk();
    await tempDir.delete(recursive: true);
  });

  Product product(String id, double price, {double qty = 100}) =>
      Product.fromJson({
        'id': id,
        'name': 'P$id',
        'costPrice': 0,
        'sellingPrice': price,
        'quantity': qty,
        'minStock': 0,
        'isActive': true,
      });

  group('OutboxItem', () {
    test('round-trips through a map', () {
      final item = OutboxItem(
        idempotencyKey: 'key-1',
        type: OutboxType.createSale,
        payload: {'items': [], 'paymentMethod': 'CASH'},
        createdAt: DateTime.parse('2026-06-02T10:00:00.000Z'),
        retries: 2,
        lastError: 'boom',
      );
      final restored = OutboxItem.fromMap(item.toMap());
      expect(restored.idempotencyKey, 'key-1');
      expect(restored.type, OutboxType.createSale);
      expect(restored.retries, 2);
      expect(restored.lastError, 'boom');
      expect(restored.payload['paymentMethod'], 'CASH');
    });
  });

  group('CacheStore', () {
    test('offline receipt counter increments per day and resets next day', () async {
      final cache = CacheStore('t1');
      await cache.open();

      final day1 = DateTime(2026, 6, 2);
      expect(await cache.nextOfflineReceiptNumber(day1), 'OFF-20260602-0001');
      expect(await cache.nextOfflineReceiptNumber(day1), 'OFF-20260602-0002');

      final day2 = DateTime(2026, 6, 3);
      expect(await cache.nextOfflineReceiptNumber(day2), 'OFF-20260603-0001');
    });

    test('stock adjustment decrements cached quantity', () async {
      final cache = CacheStore('t1');
      await cache.open();
      await cache.putProducts([
        {'id': 'p1', 'name': 'P', 'sellingPrice': 5, 'quantity': 10, 'minStock': 0},
      ]);
      await cache.adjustProductQuantity('p1', -3);
      expect(cache.product('p1')!['quantity'], 7);
    });
  });

  group('OfflineCheckout', () {
    test('enqueues a sale, decrements stock, and returns a local OFF- receipt',
        () async {
      final cache = CacheStore('t1');
      await cache.open();
      final p = product('p1', 10, qty: 5);
      await cache.putProducts([
        {
          'id': 'p1',
          'name': 'P',
          'sellingPrice': 10,
          'quantity': 5,
          'minStock': 0,
        },
      ]);
      await cache.putTaxRates([
        {'id': 'vat', 'name': 'VAT', 'rate': 10, 'computeOrder': 0},
      ]);

      final cart = CartState.singleTab([CartLine(product: p, quantity: 2)]);
      const input = CreateSaleInput(
        items: [CreateSaleLine(productId: 'p1', quantity: 2)],
        paymentMethod: PaymentMethod.cash,
        amountPaid: 25,
      );

      final checkout = OfflineCheckout(cache);
      final sale = await checkout.enqueueSale(
        input: input,
        cart: cart,
        settings: StoreSettings.fromJson(const {'taxEnabled': true}),
      );

      // subtotal 20, tax 10% = 2, total 22.
      expect(sale.subtotal, 20);
      expect(sale.tax, 2);
      expect(sale.total, 22);
      expect(sale.change, 3); // 25 tendered - 22
      expect(sale.receiptNumber.startsWith('OFF-'), isTrue);

      // Stock optimistically decremented 5 -> 3.
      expect(cache.product('p1')!['quantity'], 3);

      // Sale queued exactly once.
      expect(cache.pendingItems().length, 1);
      expect(cache.pendingItems().single.type, OutboxType.createSale);
    });

    test('tax is skipped when taxEnabled is false', () async {
      final cache = CacheStore('t1');
      await cache.open();
      final p = product('p1', 10);
      await cache.putTaxRates([
        {'id': 'vat', 'name': 'VAT', 'rate': 10, 'computeOrder': 0},
      ]);
      final cart = CartState.singleTab([CartLine(product: p, quantity: 1)]);
      final sale = await OfflineCheckout(cache).enqueueSale(
        input: const CreateSaleInput(
          items: [CreateSaleLine(productId: 'p1', quantity: 1)],
          paymentMethod: PaymentMethod.cash,
          amountPaid: 10,
        ),
        cart: cart,
        settings: StoreSettings.fromJson(const {'taxEnabled': false}),
      );
      expect(sale.tax, 0);
      expect(sale.total, 10);
    });
  });
}
