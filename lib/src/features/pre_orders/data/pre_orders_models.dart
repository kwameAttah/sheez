import '../../../core/utils/json_utils.dart';

/// Data models for the Pre-Orders (link-only private ordering) admin module.
/// Ported from the React client's `client/src/api/private-orders.ts` types.

/// Weekday keys, server order (SUN..SAT) — matches `WEEKDAY_KEYS` on the server.
const kWeekdayKeys = <String>['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'];
const kWeekdayLabels = <String, String>{
  'SUN': 'Sunday',
  'MON': 'Monday',
  'TUE': 'Tuesday',
  'WED': 'Wednesday',
  'THU': 'Thursday',
  'FRI': 'Friday',
  'SAT': 'Saturday',
};

/// How long before the delivery day a cutoff falls: `daysBefore` (0 = same day)
/// at local time `HH:mm`.
class CutoffRule {
  const CutoffRule({required this.daysBefore, required this.time});
  final int daysBefore;
  final String time; // 'HH:mm'

  factory CutoffRule.fromJson(Map<String, dynamic> j) => CutoffRule(
        daysBefore: asInt(j['daysBefore']),
        time: (j['time'] ?? '18:00').toString(),
      );

  Map<String, dynamic> toJson() => {'daysBefore': daysBefore, 'time': time};

  CutoffRule copyWith({int? daysBefore, String? time}) =>
      CutoffRule(daysBefore: daysBefore ?? this.daysBefore, time: time ?? this.time);
}

/// A recurring weekday rule: whether the day is open, its cutoffs, and the menu
/// offered (`menuProductIds == null` = the full active menu).
class DayRule {
  const DayRule({
    required this.enabled,
    required this.orderCutoff,
    required this.cancelCutoff,
    required this.menuProductIds,
  });

  final bool enabled;
  final CutoffRule orderCutoff;
  final CutoffRule cancelCutoff;
  final List<String>? menuProductIds; // null == full menu

  factory DayRule.fromJson(Map<String, dynamic> j) => DayRule(
        enabled: asBool(j['enabled']),
        orderCutoff: CutoffRule.fromJson(
            (j['orderCutoff'] as Map<String, dynamic>?) ?? const {}),
        cancelCutoff: CutoffRule.fromJson(
            (j['cancelCutoff'] as Map<String, dynamic>?) ?? const {}),
        menuProductIds: _idsOrNull(j['menuProductIds']),
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'orderCutoff': orderCutoff.toJson(),
        'cancelCutoff': cancelCutoff.toJson(),
        'menuProductIds': menuProductIds,
      };

  DayRule copyWith({
    bool? enabled,
    CutoffRule? orderCutoff,
    CutoffRule? cancelCutoff,
    List<String>? menuProductIds,
    bool clearMenu = false,
  }) =>
      DayRule(
        enabled: enabled ?? this.enabled,
        orderCutoff: orderCutoff ?? this.orderCutoff,
        cancelCutoff: cancelCutoff ?? this.cancelCutoff,
        menuProductIds: clearMenu ? null : (menuProductIds ?? this.menuProductIds),
      );

  static DayRule defaults() => const DayRule(
        enabled: true,
        orderCutoff: CutoffRule(daysBefore: 1, time: '18:00'),
        cancelCutoff: CutoffRule(daysBefore: 1, time: '12:00'),
        menuProductIds: null,
      );
}

/// Full weekday availability map (SUN..SAT → DayRule).
typedef Availability = Map<String, DayRule>;

Availability availabilityFromJson(Map<String, dynamic>? j) {
  final out = <String, DayRule>{};
  for (final k in kWeekdayKeys) {
    final raw = (j?[k] as Map<String, dynamic>?);
    out[k] = raw != null ? DayRule.fromJson(raw) : DayRule.defaults();
  }
  return out;
}

Map<String, dynamic> availabilityToJson(Availability a) =>
    {for (final k in kWeekdayKeys) k: (a[k] ?? DayRule.defaults()).toJson()};

/// A per-date override: any subset of a DayRule, plus an optional hard close.
class DateOverride {
  const DateOverride({
    this.closed,
    this.enabled,
    this.orderCutoff,
    this.cancelCutoff,
    this.menuProductIds,
    this.hasMenuKey = false,
  });

  final bool? closed;
  final bool? enabled;
  final CutoffRule? orderCutoff;
  final CutoffRule? cancelCutoff;
  final List<String>? menuProductIds;

  /// Distinguishes "menuProductIds explicitly set to null (full menu)" from
  /// "menuProductIds not part of this override" when serializing.
  final bool hasMenuKey;

  factory DateOverride.fromJson(Map<String, dynamic> j) => DateOverride(
        closed: j.containsKey('closed') ? asBool(j['closed']) : null,
        enabled: j.containsKey('enabled') ? asBool(j['enabled']) : null,
        orderCutoff: j['orderCutoff'] is Map<String, dynamic>
            ? CutoffRule.fromJson(j['orderCutoff'] as Map<String, dynamic>)
            : null,
        cancelCutoff: j['cancelCutoff'] is Map<String, dynamic>
            ? CutoffRule.fromJson(j['cancelCutoff'] as Map<String, dynamic>)
            : null,
        menuProductIds: _idsOrNull(j['menuProductIds']),
        hasMenuKey: j.containsKey('menuProductIds'),
      );

  Map<String, dynamic> toJson() => {
        if (closed != null) 'closed': closed,
        if (enabled != null) 'enabled': enabled,
        if (orderCutoff != null) 'orderCutoff': orderCutoff!.toJson(),
        if (cancelCutoff != null) 'cancelCutoff': cancelCutoff!.toJson(),
        if (hasMenuKey) 'menuProductIds': menuProductIds,
      };
}

/// One configurable custom checkout field.
class CheckoutCustomField {
  const CheckoutCustomField({
    required this.id,
    required this.label,
    required this.type,
    required this.required,
    required this.enabled,
    required this.sortOrder,
    this.options,
  });

  final String id;
  final String label;
  final String type; // TEXT | NUMBER | SELECT | CHECKBOX
  final bool required;
  final bool enabled;
  final int sortOrder;
  final List<String>? options;

  factory CheckoutCustomField.fromJson(Map<String, dynamic> j) => CheckoutCustomField(
        id: (j['id'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
        type: (j['type'] ?? 'TEXT').toString(),
        required: asBool(j['required']),
        enabled: asBool(j['enabled'], true),
        sortOrder: asInt(j['sortOrder']),
        options: _idsOrNull(j['options']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'type': type,
        'required': required,
        'enabled': enabled,
        'sortOrder': sortOrder,
        if (options != null) 'options': options,
      };

  CheckoutCustomField copyWith({
    String? label,
    String? type,
    bool? required,
    bool? enabled,
    int? sortOrder,
    List<String>? options,
  }) =>
      CheckoutCustomField(
        id: id,
        label: label ?? this.label,
        type: type ?? this.type,
        required: required ?? this.required,
        enabled: enabled ?? this.enabled,
        sortOrder: sortOrder ?? this.sortOrder,
        options: options ?? this.options,
      );
}

class FieldToggle {
  const FieldToggle({required this.enabled, required this.required});
  final bool enabled;
  final bool required;
  factory FieldToggle.fromJson(Map<String, dynamic>? j) => FieldToggle(
        enabled: asBool(j?['enabled']),
        required: asBool(j?['required']),
      );
  Map<String, dynamic> toJson() => {'enabled': enabled, 'required': required};
  FieldToggle copyWith({bool? enabled, bool? required}) =>
      FieldToggle(enabled: enabled ?? this.enabled, required: required ?? this.required);
}

class CheckoutFormConfig {
  const CheckoutFormConfig({
    required this.email,
    required this.notes,
    required this.deliveryZone,
    required this.customFields,
  });

  final FieldToggle email;
  final FieldToggle notes;

  /// Whether the customer picks a delivery ZONE at checkout (delivery orders
  /// only). `enabled` shows the zone selector; `required` makes it mandatory.
  final FieldToggle deliveryZone;
  final List<CheckoutCustomField> customFields;

  factory CheckoutFormConfig.fromJson(Map<String, dynamic> j) => CheckoutFormConfig(
        email: FieldToggle.fromJson(j['email'] as Map<String, dynamic>?),
        notes: FieldToggle.fromJson(j['notes'] as Map<String, dynamic>?),
        // Legacy configs (no deliveryZone key) keep the old behaviour: the zone
        // is shown AND required for delivery orders.
        deliveryZone: j.containsKey('deliveryZone')
            ? FieldToggle.fromJson(j['deliveryZone'] as Map<String, dynamic>?)
            : const FieldToggle(enabled: true, required: true),
        customFields: asMapList(j['customFields'])
            .map(CheckoutCustomField.fromJson)
            .toList()
          ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder)),
      );

  Map<String, dynamic> toJson() => {
        'email': email.toJson(),
        'notes': notes.toJson(),
        'deliveryZone': deliveryZone.toJson(),
        'customFields': customFields.map((f) => f.toJson()).toList(),
      };

  CheckoutFormConfig copyWith({
    FieldToggle? email,
    FieldToggle? notes,
    FieldToggle? deliveryZone,
    List<CheckoutCustomField>? customFields,
  }) =>
      CheckoutFormConfig(
        email: email ?? this.email,
        notes: notes ?? this.notes,
        deliveryZone: deliveryZone ?? this.deliveryZone,
        customFields: customFields ?? this.customFields,
      );

  static CheckoutFormConfig empty() => const CheckoutFormConfig(
        email: FieldToggle(enabled: false, required: false),
        notes: FieldToggle(enabled: false, required: false),
        deliveryZone: FieldToggle(enabled: true, required: true),
        customFields: [],
      );
}

class RefundPolicy {
  const RefundPolicy({
    required this.beforeCutoffPct,
    required this.afterCutoffPct,
    required this.selfCancelUntil,
    this.storeCreditEnabled = false,
    this.storeCreditPct = 100,
  });

  final num beforeCutoffPct;
  final num afterCutoffPct;
  final CutoffRule selfCancelUntil;

  /// When on, a self-cancelling customer may take STORE CREDIT (worth
  /// [storeCreditPct]% of what they paid) instead of a cash refund.
  final bool storeCreditEnabled;
  final num storeCreditPct;

  factory RefundPolicy.fromJson(Map<String, dynamic> j) => RefundPolicy(
        beforeCutoffPct: asDouble(j['beforeCutoffPct']),
        afterCutoffPct: asDouble(j['afterCutoffPct']),
        selfCancelUntil: CutoffRule.fromJson(
            (j['selfCancelUntil'] as Map<String, dynamic>?) ?? const {}),
        storeCreditEnabled: asBool(j['storeCreditEnabled']),
        storeCreditPct: asDouble(j['storeCreditPct'], 100),
      );

  Map<String, dynamic> toJson() => {
        'beforeCutoffPct': beforeCutoffPct,
        'afterCutoffPct': afterCutoffPct,
        'selfCancelUntil': selfCancelUntil.toJson(),
        'storeCreditEnabled': storeCreditEnabled,
        'storeCreditPct': storeCreditPct,
      };

  RefundPolicy copyWith({
    num? beforeCutoffPct,
    num? afterCutoffPct,
    CutoffRule? selfCancelUntil,
    bool? storeCreditEnabled,
    num? storeCreditPct,
  }) =>
      RefundPolicy(
        beforeCutoffPct: beforeCutoffPct ?? this.beforeCutoffPct,
        afterCutoffPct: afterCutoffPct ?? this.afterCutoffPct,
        selfCancelUntil: selfCancelUntil ?? this.selfCancelUntil,
        storeCreditEnabled: storeCreditEnabled ?? this.storeCreditEnabled,
        storeCreditPct: storeCreditPct ?? this.storeCreditPct,
      );
}

/// One post-order notification channel (SMS or email). A send still needs the
/// gateway configured + wallet balance; `template` (null/empty = built-in
/// default) is the customizable message.
class NotificationChannel {
  const NotificationChannel({required this.enabled, required this.template});

  final bool enabled;
  final String? template;

  factory NotificationChannel.fromJson(Map<String, dynamic> j) => NotificationChannel(
        enabled: asBool(j['enabled']),
        template: asStringOrNull(j['template']),
      );

  Map<String, dynamic> toJson() => {'enabled': enabled, 'template': template};

  NotificationChannel copyWith({bool? enabled, String? template}) => NotificationChannel(
        enabled: enabled ?? this.enabled,
        // Empty string clears the custom template back to the default.
        template: template == null
            ? this.template
            : (template.trim().isEmpty ? null : template),
      );
}

class NotificationsConfig {
  const NotificationsConfig({required this.sms, required this.email});

  final NotificationChannel sms;
  final NotificationChannel email;

  factory NotificationsConfig.fromJson(Map<String, dynamic> j) => NotificationsConfig(
        sms: NotificationChannel.fromJson(
            (j['sms'] as Map<String, dynamic>?) ?? const {'enabled': true}),
        email: NotificationChannel.fromJson(
            (j['email'] as Map<String, dynamic>?) ?? const {}),
      );

  Map<String, dynamic> toJson() => {'sms': sms.toJson(), 'email': email.toJson()};

  NotificationsConfig copyWith({NotificationChannel? sms, NotificationChannel? email}) =>
      NotificationsConfig(sms: sms ?? this.sms, email: email ?? this.email);
}

class PrivateOrderingConfig {
  const PrivateOrderingConfig({
    required this.enabled,
    required this.payLaterEnabled,
    required this.onlinePayEnabled,
    required this.refundPolicy,
    required this.checkoutForm,
    required this.notifications,
    this.preorderKitchenLeadHours = 0,
  });

  final bool enabled;
  final bool payLaterEnabled;
  final bool onlinePayEnabled;
  final RefundPolicy refundPolicy;
  final CheckoutFormConfig checkoutForm;
  final NotificationsConfig notifications;

  /// How many hours before a pre-order's delivery day begins to auto-fire it onto
  /// the live Kitchen Display board (0 = at the start of the day; day-granular).
  final int preorderKitchenLeadHours;

  factory PrivateOrderingConfig.fromJson(Map<String, dynamic> j) => PrivateOrderingConfig(
        enabled: asBool(j['enabled']),
        payLaterEnabled: asBool(j['payLaterEnabled'], true),
        onlinePayEnabled: asBool(j['onlinePayEnabled']),
        refundPolicy: RefundPolicy.fromJson(
            (j['refundPolicy'] as Map<String, dynamic>?) ?? const {}),
        checkoutForm: CheckoutFormConfig.fromJson(
            (j['checkoutForm'] as Map<String, dynamic>?) ?? const {}),
        notifications: NotificationsConfig.fromJson(
            (j['notifications'] as Map<String, dynamic>?) ?? const {}),
        preorderKitchenLeadHours: asInt(j['preorderKitchenLeadHours']),
      );

  PrivateOrderingConfig copyWith({
    bool? enabled,
    bool? payLaterEnabled,
    bool? onlinePayEnabled,
    RefundPolicy? refundPolicy,
    CheckoutFormConfig? checkoutForm,
    NotificationsConfig? notifications,
    int? preorderKitchenLeadHours,
  }) =>
      PrivateOrderingConfig(
        enabled: enabled ?? this.enabled,
        payLaterEnabled: payLaterEnabled ?? this.payLaterEnabled,
        onlinePayEnabled: onlinePayEnabled ?? this.onlinePayEnabled,
        refundPolicy: refundPolicy ?? this.refundPolicy,
        checkoutForm: checkoutForm ?? this.checkoutForm,
        notifications: notifications ?? this.notifications,
        preorderKitchenLeadHours:
            preorderKitchenLeadHours ?? this.preorderKitchenLeadHours,
      );
}

/// A private-ordering link (admin view).
class PrivateLink {
  const PrivateLink({
    required this.id,
    required this.name,
    required this.token,
    required this.url,
    required this.isActive,
    required this.branchId,
    required this.availability,
    required this.checkoutForm,
  });

  final String id;
  final String name;
  final String token;
  final String url;
  final bool isActive;
  final String? branchId;
  final Availability availability;

  /// Per-link checkout form; null = use the tenant default.
  final CheckoutFormConfig? checkoutForm;

  factory PrivateLink.fromJson(Map<String, dynamic> j) => PrivateLink(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        token: (j['token'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        isActive: asBool(j['isActive'], true),
        branchId: asStringOrNull(j['branchId']),
        availability: availabilityFromJson(j['availability'] as Map<String, dynamic>?),
        checkoutForm: j['checkoutForm'] is Map<String, dynamic>
            ? CheckoutFormConfig.fromJson(j['checkoutForm'] as Map<String, dynamic>)
            : null,
      );
}

class PrivateOrderItem {
  const PrivateOrderItem(
      {required this.productName, required this.quantity, required this.total});
  final String productName;
  final int quantity;
  final num total;
  factory PrivateOrderItem.fromJson(Map<String, dynamic> j) => PrivateOrderItem(
        productName: (j['productName'] ?? '').toString(),
        quantity: asInt(j['quantity']),
        total: asDouble(j['total']),
      );
}

class PrivateFormResponse {
  const PrivateFormResponse(
      {required this.id, required this.label, required this.value});
  final String id;
  final String label;
  final Object? value;
  factory PrivateFormResponse.fromJson(Map<String, dynamic> j) => PrivateFormResponse(
        id: (j['id'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
        value: j['value'],
      );
}

class PrivateOrderCustomer {
  const PrivateOrderCustomer({required this.name, required this.phone});
  final String? name;
  final String? phone;
  factory PrivateOrderCustomer.fromJson(Map<String, dynamic>? j) => PrivateOrderCustomer(
        name: asStringOrNull(j?['name']),
        phone: asStringOrNull(j?['phone']),
      );
}

/// One pre-order in the admin calendar.
class PrivateOrderSummary {
  const PrivateOrderSummary({
    required this.id,
    required this.orderNumber,
    required this.status,
    required this.paymentStatus,
    required this.paymentMethod,
    required this.refundStatus,
    required this.refundAmount,
    required this.deliveryDate,
    required this.privateLinkId,
    required this.orderType,
    required this.total,
    required this.amountPaid,
    required this.customer,
    required this.items,
    required this.formResponses,
    required this.refundFailReason,
  });

  final String id;
  final String orderNumber;
  final String status;
  final String paymentStatus;
  final String paymentMethod;
  final String? refundStatus; // NONE|PROCESSING|REFUNDED|REFUND_PENDING|null
  final num? refundAmount;
  final String? refundFailReason;
  final String? deliveryDate; // YYYY-MM-DD
  final String? privateLinkId;
  final String orderType;
  final num total;
  final num amountPaid;
  final PrivateOrderCustomer customer;
  final List<PrivateOrderItem> items;
  final List<PrivateFormResponse>? formResponses;

  factory PrivateOrderSummary.fromJson(Map<String, dynamic> j) => PrivateOrderSummary(
        id: (j['id'] ?? '').toString(),
        orderNumber: (j['orderNumber'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        paymentStatus: (j['paymentStatus'] ?? '').toString(),
        paymentMethod: (j['paymentMethod'] ?? '').toString(),
        refundStatus: asStringOrNull(j['refundStatus']),
        refundAmount: j['refundAmount'] == null ? null : asDouble(j['refundAmount']),
        refundFailReason: asStringOrNull(j['refundFailReason']),
        deliveryDate: asStringOrNull(j['deliveryDate']),
        privateLinkId: asStringOrNull(j['privateLinkId']),
        orderType: (j['orderType'] ?? '').toString(),
        total: asDouble(j['total']),
        amountPaid: asDouble(j['amountPaid']),
        customer: PrivateOrderCustomer.fromJson(j['customer'] as Map<String, dynamic>?),
        items: asMapList(j['items']).map(PrivateOrderItem.fromJson).toList(),
        formResponses: j['formResponses'] is List
            ? asMapList(j['formResponses']).map(PrivateFormResponse.fromJson).toList()
            : null,
      );
}

class PrivateOrdersDay {
  const PrivateOrdersDay({
    required this.date,
    required this.total,
    required this.active,
    required this.cancelled,
    required this.amount,
    required this.orders,
  });

  final String date;
  final int total;
  final int active;
  final int cancelled;
  final num amount;
  final List<PrivateOrderSummary> orders;

  factory PrivateOrdersDay.fromJson(Map<String, dynamic> j) {
    final counts = (j['counts'] as Map<String, dynamic>?) ?? const {};
    final totals = (j['totals'] as Map<String, dynamic>?) ?? const {};
    return PrivateOrdersDay(
      date: (j['date'] ?? '').toString(),
      total: asInt(counts['total']),
      active: asInt(counts['active']),
      cancelled: asInt(counts['cancelled']),
      amount: asDouble(totals['amount']),
      orders: asMapList(j['orders']).map(PrivateOrderSummary.fromJson).toList(),
    );
  }
}

class PrivateOrdersResult {
  const PrivateOrdersResult(
      {required this.from, required this.to, required this.days});
  final String from;
  final String to;
  final List<PrivateOrdersDay> days;
  factory PrivateOrdersResult.fromJson(Map<String, dynamic> j) => PrivateOrdersResult(
        from: (j['from'] ?? '').toString(),
        to: (j['to'] ?? '').toString(),
        days: asMapList(j['days']).map(PrivateOrdersDay.fromJson).toList(),
      );
}

/// A product option for the per-day menu picker (subset of the products list).
class PickableProduct {
  const PickableProduct(
      {required this.id, required this.name, required this.categoryName});
  final String id;
  final String name;
  final String? categoryName;
  factory PickableProduct.fromJson(Map<String, dynamic> j) => PickableProduct(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        categoryName: asStringOrNull(j['categoryName'] ?? j['category']?['name']),
      );
}

/// A daily-menu dish: a `privateOnly` product managed on the Pre-Orders →
/// Dishes catalog. These are hidden from the POS and public storefront and are
/// only offered through the private (link-only) daily menus. Wraps the products
/// API DTO; price is GHS (the server's fromCents value).
class DailyDish {
  const DailyDish({
    required this.id,
    required this.name,
    required this.description,
    required this.sellingPrice,
    required this.isActive,
    required this.sku,
    required this.categoryId,
    required this.categoryName,
    required this.image,
  });

  final String id;
  final String name;
  final String? description;
  final double sellingPrice; // GHS
  final bool isActive;
  final String? sku;
  final String? categoryId;
  final String? categoryName;
  final String? image;

  factory DailyDish.fromJson(Map<String, dynamic> j) => DailyDish(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        description: asStringOrNull(j['description']),
        sellingPrice: asDouble(j['sellingPrice']),
        isActive: asBool(j['isActive'], true),
        sku: asStringOrNull(j['sku']),
        categoryId: asStringOrNull(j['categoryId'] ?? j['category']?['id']),
        categoryName: asStringOrNull(j['categoryName'] ?? j['category']?['name']),
        image: asStringOrNull(j['image']),
      );
}

List<String>? _idsOrNull(Object? v) {
  if (v == null) return null;
  if (v is List) return v.map((e) => e.toString()).toList();
  return null;
}
