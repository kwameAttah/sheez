import '../core/utils/json_utils.dart';
import 'enums.dart';

/// Named `RestaurantTable` to avoid clashing with Flutter's `Table` widget.
class RestaurantTable {
  const RestaurantTable({
    required this.id,
    required this.number,
    required this.capacity,
    required this.status,
    required this.sortOrder,
    required this.isActive,
    this.name,
  });

  final String id;
  final String number;
  final int capacity;
  final TableStatus status;
  final int sortOrder;
  final bool isActive;
  final String? name;

  factory RestaurantTable.fromJson(Map<String, dynamic> json) => RestaurantTable(
        id: json['id'].toString(),
        number: (json['number'] ?? '').toString(),
        capacity: asInt(json['capacity']),
        status: TableStatus.fromWire(json['status'] as String?),
        sortOrder: asInt(json['sortOrder']),
        isActive: asBool(json['isActive'], true),
        name: asStringOrNull(json['name']),
      );
}
