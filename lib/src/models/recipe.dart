import '../core/utils/json_utils.dart';
import 'enums.dart';

class RecipeIngredient {
  const RecipeIngredient({
    required this.id,
    required this.quantity,
    required this.unit,
    required this.unitCost,
    required this.totalCost,
    this.ingredientId,
    this.ingredientName,
    this.subRecipeName,
  });

  final String id;
  final double quantity;
  final IngredientUnit unit;
  final double unitCost;
  final double totalCost;

  /// The underlying ingredient id (null for sub-recipe lines) — needed to
  /// prefill the recipe editor.
  final String? ingredientId;
  final String? ingredientName;
  final String? subRecipeName;

  String get name => ingredientName ?? subRecipeName ?? 'Item';

  factory RecipeIngredient.fromJson(Map<String, dynamic> json) {
    final ing = json['ingredient'] as Map<String, dynamic>?;
    final sub = json['subRecipe'] as Map<String, dynamic>?;
    return RecipeIngredient(
      id: json['id'].toString(),
      quantity: asDouble(json['quantity']),
      unit: IngredientUnit.fromWire(json['unit'] as String?),
      unitCost: asDouble(json['unitCost']),
      totalCost: asDouble(json['totalCost']),
      ingredientId: ing?['id']?.toString(),
      ingredientName: ing?['name']?.toString(),
      subRecipeName: sub?['name']?.toString(),
    );
  }
}

class Recipe {
  const Recipe({
    required this.id,
    required this.name,
    required this.yield_,
    required this.yieldUnit,
    required this.ingredientCost,
    required this.costPerPortion,
    required this.isSemiFinished,
    required this.isActive,
    required this.ingredients,
    this.description,
    this.productId,
    this.productName,
  });

  final String id;
  final String name;
  final double yield_;
  final String yieldUnit;
  final double ingredientCost;
  final double costPerPortion;
  final bool isSemiFinished;
  final bool isActive;
  final List<RecipeIngredient> ingredients;
  final String? description;

  /// The menu product this recipe is the blueprint for. Needed to prefill the
  /// product picker when editing.
  final String? productId;
  final String? productName;

  factory Recipe.fromJson(Map<String, dynamic> json) => Recipe(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        yield_: asDouble(json['yield']),
        yieldUnit: (json['yieldUnit'] ?? '').toString(),
        ingredientCost: asDouble(json['ingredientCost']),
        costPerPortion: asDouble(json['costPerPortion']),
        isSemiFinished: asBool(json['isSemiFinished']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
        productId: asStringOrNull(json['productId']),
        productName: (json['product'] as Map<String, dynamic>?)?['name']?.toString(),
        ingredients:
            asMapList(json['ingredients']).map(RecipeIngredient.fromJson).toList(),
      );
}
