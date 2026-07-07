import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/kitchen.dart';
import '../../../models/preparation.dart';
import '../../../models/recipe.dart';
import '../../../models/waste.dart';
import '../../auth/application/auth_controller.dart';

/// Port of the kitchen-management APIs: `kitchens`, `ingredients`, `recipes`,
/// `preparations`, `waste`.
class KitchenRepository {
  KitchenRepository(this._api);
  final ApiClient _api;

  // ---- kitchens ----
  Future<List<Kitchen>> listKitchens() => _api.get<List<Kitchen>>(
        '/kitchens',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Kitchen.fromJson)
            .toList(),
      );

  // ---- ingredients ----
  Future<Paginated<Ingredient>> listIngredients(
          {String? search,
          IngredientCategory? category,
          int page = 1,
          int limit = 200}) =>
      _api.getPaginated(
        '/ingredients',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          if (category != null) 'category': category.wire,
          'page': page,
          'limit': limit,
        },
        parseItem: Ingredient.fromJson,
      );

  Future<Ingredient> createIngredient(
          {required String name,
          required IngredientUnit unit,
          required double costPerUnit,
          IngredientCategory? category}) =>
      _api.post<Ingredient>('/ingredients',
          body: {
            'name': name,
            'unit': unit.wire,
            'costPerUnit': costPerUnit,
            if (category != null) 'category': category.wire,
          },
          parse: (d) => Ingredient.fromJson(d as Map<String, dynamic>));

  Future<Ingredient> updateIngredient(String id,
          {String? name,
          IngredientUnit? unit,
          double? costPerUnit,
          IngredientCategory? category}) =>
      _api.put<Ingredient>('/ingredients/$id',
          body: {
            if (name != null) 'name': name,
            if (unit != null) 'unit': unit.wire,
            if (costPerUnit != null) 'costPerUnit': costPerUnit,
            if (category != null) 'category': category.wire,
          },
          parse: (d) => Ingredient.fromJson(d as Map<String, dynamic>));

  Future<void> deleteIngredient(String id) => _api.delete('/ingredients/$id');

  /// Ingredient with its per-kitchen stock + purchased/consumed counters.
  Future<IngredientDetail> ingredientDetail(String id) =>
      _api.get<IngredientDetail>('/ingredients/$id',
          parse: (d) => IngredientDetail.fromJson(d as Map<String, dynamic>));

  /// Recent stock deliveries for an ingredient.
  Future<List<IngredientPurchase>> ingredientPurchases(String id,
          {String? kitchenId}) =>
      _api.get<List<IngredientPurchase>>(
        '/ingredients/$id/purchases',
        query: {if (kitchenId != null) 'kitchenId': kitchenId},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(IngredientPurchase.fromJson)
            .toList(),
      );

  /// Record a stock delivery — ADDS [quantity] to the kitchen's stock and logs
  /// the purchase (drives the purchased / consumed / left summary).
  Future<void> receiveStock({
    required String kitchenId,
    required String ingredientId,
    required double quantity,
    double? unitCost,
    String? note,
  }) =>
      _api.post<void>('/ingredients/stock/receive',
          body: {
            'kitchenId': kitchenId,
            'ingredientId': ingredientId,
            'quantity': quantity,
            if (unitCost != null) 'unitCost': unitCost,
            if (note != null && note.isNotEmpty) 'note': note,
          },
          parse: (_) {});

  // ---- recipes ----
  Future<Paginated<Recipe>> listRecipes({String? search, int page = 1}) =>
      _api.getPaginated(
        '/recipes',
        query: {if (search != null && search.isNotEmpty) 'search': search, 'page': page, 'limit': 50},
        parseItem: Recipe.fromJson,
      );

  Future<Recipe> getRecipe(String id) => _api.get<Recipe>('/recipes/$id',
      parse: (d) => Recipe.fromJson(d as Map<String, dynamic>));

  /// Create a recipe: "this product's plate is made from these ingredients,
  /// and one cook yields [yieldQty] portions" (e.g. 1 BAG rice → 25 plates).
  Future<Recipe> createRecipe({
    required String name,
    required double yieldQty,
    String? productId,
    required List<({String ingredientId, double quantity, IngredientUnit unit})>
        ingredients,
  }) =>
      _api.post<Recipe>('/recipes',
          body: {
            'name': name,
            'yield': yieldQty,
            if (productId != null) 'productId': productId,
            'ingredients': [
              for (final i in ingredients)
                {
                  'ingredientId': i.ingredientId,
                  'quantity': i.quantity,
                  'unit': i.unit.wire,
                },
            ],
          },
          parse: (d) => Recipe.fromJson(d as Map<String, dynamic>));

  // ---- preparations ----
  Future<Paginated<Preparation>> listPreparations({int page = 1}) =>
      _api.getPaginated('/preparations',
          query: {'page': page, 'limit': 50}, parseItem: Preparation.fromJson);

  Future<PreparationStats> preparationStats() => _api.get<PreparationStats>(
        '/preparations/stats',
        parse: (d) => PreparationStats.fromJson(d as Map<String, dynamic>),
      );

  Future<Preparation> createPreparation({
    required String kitchenId,
    String? recipeId,
    String? productId,
    required double quantityMade,
    DateTime? expiresAt,
  }) =>
      _api.post<Preparation>('/preparations',
          body: {
            'kitchenId': kitchenId,
            if (recipeId != null) 'recipeId': recipeId,
            if (productId != null) 'productId': productId,
            'quantityMade': quantityMade,
            if (expiresAt != null) 'expiresAt': expiresAt.toIso8601String(),
          },
          parse: (d) => Preparation.fromJson(d as Map<String, dynamic>));

  // ---- waste ----
  Future<Paginated<WasteLog>> listWaste({int page = 1}) => _api.getPaginated(
        '/waste',
        query: {'page': page, 'limit': 50},
        parseItem: WasteLog.fromJson,
      );

  Future<WasteStats> wasteStats() => _api.get<WasteStats>('/waste/stats',
      parse: (d) => WasteStats.fromJson(d as Map<String, dynamic>));

  Future<WasteLog> logWaste({
    required String kitchenId,
    required String ingredientId,
    required double quantity,
    required IngredientUnit unit,
    required WasteReason reason,
    String? notes,
  }) =>
      _api.post<WasteLog>('/waste',
          body: {
            'kitchenId': kitchenId,
            'ingredientId': ingredientId,
            'quantity': quantity,
            'unit': unit.wire,
            'reason': reason.wire,
            if (notes != null) 'notes': notes,
          },
          parse: (d) => WasteLog.fromJson(d as Map<String, dynamic>));
}

final kitchenRepositoryProvider = Provider<KitchenRepository>(
  (ref) => KitchenRepository(ref.watch(apiClientProvider)),
);

final kitchensProvider = FutureProvider<List<Kitchen>>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch (logout → login)
  return ref.watch(kitchenRepositoryProvider).listKitchens();
});
final ingredientsProvider =
    FutureProvider.autoDispose<Paginated<Ingredient>>(
  (ref) => ref.watch(kitchenRepositoryProvider).listIngredients(),
);

/// Detail (per-kitchen stock + purchased/consumed counters) for one ingredient.
final ingredientDetailProvider =
    FutureProvider.autoDispose.family<IngredientDetail, String>(
  (ref, id) => ref.watch(kitchenRepositoryProvider).ingredientDetail(id),
);

/// Recent stock deliveries for one ingredient.
final ingredientPurchasesProvider =
    FutureProvider.autoDispose.family<List<IngredientPurchase>, String>(
  (ref, id) => ref.watch(kitchenRepositoryProvider).ingredientPurchases(id),
);
final recipesProvider = FutureProvider.autoDispose<Paginated<Recipe>>(
  (ref) => ref.watch(kitchenRepositoryProvider).listRecipes(),
);
final preparationsProvider =
    FutureProvider.autoDispose<Paginated<Preparation>>(
  (ref) => ref.watch(kitchenRepositoryProvider).listPreparations(),
);
final preparationStatsProvider = FutureProvider.autoDispose<PreparationStats>(
  (ref) => ref.watch(kitchenRepositoryProvider).preparationStats(),
);
final wasteProvider = FutureProvider.autoDispose<Paginated<WasteLog>>(
  (ref) => ref.watch(kitchenRepositoryProvider).listWaste(),
);
final wasteStatsProvider = FutureProvider.autoDispose<WasteStats>(
  (ref) => ref.watch(kitchenRepositoryProvider).wasteStats(),
);
