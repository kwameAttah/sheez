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
    this.productId,
    this.notes,
    this.modifierNames = const [],
  });

  final String id;
  final String productName;
  final double quantity;

  /// Per-unit price the customer was QUOTED (already includes any modifier
  /// adjustments). Not necessarily today's catalog price.
  final double unitPrice;
  final double total;

  /// Catalog product this line was ordered from. Null only on non-catalog lines
  /// (gift packages). Needed to load the order into the POS register cart.
  final String? productId;

  /// What the customer wrote for this item ("no onions"), if anything.
  final String? notes;

  /// The options the customer chose ("Extra Shrimp"), in the order chosen.
  /// Their price is already inside [unitPrice].
  final List<String> modifierNames;

  /// Options then the note, for the line under the item name; null when the
  /// item is plain.
  String? get detailLine {
    final note = notes?.trim() ?? '';
    final parts = [...modifierNames, if (note.isNotEmpty) 'Note: $note'];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  factory DeliveryOrderItem.fromJson(Map<String, dynamic> json) =>
      DeliveryOrderItem(
        id: json['id'].toString(),
        productName: (json['productName'] ?? '').toString(),
        quantity: asDouble(json['quantity']),
        unitPrice: asDouble(json['unitPrice']),
        total: asDouble(json['total']),
        productId: asStringOrNull(json['productId']),
        notes: asStringOrNull(json['notes']),
        modifierNames: [
          for (final m in asMapList(json['modifiers']))
            if ((m['modifierName'] ?? '').toString().trim().isNotEmpty)
              m['modifierName'].toString().trim(),
        ],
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
    this.kitchenStatus,
    this.tax = 0,
    this.amountPaid = 0,
    this.couponCode,
    this.couponDiscount = 0,
    this.customer,
    this.zoneName,
    this.driver,
    this.customerNotes,
    this.orderType,
    this.externalSource,
    this.externalCode,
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

  /// Kitchen-prep stage when the KDS is in use. `null` when the kitchen is off
  /// (the order was never queued) — `SERVED` once cleared.
  final KitchenStatus? kitchenStatus;
  final double tax;

  /// What the customer has already paid (prepaid online). This is the amount
  /// CHARGED, so it can exceed [total] when an online processing fee applies —
  /// see [paidTowardsGoods], which is what the register may credit.
  final double amountPaid;

  /// Coupon the customer redeemed online. Already spent against this order, so
  /// the register preserves the discount rather than re-validating it.
  final String? couponCode;
  final double couponDiscount;
  final SaleCustomerRef? customer;
  final String? zoneName;
  final NamedRef? driver;
  final String? customerNotes;

  /// Where an order placed OUTSIDE our own storefront came from, e.g.
  /// `asetena-whatsapp`. Null for a storefront or phone order.
  ///
  /// A marketplace order is an ordinary online order in every other respect —
  /// it is on this same list, hits the kitchen and settles at the register — but
  /// the cashier is talking to a customer who is on WhatsApp, not on our site,
  /// and could not tell the two apart until this was surfaced.
  final String? externalSource;

  /// The short code the customer can quote in the chat, e.g. `ASE-LMCN`.
  final String? externalCode;

  /// True when this order came from an outside marketplace (WhatsApp).
  bool get isMarketplaceOrder => (externalSource ?? '').isNotEmpty;

  /// Whether the customer's phone is a real, dialable number.
  ///
  /// Marketplace orders placed before contact details were required carry an
  /// `asetena:prof_…` sentinel in the phone field — not a number, and the POS
  /// used to offer a Call button that stripped it to digits and dialled the
  /// remains. Legacy records keep that value, so the check stays.
  bool get hasDialableCustomerPhone {
    final phone = customer?.phone?.trim() ?? '';
    return phone.isNotEmpty && !phone.startsWith('asetena:');
  }

  /// Fulfillment intent (Delivery / Pickup / Dine-in) — derived server-side.
  /// `takeAway` == Pickup in this app's vocabulary. Null on legacy payloads.
  final OrderType? orderType;

  /// Whether this order has already been paid (e.g. prepaid online via
  /// Paystack) — the cashier only needs to mark it collected, not take payment.
  bool get isPaid => paymentStatus == PaymentStatus.completed;

  /// Whether the cashier can serve this order from the POS register cart.
  ///
  /// False for gift orders: their lines are gift PACKAGES with no catalog
  /// product behind them, so they can't be put in a product-keyed cart (or
  /// re-priced). Those keep the one-shot settle sheet.
  bool get isRegisterEditable =>
      items.isNotEmpty && items.every((i) => (i.productId ?? '').isNotEmpty);

  /// The part of [amountPaid] that paid for GOODS, which is all the register may
  /// credit against a new total. Capped at [total] because the charge can also
  /// carry the platform's online processing fee — that is not the shop's money,
  /// so it must not pay for food added at the counter. Mirrors the server's
  /// credit in `settleOnlineOrder`. A COMPLETED order that never recorded an
  /// amount (e.g. marked paid by hand) credits its full total.
  double get paidTowardsGoods {
    if (!isPaid) return 0;
    final paid = amountPaid > 0 ? amountPaid : total;
    return paid < total ? paid : total;
  }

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
    kitchenStatus: json['kitchenStatus'] == null
        ? null
        : KitchenStatus.fromWire(json['kitchenStatus'] as String?),
    tax: asDouble(json['tax']),
    amountPaid: asDouble(json['amountPaid']),
    couponCode: asStringOrNull(json['couponCode']),
    couponDiscount: asDouble(json['couponDiscount']),
    items: asMapList(json['items']).map(DeliveryOrderItem.fromJson).toList(),
    customer: json['customer'] is Map<String, dynamic>
        ? SaleCustomerRef.fromJson(json['customer'] as Map<String, dynamic>)
        : null,
    zoneName: (json['deliveryZone'] as Map<String, dynamic>?)?['name']
        ?.toString(),
    driver: NamedRef.maybe(json['driver']),
    customerNotes: asStringOrNull(json['customerNotes']),
    orderType: json['orderType'] == null
        ? null
        : OrderType.fromWire(json['orderType'] as String?),
    externalSource: asStringOrNull(json['externalSource']),
    externalCode: asStringOrNull(json['externalCode']),
  );
}

class DeliveryStats {
  const DeliveryStats({
    required this.totalOrders,
    required this.totalRevenue,
    required this.totalDeliveryFees,
    required this.avgDeliveryTime,
    required this.active,
    required this.delivered,
    required this.cancelled,
  });

  final int totalOrders;
  final double totalRevenue;
  final double totalDeliveryFees;

  /// Average minutes between dispatch and delivery for delivered orders.
  final double avgDeliveryTime;
  final int active;
  final int delivered;
  final int cancelled;

  factory DeliveryStats.fromJson(Map<String, dynamic> json) => DeliveryStats(
    totalOrders: asInt(json['totalOrders']),
    totalRevenue: asDouble(json['totalRevenue']),
    totalDeliveryFees: asDouble(json['totalDeliveryFees']),
    avgDeliveryTime: asDouble(json['avgDeliveryTime']),
    active: asInt(json['active']),
    delivered: asInt(json['delivered']),
    cancelled: asInt(json['cancelled']),
  );
}
