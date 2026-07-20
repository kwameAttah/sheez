import '../../../core/utils/json_utils.dart';
import '../../pre_orders/data/pre_orders_models.dart';
import '../../storefront/data/storefront_models.dart';

/// DTOs for the customer-facing **link-only pre-ordering** page (`/p/:slug/:token`).
/// Ported 1:1 from the React client's `client/src/api/private-order.ts`.
///
/// IMPORTANT — units: every money field here (`total`, `subtotal`, `deliveryFee`,
/// `tax`, `amountPaid`, `refundAmount`, …) is a **major-currency number**
/// (e.g. `45.0` = ₵45.00), NOT integer cents. Dates carried as plain strings
/// (`date`, `deliveryDate`) are UTC `YYYY-MM-DD`; instant fields (`createdAt`,
/// `orderCutoffAt`, cutoffs, stage timestamps) are ISO-8601 instants.
///
/// Reused types are re-exported here so the page/checkout/tracking UI can import
/// this one file for the whole pre-order data contract:
export '../../pre_orders/data/pre_orders_models.dart'
    show CheckoutFormConfig, CheckoutCustomField, FieldToggle;
export '../../storefront/data/storefront_models.dart'
    show
        MenuResponse,
        MenuProduct,
        MenuCategory,
        DeliveryZone,
        PublicOrderLine,
        OrderLineSummary,
        PaymentInitResult,
        PaymentVerifyResult;

/// Wire values for [PreOrderInput.orderType].
class PreOrderType {
  static const delivery = 'DELIVERY';
  static const pickup = 'PICKUP';
}

/// Wire values for [PreOrderInput.paymentMethod].
class PreOrderPayMethod {
  static const payLater = 'PAY_LATER';
  static const paystack = 'PAYSTACK';
}

// ---------------------------------------------------------------------------
// Config (GET /config)
// ---------------------------------------------------------------------------

/// Store branding for the pre-order header (subset of the storefront's branding).
class PreOrderStore {
  const PreOrderStore({
    required this.name,
    required this.currencySymbol,
    this.primaryColor,
    this.storefrontBackgroundUrl,
    this.logo,
    this.phone,
  });

  final String name;
  final String currencySymbol;

  /// Tenant brand colour as `#RRGGBB` (or null → default terracotta). Kept as a
  /// String; resolved to a [BrandPalette] by `preOrderBrandPaletteProvider`.
  final String? primaryColor;

  /// Tenant-set landing-page background image URL (or null → flat default
  /// background). Rendered behind a readability scrim by `SfBackdrop`.
  final String? storefrontBackgroundUrl;
  final String? logo;
  final String? phone;

  factory PreOrderStore.fromJson(Map<String, dynamic> j) => PreOrderStore(
        name: (j['name'] ?? 'Store').toString(),
        // Mirrors the React page's `config?.store.currencySymbol || 'GH₵'`.
        currencySymbol: (j['currencySymbol'] ?? 'GH₵').toString(),
        primaryColor: asStringOrNull(j['primaryColor']),
        storefrontBackgroundUrl:
            asStringOrNull(j['storefrontBackgroundUrl']),
        logo: asStringOrNull(j['logo']),
        phone: asStringOrNull(j['phone']),
      );
}

/// The pre-order link's public config: store branding, what payment methods are
/// on, delivery zones, and the checkout form to render.
class PreOrderConfig {
  const PreOrderConfig({
    required this.store,
    required this.linkName,
    required this.payLaterEnabled,
    required this.onlinePayEnabled,
    required this.paystackPublicKey,
    required this.deliveryZones,
    required this.checkoutForm,
    this.onlineProcessingFeePercent = 0,
    this.termsEnabled = false,
    this.termsText,
    this.termsVersion = 0,
  });

  final PreOrderStore store;
  final String linkName;
  final bool payLaterEnabled;
  final bool onlinePayEnabled;
  final String? paystackPublicKey;
  final List<DeliveryZone> deliveryZones;
  final CheckoutFormConfig checkoutForm;

  /// Online processing fee (%) added to the total when paying online. 0 = none.
  final double onlineProcessingFeePercent;

  /// Storefront Terms of Service + Refund Policy. When [termsEnabled] the
  /// customer must accept [termsText] before placing a pre-order; [termsVersion]
  /// is stamped onto the order. Text is null when the tenant has terms off.
  final bool termsEnabled;
  final String? termsText;
  final int termsVersion;

  /// Online payment is offered only when enabled AND a public key exists —
  /// mirrors the web page's `onlinePayEnabled && paystackPublicKey`.
  bool get canPayOnline =>
      onlinePayEnabled &&
      (paystackPublicKey != null && paystackPublicKey!.isNotEmpty);

  factory PreOrderConfig.fromJson(Map<String, dynamic> j) => PreOrderConfig(
        store: PreOrderStore.fromJson(
            (j['store'] as Map<String, dynamic>?) ?? const {}),
        linkName: (j['linkName'] ?? '').toString(),
        payLaterEnabled: asBool(j['payLaterEnabled']),
        onlinePayEnabled: asBool(j['onlinePayEnabled']),
        paystackPublicKey: asStringOrNull(j['paystackPublicKey']),
        deliveryZones:
            asMapList(j['deliveryZones']).map(DeliveryZone.fromJson).toList(),
        checkoutForm: CheckoutFormConfig.fromJson(
            (j['checkoutForm'] as Map<String, dynamic>?) ?? const {}),
        onlineProcessingFeePercent:
            (j['onlineProcessingFeePercent'] as num?)?.toDouble() ?? 0,
        termsEnabled: asBool(j['termsEnabled']),
        termsText: asStringOrNull(j['termsText']),
        termsVersion: (j['termsVersion'] as num?)?.toInt() ?? 0,
      );
}

// ---------------------------------------------------------------------------
// Availability (GET /availability?month=YYYY-MM)
// ---------------------------------------------------------------------------

/// One calendar day's pre-order availability. [date] is UTC `YYYY-MM-DD`; the
/// cutoffs are ISO instants (nullable when the day isn't orderable).
class DayAvailability {
  const DayAvailability({
    required this.date,
    required this.orderable,
    required this.closed,
    this.orderCutoffAt,
    this.cancelCutoffAt,
  });

  final String date;
  final bool orderable;
  final bool closed;
  final String? orderCutoffAt;
  final String? cancelCutoffAt;

  factory DayAvailability.fromJson(Map<String, dynamic> j) => DayAvailability(
        date: (j['date'] ?? '').toString(),
        orderable: asBool(j['orderable']),
        closed: asBool(j['closed']),
        orderCutoffAt: asStringOrNull(j['orderCutoffAt']),
        cancelCutoffAt: asStringOrNull(j['cancelCutoffAt']),
      );
}

// ---------------------------------------------------------------------------
// Day menu (GET /menu?date=YYYY-MM-DD)
// ---------------------------------------------------------------------------

/// The menu offered for a specific pre-order [date], plus that day's cutoffs.
/// The wire shape is a [MenuResponse] with extra `date`/cutoff fields at the top
/// level, so [menu] is parsed from the same JSON object.
class PreOrderDayMenu {
  const PreOrderDayMenu({
    required this.menu,
    required this.date,
    this.orderCutoffAt,
    this.cancelCutoffAt,
  });

  final MenuResponse menu;
  final String date;
  final String? orderCutoffAt;
  final String? cancelCutoffAt;

  factory PreOrderDayMenu.fromJson(Map<String, dynamic> j) => PreOrderDayMenu(
        menu: MenuResponse.fromJson(j),
        date: (j['date'] ?? '').toString(),
        orderCutoffAt: asStringOrNull(j['orderCutoffAt']),
        cancelCutoffAt: asStringOrNull(j['cancelCutoffAt']),
      );
}

// ---------------------------------------------------------------------------
// Create order (POST /orders)
// ---------------------------------------------------------------------------

/// The create-pre-order request body. Optional keys are omitted when empty,
/// matching `PrivateOrderPage.tsx`'s `buildOrderInput`.
class PreOrderInput {
  const PreOrderInput({
    required this.date,
    required this.orderType,
    required this.name,
    required this.phone,
    this.address,
    this.email,
    required this.items,
    this.notes,
    this.customFields = const [],
    required this.paymentMethod,
    this.deliveryZoneId,
    this.termsAcceptedVersion,
  });

  /// UTC `YYYY-MM-DD` of the delivery day.
  final String date;

  /// [PreOrderType.delivery] or [PreOrderType.pickup].
  final String orderType;

  final String name;
  final String phone;

  /// Delivery address (DELIVERY only; omitted when null/blank).
  final String? address;

  /// Customer email (omitted when null/blank).
  final String? email;

  final List<PublicOrderLine> items;

  /// Order notes (omitted when null/blank).
  final String? notes;

  /// Answers to the admin-built custom checkout fields. `value` is a
  /// `String | num | bool`. Omitted entirely when empty.
  final List<({String id, Object value})> customFields;

  /// [PreOrderPayMethod.payLater] or [PreOrderPayMethod.paystack].
  final String paymentMethod;

  /// Chosen delivery zone (DELIVERY only; omitted when null/blank).
  final String? deliveryZoneId;

  /// Set when the tenant has terms enabled: the customer accepted, and this is
  /// the policy version they saw. Sent as `termsAcceptance`; omitted otherwise.
  final int? termsAcceptedVersion;

  Map<String, dynamic> toJson() => {
        'date': date,
        'orderType': orderType,
        'customer': {
          'name': name.trim(),
          'phone': phone.trim(),
          if (address != null && address!.trim().isNotEmpty)
            'address': address!.trim(),
          if (email != null && email!.trim().isNotEmpty) 'email': email!.trim(),
        },
        'items': items.map((l) => l.toJson()).toList(),
        if (notes != null && notes!.trim().isNotEmpty) 'notes': notes!.trim(),
        if (customFields.isNotEmpty)
          'customFields':
              customFields.map((f) => {'id': f.id, 'value': f.value}).toList(),
        'paymentMethod': paymentMethod,
        if (deliveryZoneId != null && deliveryZoneId!.isNotEmpty)
          'deliveryZoneId': deliveryZoneId,
        if (termsAcceptedVersion != null)
          'termsAcceptance': {'accepted': true, 'version': termsAcceptedVersion},
      };
}

/// The create-order response — enough to show the confirmation screen.
class PreOrderResponse {
  const PreOrderResponse({
    required this.orderId,
    required this.orderNumber,
    required this.trackingCode,
    required this.status,
    required this.deliveryDate,
    required this.orderType,
    required this.total,
    required this.items,
    this.createdAt,
  });

  final String orderId;
  final String orderNumber;
  final String trackingCode;
  final String status;

  /// UTC `YYYY-MM-DD`.
  final String deliveryDate;

  /// 'DELIVERY' | 'PICKUP'.
  final String orderType;
  final num total;
  final List<OrderLineSummary> items;
  final DateTime? createdAt;

  factory PreOrderResponse.fromJson(Map<String, dynamic> j) => PreOrderResponse(
        orderId: (j['orderId'] ?? '').toString(),
        orderNumber: (j['orderNumber'] ?? '').toString(),
        trackingCode: (j['trackingCode'] ?? '').toString(),
        status: (j['status'] ?? 'PENDING').toString(),
        deliveryDate: (j['deliveryDate'] ?? '').toString(),
        orderType: (j['orderType'] ?? '').toString(),
        total: asDouble(j['total']),
        items: asMapList(j['items']).map(OrderLineSummary.fromJson).toList(),
        createdAt: asDateOrNull(j['createdAt']),
      );
}

// ---------------------------------------------------------------------------
// Multi-day batch (POST /orders/batch) — one checkout across several days.
// ---------------------------------------------------------------------------

/// One day within a multi-day checkout: its delivery date + that day's lines.
class PreOrderBatchDayInput {
  const PreOrderBatchDayInput({required this.date, required this.items, this.notes});

  final String date;
  final List<PublicOrderLine> items;
  final String? notes;

  Map<String, dynamic> toJson() => {
        'date': date,
        'items': items.map((l) => l.toJson()).toList(),
        if (notes != null && notes!.trim().isNotEmpty) 'notes': notes!.trim(),
      };
}

/// The multi-day create request. Shared customer/fulfilment fields apply to
/// every day; only [days] varies. Mirrors [PreOrderInput.toJson] so the two
/// builders stay consistent.
class PreOrderBatchInput {
  const PreOrderBatchInput({
    required this.days,
    required this.orderType,
    required this.name,
    required this.phone,
    this.address,
    this.email,
    this.notes,
    this.customFields = const [],
    required this.paymentMethod,
    this.deliveryZoneId,
    this.termsAcceptedVersion,
  });

  final List<PreOrderBatchDayInput> days;
  final String orderType;
  final String name;
  final String phone;
  final String? address;
  final String? email;
  final String? notes;
  final List<({String id, Object value})> customFields;
  final String paymentMethod;
  final String? deliveryZoneId;

  /// One acceptance covers the whole batch (same as the single-order flow).
  final int? termsAcceptedVersion;

  Map<String, dynamic> toJson() => {
        'days': days.map((d) => d.toJson()).toList(),
        'orderType': orderType,
        'customer': {
          'name': name.trim(),
          'phone': phone.trim(),
          if (address != null && address!.trim().isNotEmpty)
            'address': address!.trim(),
          if (email != null && email!.trim().isNotEmpty) 'email': email!.trim(),
        },
        if (notes != null && notes!.trim().isNotEmpty) 'notes': notes!.trim(),
        if (customFields.isNotEmpty)
          'customFields':
              customFields.map((f) => {'id': f.id, 'value': f.value}).toList(),
        'paymentMethod': paymentMethod,
        if (deliveryZoneId != null && deliveryZoneId!.isNotEmpty)
          'deliveryZoneId': deliveryZoneId,
        if (termsAcceptedVersion != null)
          'termsAcceptance': {'accepted': true, 'version': termsAcceptedVersion},
      };
}

/// One order inside a batch response (one per delivery day).
class PreOrderBatchOrderSummary {
  const PreOrderBatchOrderSummary({
    required this.orderId,
    required this.orderNumber,
    required this.trackingCode,
    required this.deliveryDate,
    required this.status,
    required this.total,
    required this.items,
  });

  final String orderId;
  final String orderNumber;
  final String trackingCode;
  final String deliveryDate;
  final String status;
  final num total;
  final List<OrderLineSummary> items;

  factory PreOrderBatchOrderSummary.fromJson(Map<String, dynamic> j) =>
      PreOrderBatchOrderSummary(
        orderId: (j['orderId'] ?? '').toString(),
        orderNumber: (j['orderNumber'] ?? '').toString(),
        trackingCode: (j['trackingCode'] ?? '').toString(),
        deliveryDate: (j['deliveryDate'] ?? '').toString(),
        status: (j['status'] ?? 'PENDING').toString(),
        total: asDouble(j['total']),
        items: asMapList(j['items']).map(OrderLineSummary.fromJson).toList(),
      );
}

/// The multi-day create response.
class PreOrderBatchResponse {
  const PreOrderBatchResponse({
    required this.batchId,
    required this.dayCount,
    required this.grandTotal,
    required this.orders,
  });

  final String batchId;
  final int dayCount;
  final num grandTotal;
  final List<PreOrderBatchOrderSummary> orders;

  factory PreOrderBatchResponse.fromJson(Map<String, dynamic> j) =>
      PreOrderBatchResponse(
        batchId: (j['batchId'] ?? '').toString(),
        dayCount: asInt(j['dayCount']),
        grandTotal: asDouble(j['grandTotal']),
        orders: asMapList(j['orders'])
            .map(PreOrderBatchOrderSummary.fromJson)
            .toList(),
      );
}

// ---------------------------------------------------------------------------
// Track order (GET /orders/:code)
// ---------------------------------------------------------------------------

/// Whether/how the customer may still cancel this order, and the refund on offer.
class PreOrderCancellation {
  const PreOrderCancellation({
    required this.allowed,
    this.reason,
    required this.refundPct,
    required this.refundAmount,
    this.deadline,
    required this.phase,
    this.storeCreditEnabled = false,
    this.storeCreditAmount = 0,
  });

  final bool allowed;
  final String? reason;
  final num refundPct;
  final num refundAmount;

  /// ISO instant of the cancellation deadline.
  final String? deadline;

  /// 'FULL' | 'PARTIAL' | 'CLOSED'.
  final String phase;

  /// Whether the customer may take store credit instead of a cash refund, and
  /// how much that credit is worth.
  final bool storeCreditEnabled;
  final num storeCreditAmount;

  factory PreOrderCancellation.fromJson(Map<String, dynamic> j) =>
      PreOrderCancellation(
        allowed: asBool(j['allowed']),
        reason: asStringOrNull(j['reason']),
        refundPct: asDouble(j['refundPct']),
        refundAmount: asDouble(j['refundAmount']),
        deadline: asStringOrNull(j['deadline']),
        phase: (j['phase'] ?? 'CLOSED').toString(),
        storeCreditEnabled: asBool(j['storeCreditEnabled']),
        storeCreditAmount: asDouble(j['storeCreditAmount']),
      );
}

/// A sibling order on the same link, unlocked by presenting a valid tracking
/// code (the code is the password; no phone-only lookup).
class PreOrderOtherOrder {
  const PreOrderOtherOrder({
    required this.trackingCode,
    required this.orderNumber,
    this.deliveryDate,
    required this.status,
    required this.paymentStatus,
    required this.total,
  });

  final String trackingCode;
  final String orderNumber;
  final String? deliveryDate;
  final String status;
  final String paymentStatus;
  final num total;

  factory PreOrderOtherOrder.fromJson(Map<String, dynamic> j) =>
      PreOrderOtherOrder(
        trackingCode: (j['trackingCode'] ?? '').toString(),
        orderNumber: (j['orderNumber'] ?? '').toString(),
        deliveryDate: asStringOrNull(j['deliveryDate']),
        status: (j['status'] ?? '').toString(),
        paymentStatus: (j['paymentStatus'] ?? '').toString(),
        total: asDouble(j['total']),
      );
}

/// Full tracked-order detail for the tracking screen.
class PreOrderTracked {
  const PreOrderTracked({
    required this.orderNumber,
    required this.trackingCode,
    required this.orderId,
    required this.status,
    required this.paymentStatus,
    required this.awaitingPayment,
    this.refundStatus,
    this.refundAmount,
    this.deliveryDate,
    required this.orderType,
    this.customerName,
    required this.items,
    required this.subtotal,
    required this.deliveryFee,
    required this.tax,
    required this.total,
    required this.amountPaid,
    this.createdAt,
    this.preparingAt,
    this.readyAt,
    this.dispatchedAt,
    this.deliveredAt,
    required this.cancellation,
    required this.otherOrders,
  });

  final String orderNumber;
  final String trackingCode;

  /// The order's id — needed to re-open the Paystack checkout for a pay-online
  /// order the customer never finished paying for.
  final String orderId;
  final String status;
  final String paymentStatus;

  /// The customer chose to pay online and hasn't paid yet. NOT the same as a
  /// pay-later order, which also rests at [paymentStatus] `PENDING` — this one is
  /// invisible to the shop and gets auto-cancelled after 30 minutes, so it must
  /// never be shown as "Pay later".
  final bool awaitingPayment;

  /// NONE | PROCESSING | REFUNDED | REFUND_PENDING | null.
  final String? refundStatus;
  final num? refundAmount;

  /// UTC `YYYY-MM-DD`.
  final String? deliveryDate;

  /// 'DELIVERY' | 'PICKUP'.
  final String orderType;
  final String? customerName;
  final List<OrderLineSummary> items;
  final num subtotal;
  final num deliveryFee;
  final num tax;
  final num total;
  final num amountPaid;
  final DateTime? createdAt;
  final DateTime? preparingAt;
  final DateTime? readyAt;
  final DateTime? dispatchedAt;
  final DateTime? deliveredAt;
  final PreOrderCancellation cancellation;
  final List<PreOrderOtherOrder> otherOrders;

  factory PreOrderTracked.fromJson(Map<String, dynamic> j) {
    final customer = j['customer'];
    return PreOrderTracked(
      orderNumber: (j['orderNumber'] ?? '').toString(),
      trackingCode: (j['trackingCode'] ?? '').toString(),
      orderId: (j['orderId'] ?? '').toString(),
      status: (j['status'] ?? '').toString(),
      paymentStatus: (j['paymentStatus'] ?? '').toString(),
      awaitingPayment: j['awaitingPayment'] == true,
      refundStatus: asStringOrNull(j['refundStatus']),
      refundAmount:
          j['refundAmount'] == null ? null : asDouble(j['refundAmount']),
      deliveryDate: asStringOrNull(j['deliveryDate']),
      orderType: (j['orderType'] ?? '').toString(),
      customerName: customer is Map ? asStringOrNull(customer['name']) : null,
      items: asMapList(j['items']).map(OrderLineSummary.fromJson).toList(),
      subtotal: asDouble(j['subtotal']),
      deliveryFee: asDouble(j['deliveryFee']),
      tax: asDouble(j['tax']),
      total: asDouble(j['total']),
      amountPaid: asDouble(j['amountPaid']),
      createdAt: asDateOrNull(j['createdAt']),
      preparingAt: asDateOrNull(j['preparingAt']),
      readyAt: asDateOrNull(j['readyAt']),
      dispatchedAt: asDateOrNull(j['dispatchedAt']),
      deliveredAt: asDateOrNull(j['deliveredAt']),
      cancellation: PreOrderCancellation.fromJson(
          (j['cancellation'] as Map<String, dynamic>?) ?? const {}),
      otherOrders:
          asMapList(j['otherOrders']).map(PreOrderOtherOrder.fromJson).toList(),
    );
  }
}

// ---------------------------------------------------------------------------
// Cancel order (POST /orders/:code/cancel)
// ---------------------------------------------------------------------------

class PreOrderCancelResult {
  const PreOrderCancelResult({
    required this.orderNumber,
    required this.status,
    this.refundStatus,
    required this.refundAmount,
    required this.refundPct,
    required this.refunded,
    this.storeCreditAmount = 0,
  });

  final String orderNumber;
  final String status;
  final String? refundStatus;
  final num refundAmount;
  final num refundPct;
  final bool refunded;

  /// Store credit issued instead of a cash refund (0 when a refund was taken).
  final num storeCreditAmount;

  factory PreOrderCancelResult.fromJson(Map<String, dynamic> j) =>
      PreOrderCancelResult(
        orderNumber: (j['orderNumber'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        refundStatus: asStringOrNull(j['refundStatus']),
        refundAmount: asDouble(j['refundAmount']),
        refundPct: asDouble(j['refundPct']),
        refunded: asBool(j['refunded']),
        storeCreditAmount: asDouble(j['storeCreditAmount']),
      );
}
