import 'package:uuid/uuid.dart';

import '../../../core/utils/json_utils.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../pos/application/cart_controller.dart';
import '../../pos/data/pos_repository.dart';
import '../data/cache_store.dart';
import '../data/sync_models.dart';

const _uuid = Uuid();

/// Builds offline transactions and writes them to the outbox + local cache.
/// Authoritative totals/receipt are (re)computed server-side at sync time; the
/// values here are for the immediate on-device receipt only.
class OfflineCheckout {
  OfflineCheckout(this._cache);

  final CacheStore _cache;

  /// Queue an offline sale and return a locally-rendered [Sale] for the receipt.
  Future<Sale> enqueueSale({
    required CreateSaleInput input,
    required CartState cart,
    required StoreSettings settings,
  }) async {
    final now = DateTime.now();
    final subtotal = cart.subtotal;
    final discount = input.discount ?? 0;
    final taxable = (subtotal - discount).clamp(0, double.infinity).toDouble();
    final tax = settings.taxEnabled ? _estimateTax(taxable) : 0.0;
    final total = taxable + tax;

    final receiptNumber = await _cache.nextOfflineReceiptNumber(now);
    final idempotencyKey = _uuid.v4();

    // Optimistic local stock decrement so the catalog reflects the sale offline.
    for (final line in cart.lines) {
      await _cache.adjustProductQuantity(
          line.product.id, -line.quantity.toDouble());
    }

    final item = OutboxItem(
      idempotencyKey: idempotencyKey,
      type: OutboxType.createSale,
      payload: input.toJson(),
      createdAt: now,
    );
    await _cache.putOutbox(item);

    final saleMap = _localSaleMap(
      idempotencyKey: idempotencyKey,
      receiptNumber: receiptNumber,
      input: input,
      cart: cart,
      subtotal: subtotal,
      discount: discount,
      tax: tax,
      total: total,
      createdAt: now,
    );
    // Persist so the offline sale shows in the Sales page history immediately.
    await _cache.prependSale(saleMap);
    return Sale.fromJson(saleMap);
  }

  /// Queue a new customer captured offline (synced as a standalone record).
  Future<void> enqueueCustomer(
      {required String name, required String phone, String? email}) async {
    final item = OutboxItem(
      idempotencyKey: _uuid.v4(),
      type: OutboxType.createCustomer,
      payload: {
        'name': name,
        'phone': phone,
        if (email != null && email.isNotEmpty) 'email': email,
      },
      createdAt: DateTime.now(),
    );
    await _cache.putOutbox(item);
  }

  /// Sum of all cached "applies to all" tax rates (non-compounding; the server
  /// recomputes the authoritative figure on sync).
  double _estimateTax(double taxable) {
    double tax = 0;
    for (final rate in _cache.taxRates()) {
      tax += taxable * asDouble(rate['rate']) / 100.0;
    }
    return (tax * 100).roundToDouble() / 100;
  }

  Map<String, dynamic> _localSaleMap({
    required String idempotencyKey,
    required String receiptNumber,
    required CreateSaleInput input,
    required CartState cart,
    required double subtotal,
    required double discount,
    required double tax,
    required double total,
    required DateTime createdAt,
  }) {
    final change =
        (input.amountPaid - total).clamp(0, double.infinity).toDouble();
    return {
      'id': idempotencyKey,
      'receiptNumber': receiptNumber,
      'subtotal': subtotal,
      'discount': discount,
      'tax': tax,
      'total': total,
      'paymentMethod': input.paymentMethod.wire,
      'paymentStatus': 'COMPLETED',
      'amountPaid': input.amountPaid,
      'change': change,
      'isVoided': false,
      'orderType': input.orderType.wire,
      'kitchenStatus': 'NEW',
      'userId': '',
      'couponDiscount': 0,
      'createdAt': createdAt.toIso8601String(),
      'notes': '[OFFLINE]',
      'items': [
        for (final line in cart.lines)
          {
            'id': line.product.id,
            'quantity': line.quantity,
            'unitPrice': line.product.sellingPrice,
            'total': line.lineTotal,
            'productId': line.product.id,
            'productName': line.product.name,
          },
      ],
    };
  }
}
