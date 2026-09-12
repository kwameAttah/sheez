import '../core/utils/json_utils.dart';
import 'enums.dart';
import 'session.dart';

class SaleItemModifier {
  const SaleItemModifier({
    required this.groupName,
    required this.modifierName,
    required this.priceAdjustment,
  });

  final String groupName;
  final String modifierName;
  final double priceAdjustment;

  factory SaleItemModifier.fromJson(Map<String, dynamic> json) =>
      SaleItemModifier(
        groupName: (json['groupName'] ?? '').toString(),
        modifierName: (json['modifierName'] ?? '').toString(),
        priceAdjustment: asDouble(json['priceAdjustment']),
      );
}

class SaleItem {
  const SaleItem({
    required this.id,
    required this.quantity,
    required this.unitPrice,
    required this.total,
    required this.productId,
    required this.productName,
    this.productSku,
    this.modifiers = const [],
    this.modifierTotal = 0,
  });

  final String id;
  final double quantity;
  final double unitPrice;
  final double total;
  final String productId;
  final String productName;
  final String? productSku;
  final List<SaleItemModifier> modifiers;
  final double modifierTotal;

  factory SaleItem.fromJson(Map<String, dynamic> json) => SaleItem(
        id: json['id'].toString(),
        quantity: asDouble(json['quantity']),
        unitPrice: asDouble(json['unitPrice']),
        total: asDouble(json['total']),
        productId: (json['productId'] ?? '').toString(),
        productName: (json['productName'] ?? '').toString(),
        productSku: asStringOrNull(json['productSku']),
        modifiers:
            asMapList(json['modifiers']).map(SaleItemModifier.fromJson).toList(),
        modifierTotal: asDouble(json['modifierTotal']),
      );
}

class SalePayment {
  const SalePayment({
    required this.id,
    required this.paymentMethod,
    required this.amount,
    required this.change,
    this.amountTendered,
    this.reference,
  });

  final String id;
  final PaymentMethod paymentMethod;
  final double amount;
  final double change;
  final double? amountTendered;
  final String? reference;

  factory SalePayment.fromJson(Map<String, dynamic> json) => SalePayment(
        id: json['id'].toString(),
        paymentMethod: PaymentMethod.fromWire(json['paymentMethod'] as String?),
        amount: asDouble(json['amount']),
        change: asDouble(json['change']),
        amountTendered: asDoubleOrNull(json['amountTendered']),
        reference: asStringOrNull(json['reference']),
      );
}

class Sale {
  const Sale({
    required this.id,
    required this.receiptNumber,
    required this.subtotal,
    required this.discount,
    required this.tax,
    required this.total,
    required this.paymentMethod,
    required this.paymentStatus,
    required this.amountPaid,
    required this.change,
    required this.isVoided,
    required this.orderType,
    required this.kitchenStatus,
    required this.userId,
    required this.couponDiscount,
    required this.items,
    required this.createdAt,
    this.voidReason,
    this.voidedAt,
    this.tableNumber,
    this.user,
    this.session,
    this.customer,
    this.notes,
    this.customerNotes,
    this.payments = const [],
    this.pendingSync = false,
  });

  final String id;
  final String receiptNumber;
  final double subtotal;
  final double discount;
  final double tax;
  final double total;
  final PaymentMethod paymentMethod;
  final PaymentStatus paymentStatus;
  final double amountPaid;
  final double change;
  final bool isVoided;
  final OrderType orderType;
  final KitchenStatus kitchenStatus;
  final String userId;
  final double couponDiscount;
  final List<SaleItem> items;
  final DateTime createdAt;
  final String? voidReason;
  final DateTime? voidedAt;
  final String? tableNumber;
  final NamedRef? user;
  final NamedRef? session;
  final SaleCustomerRef? customer;
  final String? notes;

  /// What the customer typed at checkout ("Add a note for the kitchen"), carried
  /// across from the online order this sale settled. Null on a walk-in sale, and
  /// on any online sale settled before the server started copying it.
  final String? customerNotes;
  final List<SalePayment> payments;

  /// Transient (not from the server): true for an offline-created sale or an
  /// offline void still waiting to sync. Drives the "Pending sync" tag.
  final bool pendingSync;

  int get itemCount =>
      items.fold(0, (sum, i) => sum + i.quantity.round());

  factory Sale.fromJson(Map<String, dynamic> json) => Sale(
        id: json['id'].toString(),
        receiptNumber: (json['receiptNumber'] ?? '').toString(),
        subtotal: asDouble(json['subtotal']),
        discount: asDouble(json['discount']),
        tax: asDouble(json['tax']),
        total: asDouble(json['total']),
        paymentMethod: PaymentMethod.fromWire(json['paymentMethod'] as String?),
        paymentStatus: PaymentStatus.fromWire(json['paymentStatus'] as String?),
        amountPaid: asDouble(json['amountPaid']),
        change: asDouble(json['change']),
        isVoided: asBool(json['isVoided']),
        orderType: OrderType.fromWire(json['orderType'] as String?),
        kitchenStatus: KitchenStatus.fromWire(json['kitchenStatus'] as String?),
        userId: (json['userId'] ?? '').toString(),
        couponDiscount: asDouble(json['couponDiscount']),
        items: asMapList(json['items']).map(SaleItem.fromJson).toList(),
        createdAt: asDate(json['createdAt']),
        voidReason: asStringOrNull(json['voidReason']),
        voidedAt: asDateOrNull(json['voidedAt']),
        tableNumber: asStringOrNull(json['tableNumber']),
        user: NamedRef.maybe(json['user']),
        session: NamedRef.maybe(json['session']),
        customer: json['customer'] is Map<String, dynamic>
            ? SaleCustomerRef.fromJson(json['customer'] as Map<String, dynamic>)
            : null,
        notes: asStringOrNull(json['notes']),
        customerNotes: asStringOrNull(json['customerNotes']),
        payments: asMapList(json['payments']).map(SalePayment.fromJson).toList(),
        pendingSync:
            asBool(json['_pending']) || asBool(json['_voidPending']),
      );
}

class SaleCustomerRef {
  const SaleCustomerRef({required this.id, required this.name, this.phone});
  final String id;
  final String name;
  final String? phone;

  factory SaleCustomerRef.fromJson(Map<String, dynamic> json) => SaleCustomerRef(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        phone: asStringOrNull(json['phone']),
      );
}
