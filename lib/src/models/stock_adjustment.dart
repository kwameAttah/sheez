import '../core/utils/json_utils.dart';
import 'enums.dart';
import 'session.dart';

class StockAdjustment {
  const StockAdjustment({
    required this.id,
    required this.type,
    required this.quantity,
    required this.previousQty,
    required this.newQty,
    required this.productId,
    required this.createdAt,
    this.reason,
    this.reference,
    this.product,
    this.user,
  });

  final String id;
  final StockAdjustmentType type;
  final double quantity;
  final double previousQty;
  final double newQty;
  final String productId;
  final DateTime createdAt;
  final String? reason;
  final String? reference;
  final StockProductRef? product;
  final NamedRef? user;

  factory StockAdjustment.fromJson(Map<String, dynamic> json) => StockAdjustment(
        id: json['id'].toString(),
        type: StockAdjustmentType.fromWire(json['type'] as String?),
        quantity: asDouble(json['quantity']),
        previousQty: asDouble(json['previousQty']),
        newQty: asDouble(json['newQty']),
        productId: (json['productId'] ?? '').toString(),
        createdAt: asDate(json['createdAt']),
        reason: asStringOrNull(json['reason']),
        reference: asStringOrNull(json['reference']),
        product: json['product'] is Map<String, dynamic>
            ? StockProductRef.fromJson(json['product'] as Map<String, dynamic>)
            : null,
        user: NamedRef.maybe(json['user']),
      );
}

class StockProductRef {
  const StockProductRef({required this.id, required this.name, this.sku});
  final String id;
  final String name;
  final String? sku;

  factory StockProductRef.fromJson(Map<String, dynamic> json) => StockProductRef(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        sku: asStringOrNull(json['sku']),
      );
}

/// Summary block returned by `GET /stock`.
class StockSummary {
  const StockSummary({
    required this.totalProducts,
    required this.totalValue,
    required this.lowStockCount,
  });

  final int totalProducts;
  final double totalValue;
  final int lowStockCount;

  factory StockSummary.fromJson(Map<String, dynamic> json) => StockSummary(
        totalProducts: asInt(json['totalProducts']),
        totalValue: asDouble(json['totalValue']),
        lowStockCount: asInt(json['lowStockCount']),
      );
}
