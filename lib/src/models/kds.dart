import '../core/utils/json_utils.dart';
import 'enums.dart';

class KdsItem {
  const KdsItem({
    required this.id,
    required this.quantity,
    required this.productName,
    this.notes,
    this.modifiers = const [],
  });

  final String id;
  final double quantity;
  final String productName;
  final String? notes;
  final List<String> modifiers;

  factory KdsItem.fromJson(Map<String, dynamic> json) => KdsItem(
        id: json['id'].toString(),
        quantity: asDouble(json['quantity']),
        productName: (json['productName'] ?? '').toString(),
        notes: asStringOrNull(json['notes']),
        modifiers: asMapList(json['modifiers'])
            .map((m) => (m['modifierName'] ?? '').toString())
            .where((s) => s.isNotEmpty)
            .toList(),
      );
}

/// One answer from the pre-order checkout form (e.g. allergies, a custom field).
/// Shown on scheduled kitchen tickets so cooks see special requests.
class KdsFormResponse {
  const KdsFormResponse({required this.label, required this.value});

  final String label;
  final String value;

  factory KdsFormResponse.fromJson(Map<String, dynamic> json) => KdsFormResponse(
        label: (json['label'] ?? '').toString(),
        value: (json['value'] ?? '').toString(),
      );
}

class KdsOrder {
  const KdsOrder({
    required this.id,
    required this.source,
    required this.orderNumber,
    required this.orderType,
    required this.kitchenStatus,
    required this.createdAt,
    required this.items,
    this.kitchenSentAt,
    this.customerName,
    this.customerPhone,
    this.tableNumber,
    this.kitchenNotes,
    this.kitchenClearedAt,
    this.kitchenClearedByName,
    this.isPreOrder = false,
    this.deliveryDate,
    this.deliveryStatus,
    this.formResponses = const [],
  });

  final String id;
  final String source; // 'pos' | 'online' | 'programme'

  /// A meal programme's cook-for count for the day: a forecast, not a sale and
  /// not an order. Nobody is charged until a meal is handed over.
  bool get isProgramme => source == 'programme';
  final String orderNumber;
  final OrderType orderType;
  final KitchenStatus kitchenStatus;
  final DateTime createdAt;
  final List<KdsItem> items;
  final DateTime? kitchenSentAt;
  final String? customerName;
  final String? customerPhone;
  final String? tableNumber;
  final String? kitchenNotes;

  /// Set when the ticket was cleared off the board (vs genuinely served).
  /// History uses this to badge "Cleared" instead of "Served".
  final DateTime? kitchenClearedAt;
  final String? kitchenClearedByName;

  /// Pre-order (private-ordering) extras — populated only on scheduled tickets.
  final bool isPreOrder;

  /// 'YYYY-MM-DD' the food is for (pre-orders only).
  final String? deliveryDate;

  /// The pre-order's own pipeline status (PENDING…DELIVERED); the axis the
  /// Scheduled view works. Null for ordinary live-board tickets.
  final DeliveryOrderStatus? deliveryStatus;

  /// Customer checkout-form answers (allergies, notes, custom fields).
  final List<KdsFormResponse> formResponses;

  bool get isCleared => kitchenClearedAt != null;

  /// A scheduled pre-order that hasn't been fired to the kitchen yet.
  bool get isUnfiredPreOrder => isPreOrder && kitchenSentAt == null;

  factory KdsOrder.fromJson(Map<String, dynamic> json) => KdsOrder(
        id: json['id'].toString(),
        source: (json['source'] ?? 'pos').toString(),
        orderNumber: (json['orderNumber'] ?? '').toString(),
        orderType: OrderType.fromWire(json['orderType'] as String?),
        kitchenStatus: KitchenStatus.fromWire(json['kitchenStatus'] as String?),
        createdAt: asDate(json['createdAt']),
        kitchenSentAt: asDateOrNull(json['kitchenSentAt']),
        customerName: asStringOrNull(json['customerName']),
        customerPhone: asStringOrNull(json['customerPhone']),
        tableNumber: (json['table'] as Map<String, dynamic>?)?['number']?.toString(),
        kitchenNotes: asStringOrNull(json['kitchenNotes']),
        kitchenClearedAt: asDateOrNull(json['kitchenClearedAt']),
        kitchenClearedByName: asStringOrNull(json['kitchenClearedByName']),
        isPreOrder: json['isPreOrder'] == true,
        deliveryDate: asStringOrNull(json['deliveryDate']),
        deliveryStatus: json['deliveryStatus'] != null
            ? DeliveryOrderStatus.fromWire(json['deliveryStatus'] as String?)
            : null,
        formResponses:
            asMapList(json['formResponses']).map(KdsFormResponse.fromJson).toList(),
        items: asMapList(json['items']).map(KdsItem.fromJson).toList(),
      );
}

class KdsStats {
  const KdsStats({
    required this.newCount,
    required this.preparing,
    required this.ready,
    required this.servedToday,
    required this.avgPrepTimeMinutes,
  });

  final int newCount;
  final int preparing;
  final int ready;
  final int servedToday;
  final double avgPrepTimeMinutes;

  factory KdsStats.fromJson(Map<String, dynamic> json) => KdsStats(
        newCount: asInt(json['new']),
        preparing: asInt(json['preparing']),
        ready: asInt(json['ready']),
        servedToday: asInt(json['servedToday']),
        avgPrepTimeMinutes: asDouble(json['avgPrepTimeMinutes']),
      );
}
