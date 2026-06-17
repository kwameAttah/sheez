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
    this.tableNumber,
    this.kitchenNotes,
    this.kitchenClearedAt,
    this.kitchenClearedByName,
  });

  final String id;
  final String source; // 'pos' | 'online'
  final String orderNumber;
  final OrderType orderType;
  final KitchenStatus kitchenStatus;
  final DateTime createdAt;
  final List<KdsItem> items;
  final DateTime? kitchenSentAt;
  final String? customerName;
  final String? tableNumber;
  final String? kitchenNotes;

  /// Set when the ticket was cleared off the board (vs genuinely served).
  /// History uses this to badge "Cleared" instead of "Served".
  final DateTime? kitchenClearedAt;
  final String? kitchenClearedByName;

  bool get isCleared => kitchenClearedAt != null;

  factory KdsOrder.fromJson(Map<String, dynamic> json) => KdsOrder(
        id: json['id'].toString(),
        source: (json['source'] ?? 'pos').toString(),
        orderNumber: (json['orderNumber'] ?? '').toString(),
        orderType: OrderType.fromWire(json['orderType'] as String?),
        kitchenStatus: KitchenStatus.fromWire(json['kitchenStatus'] as String?),
        createdAt: asDate(json['createdAt']),
        kitchenSentAt: asDateOrNull(json['kitchenSentAt']),
        customerName: asStringOrNull(json['customerName']),
        tableNumber: (json['table'] as Map<String, dynamic>?)?['number']?.toString(),
        kitchenNotes: asStringOrNull(json['kitchenNotes']),
        kitchenClearedAt: asDateOrNull(json['kitchenClearedAt']),
        kitchenClearedByName: asStringOrNull(json['kitchenClearedByName']),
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
