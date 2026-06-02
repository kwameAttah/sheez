import '../core/utils/json_utils.dart';
import 'enums.dart';

class WasteLog {
  const WasteLog({
    required this.id,
    required this.quantity,
    required this.unit,
    required this.estimatedCost,
    required this.reason,
    required this.loggedAt,
    this.notes,
    this.kitchenName,
    this.ingredientName,
  });

  final String id;
  final double quantity;
  final IngredientUnit unit;
  final double estimatedCost;
  final WasteReason reason;
  final DateTime loggedAt;
  final String? notes;
  final String? kitchenName;
  final String? ingredientName;

  factory WasteLog.fromJson(Map<String, dynamic> json) => WasteLog(
        id: json['id'].toString(),
        quantity: asDouble(json['quantity']),
        unit: IngredientUnit.fromWire(json['unit'] as String?),
        estimatedCost: asDouble(json['estimatedCost']),
        reason: WasteReason.fromWire(json['reason'] as String?),
        loggedAt: asDate(json['loggedAt']),
        notes: asStringOrNull(json['notes']),
        kitchenName: (json['kitchen'] as Map<String, dynamic>?)?['name']?.toString(),
        ingredientName:
            (json['ingredient'] as Map<String, dynamic>?)?['name']?.toString(),
      );
}

class WasteStats {
  const WasteStats({required this.totalLogs, required this.totalCost});
  final int totalLogs;
  final double totalCost;

  factory WasteStats.fromJson(Map<String, dynamic> json) => WasteStats(
        totalLogs: asInt(json['totalLogs']),
        totalCost: asDouble(json['totalCost']),
      );
}
