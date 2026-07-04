import '../core/utils/json_utils.dart';
import 'enums.dart';

class Preparation {
  const Preparation({
    required this.id,
    required this.batchNumber,
    required this.quantityMade,
    required this.quantityLeft,
    required this.status,
    required this.theoreticalCost,
    required this.preparedAt,
    this.actualCost,
    this.expiresAt,
    this.kitchenId,
    this.recipeId,
    this.kitchenName,
    this.recipeName,
    this.productName,
  });

  final String id;
  final String batchNumber;
  final double quantityMade;
  final double quantityLeft;
  final PrepItemStatus status;
  final double theoreticalCost;
  final DateTime preparedAt;
  final double? actualCost;
  final DateTime? expiresAt;

  /// Ids kept for the "Cook again" prefill.
  final String? kitchenId;
  final String? recipeId;
  final String? kitchenName;
  final String? recipeName;
  final String? productName;

  String get itemName => recipeName ?? productName ?? batchNumber;

  factory Preparation.fromJson(Map<String, dynamic> json) => Preparation(
        id: json['id'].toString(),
        batchNumber: (json['batchNumber'] ?? '').toString(),
        quantityMade: asDouble(json['quantityMade']),
        quantityLeft: asDouble(json['quantityLeft']),
        status: PrepItemStatus.fromWire(json['status'] as String?),
        theoreticalCost: asDouble(json['theoreticalCost']),
        preparedAt: asDate(json['preparedAt']),
        actualCost: asDoubleOrNull(json['actualCost']),
        expiresAt: asDateOrNull(json['expiresAt']),
        kitchenId: asStringOrNull(json['kitchenId']),
        recipeId: asStringOrNull(json['recipeId']),
        kitchenName: (json['kitchen'] as Map<String, dynamic>?)?['name']?.toString(),
        recipeName: (json['recipe'] as Map<String, dynamic>?)?['name']?.toString(),
        productName: (json['product'] as Map<String, dynamic>?)?['name']?.toString(),
      );
}

class PreparationStats {
  const PreparationStats({
    required this.totalPreparations,
    required this.activeCount,
    required this.depletedCount,
    required this.expiredCount,
    required this.totalTheoreticalCost,
    required this.totalActualCost,
    required this.costVariance,
  });

  final int totalPreparations;
  final int activeCount;
  final int depletedCount;
  final int expiredCount;
  final double totalTheoreticalCost;
  final double totalActualCost;
  final double costVariance;

  factory PreparationStats.fromJson(Map<String, dynamic> json) => PreparationStats(
        totalPreparations: asInt(json['totalPreparations']),
        activeCount: asInt(json['activeCount']),
        depletedCount: asInt(json['depletedCount']),
        expiredCount: asInt(json['expiredCount']),
        totalTheoreticalCost: asDouble(json['totalTheoreticalCost']),
        totalActualCost: asDouble(json['totalActualCost']),
        costVariance: asDouble(json['costVariance']),
      );
}
