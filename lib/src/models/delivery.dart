import '../core/utils/json_utils.dart';
import 'enums.dart';
import 'sale.dart';
import 'session.dart';

class DeliveryZone {
  const DeliveryZone({
    required this.id,
    required this.name,
    required this.areas,
    required this.deliveryFee,
    required this.minOrderAmount,
    required this.estimatedTime,
    required this.isActive,
    required this.sortOrder,
    this.description,
  });

  final String id;
  final String name;
  final List<String> areas;
  final double deliveryFee;
  final double minOrderAmount;
  final int estimatedTime;
  final bool isActive;
  final int sortOrder;
  final String? description;

  factory DeliveryZone.fromJson(Map<String, dynamic> json) => DeliveryZone(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        areas: (json['areas'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        deliveryFee: asDouble(json['deliveryFee']),
        minOrderAmount: asDouble(json['minOrderAmount']),
        estimatedTime: asInt(json['estimatedTime']),
        isActive: asBool(json['isActive'], true),
        sortOrder: asInt(json['sortOrder']),
        description: asStringOrNull(json['description']),
      );
}

class DeliveryOrderItem {
  const DeliveryOrderItem({
    required this.id,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.total,
    this.notes,
  });

  final String id;
  final String productName;
  final double quantity;
  final double unitPrice;
  final double total;
  final String? notes;

  factory DeliveryOrderItem.fromJson(Map<String, dynamic> json) =>
      DeliveryOrderItem(
        id: json['id'].toString(),
        productName: (json['productName'] ?? '').toString(),
        quantity: asDouble(json['quantity']),
        unitPrice: asDouble(json['unitPrice']),
        total: asDouble(json['total']),
        notes: asStringOrNull(json['notes']),
      );
}

class DeliveryOrder {
  const DeliveryOrder({
    required this.id,
    required this.orderNumber,
    required this.deliveryAddress,
    required this.channel,
    required this.status,
    required this.subtotal,
    required this.deliveryFee,
    required this.total,
    required this.paymentMethod,
    required this.paymentStatus,
    required this.createdAt,
    required this.items,
    this.customer,
    this.zoneName,
    this.driver,
    this.customerNotes,
  });

  final String id;
  final String orderNumber;
  final String deliveryAddress;
  final OrderChannel channel;
  final DeliveryOrderStatus status;
  final double subtotal;
  final double deliveryFee;
  final double total;
  final PaymentMethod paymentMethod;
  final PaymentStatus paymentStatus;
  final DateTime createdAt;
  final List<DeliveryOrderItem> items;
  final SaleCustomerRef? customer;
  final String? zoneName;
  final NamedRef? driver;
  final String? customerNotes;

  factory DeliveryOrder.fromJson(Map<String, dynamic> json) => DeliveryOrder(
        id: json['id'].toString(),
        orderNumber: (json['orderNumber'] ?? '').toString(),
        deliveryAddress: (json['deliveryAddress'] ?? '').toString(),
        channel: OrderChannel.fromWire(json['channel'] as String?),
        status: DeliveryOrderStatus.fromWire(json['status'] as String?),
        subtotal: asDouble(json['subtotal']),
        deliveryFee: asDouble(json['deliveryFee']),
        total: asDouble(json['total']),
        paymentMethod: PaymentMethod.fromWire(json['paymentMethod'] as String?),
        paymentStatus: PaymentStatus.fromWire(json['paymentStatus'] as String?),
        createdAt: asDate(json['createdAt']),
        items: asMapList(json['items']).map(DeliveryOrderItem.fromJson).toList(),
        customer: json['customer'] is Map<String, dynamic>
            ? SaleCustomerRef.fromJson(json['customer'] as Map<String, dynamic>)
            : null,
        zoneName: (json['deliveryZone'] as Map<String, dynamic>?)?['name']?.toString(),
        driver: NamedRef.maybe(json['driver']),
        customerNotes: asStringOrNull(json['customerNotes']),
      );
}

class DeliveryStats {
  const DeliveryStats({
    required this.totalOrders,
    required this.totalRevenue,
    required this.totalDeliveryFees,
    required this.avgDeliveryTime,
  });

  final int totalOrders;
  final double totalRevenue;
  final double totalDeliveryFees;
  final double avgDeliveryTime;

  factory DeliveryStats.fromJson(Map<String, dynamic> json) => DeliveryStats(
        totalOrders: asInt(json['totalOrders']),
        totalRevenue: asDouble(json['totalRevenue']),
        totalDeliveryFees: asDouble(json['totalDeliveryFees']),
        avgDeliveryTime: asDouble(json['avgDeliveryTime']),
      );
}
