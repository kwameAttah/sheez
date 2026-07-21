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
    this.category,
    this.purchaseUnit,
    this.unitsPerPurchase,
    this.intermediateUnit,
    this.intermediateQtyPerPurchase,
  });

  final String id;
  final String name;

  /// The stock / consumption unit — recipes, deduction and waste all use this.
  final IngredientUnit unit;
  final double costPerUnit;
  final bool isActive;

  /// Optional grouping bucket; null = uncategorized.
  final IngredientCategory? category;

  /// Optional purchase→stock conversion. [purchaseUnit] is the buying unit label
  /// (e.g. "Box"); [unitsPerPurchase] is how many [unit] one purchase unit yields
  /// (e.g. 50 pcs/box). The intermediate tier is informational (e.g. 1 box = 10 kg).
  final String? purchaseUnit;
  final double? unitsPerPurchase;
  final IngredientUnit? intermediateUnit;
  final double? intermediateQtyPerPurchase;

  /// True when a usable purchase-unit conversion is configured.
  bool get hasConversion =>
      purchaseUnit != null &&
      purchaseUnit!.isNotEmpty &&
      unitsPerPurchase != null &&
      unitsPerPurchase! > 0;

  factory Ingredient.fromJson(Map<String, dynamic> json) => Ingredient(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        unit: IngredientUnit.fromWire(json['unit'] as String?),
        costPerUnit: asDouble(json['costPerUnit']),
        isActive: asBool(json['isActive'], true),
        category: IngredientCategory.fromWire(json['category'] as String?),
        purchaseUnit: asStringOrNull(json['purchaseUnit']),
        unitsPerPurchase: json['unitsPerPurchase'] == null
            ? null
            : asDouble(json['unitsPerPurchase']),
        intermediateUnit: json['intermediateUnit'] == null
            ? null
            : IngredientUnit.fromWire(json['intermediateUnit'] as String?),
        intermediateQtyPerPurchase: json['intermediateQtyPerPurchase'] == null
            ? null
            : asDouble(json['intermediateQtyPerPurchase']),
      );
}

/// Per-kitchen stock line for one ingredient, with the running
/// purchased/consumed counters behind the "bags purchased / left" summary.
class IngredientKitchenStock {
  const IngredientKitchenStock({
    required this.kitchenId,
    required this.ingredientId,
    required this.currentStock,
    required this.minStock,
    required this.totalReceived,
    required this.totalConsumed,
    this.kitchenName,
  });

  final String kitchenId;
  final String ingredientId;
  final double currentStock;
  final double minStock;
  final double totalReceived;
  final double totalConsumed;
  final String? kitchenName;

  factory IngredientKitchenStock.fromJson(Map<String, dynamic> json) {
    final kitchen = json['kitchen'] as Map<String, dynamic>?;
    return IngredientKitchenStock(
      kitchenId: (json['kitchenId'] ?? '').toString(),
      ingredientId: (json['ingredientId'] ?? '').toString(),
      currentStock: asDouble(json['currentStock']),
      minStock: asDouble(json['minStock']),
      totalReceived: asDouble(json['totalReceived']),
      totalConsumed: asDouble(json['totalConsumed']),
      kitchenName: kitchen == null ? null : asStringOrNull(kitchen['name']),
    );
  }
}

/// Ingredient with its per-kitchen stock lines (`GET /ingredients/:id`).
class IngredientDetail {
  const IngredientDetail({required this.ingredient, required this.kitchenStock});

  final Ingredient ingredient;
  final List<IngredientKitchenStock> kitchenStock;

  double get currentStock =>
      kitchenStock.fold(0, (s, k) => s + k.currentStock);
  double get totalReceived =>
      kitchenStock.fold(0, (s, k) => s + k.totalReceived);
  double get totalConsumed =>
      kitchenStock.fold(0, (s, k) => s + k.totalConsumed);

  factory IngredientDetail.fromJson(Map<String, dynamic> json) =>
      IngredientDetail(
        ingredient: Ingredient.fromJson(json),
        kitchenStock: (json['kitchenStock'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(IngredientKitchenStock.fromJson)
            .toList(),
      );
}

/// One stock delivery from `GET /ingredients/:id/purchases`.
class IngredientPurchase {
  const IngredientPurchase({
    required this.id,
    required this.kitchenId,
    required this.quantity,
    this.unitCost,
    this.totalCost,
    this.note,
    this.createdAt,
  });

  final String id;
  final String kitchenId;
  final double quantity;
  final double? unitCost;
  final double? totalCost;
  final String? note;
  final DateTime? createdAt;

  factory IngredientPurchase.fromJson(Map<String, dynamic> json) =>
      IngredientPurchase(
        id: json['id'].toString(),
        kitchenId: (json['kitchenId'] ?? '').toString(),
        quantity: asDouble(json['quantity']),
        unitCost: json['unitCost'] == null ? null : asDouble(json['unitCost']),
        totalCost:
            json['totalCost'] == null ? null : asDouble(json['totalCost']),
        note: asStringOrNull(json['note']),
        createdAt: json['createdAt'] == null
            ? null
            : DateTime.tryParse(json['createdAt'].toString()),
      );
}

/// An ingredient recent sales could not fully take because stock was empty.
/// Sales deliberately succeed anyway (the money path never blocks), so this is
/// the only place "the kitchen ran out" ever surfaces.
class IngredientShortfall {
  const IngredientShortfall({
    required this.ingredientId,
    required this.ingredientName,
    required this.totalShortfall,
    required this.occurrences,
    this.lastAt,
  });

  final String ingredientId;
  final String ingredientName;

  /// Quantity sales could not take, in the ingredient's stock unit.
  final double totalShortfall;

  /// How many sales hit this ingredient empty.
  final int occurrences;
  final DateTime? lastAt;

  factory IngredientShortfall.fromJson(Map<String, dynamic> json) =>
      IngredientShortfall(
        ingredientId: (json['ingredientId'] ?? '').toString(),
        ingredientName:
            (json['ingredientName'] ?? 'Unknown ingredient').toString(),
        totalShortfall: asDouble(json['totalShortfall']),
        occurrences: (asDouble(json['occurrences'])).round(),
        lastAt: json['lastAt'] == null
            ? null
            : DateTime.tryParse(json['lastAt'].toString()),
      );
}

/// One line inside a [KitchenMovement]. A USED movement fills
/// needed/taken/short; RECEIVED and WASTE fill quantity/unit/cost.
class MovementLine {
  const MovementLine({
    required this.name,
    this.needed,
    this.taken,
    this.short,
    this.quantity,
    this.unit,
    this.costCents,
  });

  final String name;
  final double? needed;
  final double? taken;
  final double? short;
  final double? quantity;
  final String? unit;
  final int? costCents;

  bool get isShort => (short ?? 0) > 0.000000001;

  factory MovementLine.fromJson(Map<String, dynamic> json) => MovementLine(
        name: (json['name'] ?? 'Unknown ingredient').toString(),
        needed: json['needed'] == null ? null : asDouble(json['needed']),
        taken: json['taken'] == null ? null : asDouble(json['taken']),
        short: json['short'] == null ? null : asDouble(json['short']),
        quantity:
            json['quantity'] == null ? null : asDouble(json['quantity']),
        unit: asStringOrNull(json['unit']),
        costCents:
            json['costCents'] == null ? null : asDouble(json['costCents']).round(),
      );
}

enum MovementType { used, received, waste }

/// One entry in the kitchen ledger: ingredients leaving on a sale, arriving on
/// a delivery, or written off as waste.
class KitchenMovement {
  const KitchenMovement({
    required this.id,
    required this.type,
    required this.reference,
    required this.title,
    required this.lines,
    required this.shortCount,
    required this.reversed,
    this.at,
    this.source,
  });

  final String id;
  final MovementType type;
  final DateTime? at;

  /// Receipt number, order number, delivery note or waste reason.
  final String reference;

  /// 'POS' or 'ONLINE' for sales; null for deliveries and waste.
  final String? source;
  final String title;
  final List<MovementLine> lines;
  final int shortCount;
  final bool reversed;

  bool get hasShortfall => shortCount > 0;

  factory KitchenMovement.fromJson(Map<String, dynamic> json) =>
      KitchenMovement(
        id: (json['id'] ?? '').toString(),
        type: switch ((json['type'] ?? '').toString()) {
          'RECEIVED' => MovementType.received,
          'WASTE' => MovementType.waste,
          _ => MovementType.used,
        },
        at: json['at'] == null
            ? null
            : DateTime.tryParse(json['at'].toString())?.toLocal(),
        reference: (json['reference'] ?? '').toString(),
        source: asStringOrNull(json['source']),
        title: (json['title'] ?? '').toString(),
        lines: (json['lines'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(MovementLine.fromJson)
            .toList(),
        shortCount: (asDouble(json['shortCount'])).round(),
        reversed: json['reversed'] == true,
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
