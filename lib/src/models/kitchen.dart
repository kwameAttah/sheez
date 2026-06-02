import '../core/utils/json_utils.dart';
import 'enums.dart';

class Kitchen {
  const Kitchen({
    required this.id,
    required this.name,
    required this.isActive,
    this.address,
    this.ingredientStockCount,
    this.preparationsCount,
    this.wasteLogsCount,
  });

  final String id;
  final String name;
  final bool isActive;
  final String? address;
  final int? ingredientStockCount;
  final int? preparationsCount;
  final int? wasteLogsCount;

  factory Kitchen.fromJson(Map<String, dynamic> json) {
    final count = json['_count'] as Map<String, dynamic>?;
    return Kitchen(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      isActive: asBool(json['isActive'], true),
      address: asStringOrNull(json['address']),
      ingredientStockCount:
          count == null ? null : asInt(count['ingredientStock']),
      preparationsCount: count == null ? null : asInt(count['preparations']),
      wasteLogsCount: count == null ? null : asInt(count['wasteLogs']),
    );
  }
}

class Ingredient {
  const Ingredient({
    required this.id,
    required this.name,
    required this.unit,
    required this.costPerUnit,
    required this.isActive,
  });

  final String id;
  final String name;
  final IngredientUnit unit;
  final double costPerUnit;
  final bool isActive;

  factory Ingredient.fromJson(Map<String, dynamic> json) => Ingredient(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        unit: IngredientUnit.fromWire(json['unit'] as String?),
        costPerUnit: asDouble(json['costPerUnit']),
        isActive: asBool(json['isActive'], true),
      );
}

class KitchenDashboardStats {
  const KitchenDashboardStats({
    required this.totalIngredients,
    required this.lowStockCount,
    required this.todayPreparations,
    required this.todayWasteCost,
    required this.activePreparations,
  });

  final int totalIngredients;
  final int lowStockCount;
  final int todayPreparations;
  final double todayWasteCost;
  final int activePreparations;

  factory KitchenDashboardStats.fromJson(Map<String, dynamic> json) =>
      KitchenDashboardStats(
        totalIngredients: asInt(json['totalIngredients']),
        lowStockCount: asInt(json['lowStockCount']),
        todayPreparations: asInt(json['todayPreparations']),
        todayWasteCost: asDouble(json['todayWasteCost']),
        activePreparations: asInt(json['activePreparations']),
      );
}
