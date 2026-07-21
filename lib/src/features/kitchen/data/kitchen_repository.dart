import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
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
          IngredientCategory? category,
          String? purchaseUnit,
          double? unitsPerPurchase,
          IngredientUnit? intermediateUnit,
          double? intermediateQtyPerPurchase}) =>
      _api.post<Ingredient>('/ingredients',
          body: {
            'name': name,
            'unit': unit.wire,
            'costPerUnit': costPerUnit,
            if (category != null) 'category': category.wire,
            if (purchaseUnit != null && purchaseUnit.isNotEmpty) ...{
              'purchaseUnit': purchaseUnit,
              'unitsPerPurchase': unitsPerPurchase,
              if (intermediateUnit != null)
                'intermediateUnit': intermediateUnit.wire,
              if (intermediateQtyPerPurchase != null)
                'intermediateQtyPerPurchase': intermediateQtyPerPurchase,
            },
          },
          parse: (d) => Ingredient.fromJson(d as Map<String, dynamic>));

  Future<Ingredient> updateIngredient(String id,
          {String? name,
          IngredientUnit? unit,
          double? costPerUnit,
          IngredientCategory? category,
          String? purchaseUnit,
          double? unitsPerPurchase,
          IngredientUnit? intermediateUnit,
          double? intermediateQtyPerPurchase}) =>
      _api.put<Ingredient>('/ingredients/$id',
          body: {
            if (name != null) 'name': name,
            if (unit != null) 'unit': unit.wire,
            if (costPerUnit != null) 'costPerUnit': costPerUnit,
            if (category != null) 'category': category.wire,
            // Conversion fields move together. Send an empty purchaseUnit to
            // CLEAR the whole config (survives client null-stripping); the
            // server re-normalizes whenever any conversion key is present.
            'purchaseUnit': purchaseUnit ?? '',
            'unitsPerPurchase': unitsPerPurchase,
            'intermediateUnit': intermediateUnit?.wire,
            'intermediateQtyPerPurchase': intermediateQtyPerPurchase,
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

  /// Record a stock delivery — ADDS to the kitchen's stock and logs the purchase
  /// (drives the purchased / consumed / left summary). Provide exactly one of
  /// [quantity] (in the ingredient's stock unit) or [purchaseQuantity] (in the
  /// ingredient's purchase unit; the server converts it via unitsPerPurchase).
  /// [totalCost] is the whole-delivery price (e.g. ₵400/box); [unitCost] is per
  /// stock unit.
  Future<void> receiveStock({
    required String kitchenId,
    required String ingredientId,
    double? quantity,
    double? purchaseQuantity,
    double? unitCost,
    double? totalCost,
    String? note,
  }) =>
      _api.post<void>('/ingredients/stock/receive',
          body: {
            'kitchenId': kitchenId,
            'ingredientId': ingredientId,
            if (quantity != null) 'quantity': quantity,
            if (purchaseQuantity != null) 'purchaseQuantity': purchaseQuantity,
            if (unitCost != null) 'unitCost': unitCost,
            if (totalCost != null) 'totalCost': totalCost,
            if (note != null && note.isNotEmpty) 'note': note,
          },
          parse: (_) {});

  /// Set a kitchen's current stock for an ingredient to an ABSOLUTE value
  /// (unlike receiveStock, which adds). Used for opening counts / corrections;
  /// re-run safe (idempotent).
  Future<void> setStock({
    required String kitchenId,
    required String ingredientId,
    double? currentStock,
    double? minStock,
  }) =>
      _api.put<void>('/ingredients/stock',
          body: {
            'kitchenId': kitchenId,
            'ingredientId': ingredientId,
            if (currentStock != null) 'currentStock': currentStock,
            if (minStock != null) 'minStock': minStock,
          },
          parse: (_) {});

  /// Aggregate current stock per ingredient across all active kitchens, for the
  /// inventory list's "in stock" readout. One call per kitchen (single-kitchen
  /// tenants → one call).
  Future<Map<String, double>> ingredientStockMap() async {
    final kitchens = await listKitchens();
    final map = <String, double>{};
    for (final k in kitchens.where((k) => k.isActive)) {
      final rows = await _api.get<List<Map<String, dynamic>>>(
        '/ingredients/kitchen/${k.id}/stock',
        parse: (d) {
          final stock = (d as Map<String, dynamic>?)?['stock'] as List? ??
              const [];
          return stock.whereType<Map<String, dynamic>>().toList();
        },
      );
      for (final r in rows) {
        final id = (r['ingredientId'] ?? '').toString();
        if (id.isEmpty) continue;
        map[id] = (map[id] ?? 0) + asDouble(r['currentStock']);
      }
    }
    return map;
  }

  /// Ingredients that recent sales could NOT take because kitchen stock was
  /// empty. Deduction caps at zero rather than failing the sale, so this is the
  /// only signal that the kitchen ran dry.
  Future<List<IngredientShortfall>> shortfalls({int days = 7}) =>
      _api.get<List<IngredientShortfall>>(
        '/ingredients/shortfalls',
        query: {'days': days},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(IngredientShortfall.fromJson)
            .toList(),
      );

  /// One page of the kitchen ledger — everything that entered or left (sales,
  /// deliveries, waste), newest first.
  ///
  /// [from] is the start of the range being viewed, computed locally so that
  /// "today" means the viewer's midnight. [before] pages backwards: pass the
  /// oldest `at` already held.
  Future<List<KitchenMovement>> movements({
    DateTime? from,
    DateTime? before,
    int limit = 40,
  }) =>
      _api.get<List<KitchenMovement>>(
        '/ingredients/movements',
        query: {
          'limit': limit,
          if (from != null) 'from': from.toUtc().toIso8601String(),
          if (before != null) 'before': before.toUtc().toIso8601String(),
        },
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KitchenMovement.fromJson)
            .toList(),
      );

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
  /// A recipe is just [menu product → ingredients it consumes]. The server
  /// derives the name from the product and defaults yield to 1, so neither is
  /// sent from here.
  Future<Recipe> createRecipe({
    required String productId,
    required List<({String ingredientId, double quantity, IngredientUnit unit})>
        ingredients,
  }) =>
      _api.post<Recipe>('/recipes',
          body: {
            'productId': productId,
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

  /// Update an existing recipe's product and ingredient lines.
  Future<Recipe> updateRecipe(
    String id, {
    required String productId,
    required List<({String ingredientId, double quantity, IngredientUnit unit})>
        ingredients,
  }) =>
      _api.put<Recipe>('/recipes/$id',
          body: {
            'productId': productId,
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

/// Current stock per ingredient (id → qty in stock unit), summed across active
/// kitchens — powers the "in stock" readout on the inventory list.
final ingredientStockMapProvider =
    FutureProvider.autoDispose<Map<String, double>>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch
  return ref.watch(kitchenRepositoryProvider).ingredientStockMap();
});

/// Ingredients recent sales ran out of — drives the Inventory tab's warning.
final ingredientShortfallsProvider =
    FutureProvider.autoDispose<List<IngredientShortfall>>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch
  return ref.watch(kitchenRepositoryProvider).shortfalls();
});

/// The window the Movements tab shows. `today` is the default — the kitchen's
/// own shift is the question staff actually have.
enum MovementRange {
  today('Today'),
  week('7 days'),
  month('30 days'),
  quarter('3 months');

  const MovementRange(this.label);
  final String label;

  /// Start of the window, in the viewer's own timezone.
  DateTime startFrom(DateTime now) => switch (this) {
        MovementRange.today => DateTime(now.year, now.month, now.day),
        MovementRange.week => now.subtract(const Duration(days: 7)),
        MovementRange.month => now.subtract(const Duration(days: 30)),
        MovementRange.quarter => now.subtract(const Duration(days: 90)),
      };
}

final movementsRangeProvider =
    StateProvider.autoDispose<MovementRange>((ref) => MovementRange.today);

/// A page of the ledger plus whether more is waiting behind it.
class MovementsFeed {
  const MovementsFeed({
    required this.items,
    required this.hasMore,
    this.loadingMore = false,
  });

  final List<KitchenMovement> items;
  final bool hasMore;
  final bool loadingMore;

  MovementsFeed copyWith({
    List<KitchenMovement>? items,
    bool? hasMore,
    bool? loadingMore,
  }) =>
      MovementsFeed(
        items: items ?? this.items,
        hasMore: hasMore ?? this.hasMore,
        loadingMore: loadingMore ?? this.loadingMore,
      );
}

/// The kitchen ledger for the selected range, paged newest-first.
class MovementsNotifier extends AutoDisposeAsyncNotifier<MovementsFeed> {
  static const pageSize = 40;

  @override
  Future<MovementsFeed> build() async {
    ref.watch(currentTenantIdProvider); // rebuild on tenant switch
    final range = ref.watch(movementsRangeProvider);
    final rows = await ref
        .watch(kitchenRepositoryProvider)
        .movements(from: range.startFrom(DateTime.now()), limit: pageSize);
    return MovementsFeed(items: rows, hasMore: rows.length >= pageSize);
  }

  /// Fetch the next page, keeping what's already on screen.
  Future<void> loadMore() async {
    final current = state.valueOrNull;
    if (current == null || !current.hasMore || current.loadingMore) return;
    state = AsyncData(current.copyWith(loadingMore: true));

    final range = ref.read(movementsRangeProvider);
    final oldest = current.items.isEmpty ? null : current.items.last.at;
    try {
      final next = await ref.read(kitchenRepositoryProvider).movements(
            from: range.startFrom(DateTime.now()),
            before: oldest,
            limit: pageSize,
          );
      // The cursor drops exact-millisecond ties, but a row could still repeat
      // if two movements share one — de-dupe rather than show it twice.
      final seen = current.items.map((m) => m.id).toSet();
      final fresh = next.where((m) => !seen.contains(m.id)).toList();
      state = AsyncData(MovementsFeed(
        items: [...current.items, ...fresh],
        hasMore: fresh.isNotEmpty && next.length >= pageSize,
      ));
    } catch (_) {
      // Keep what's on screen; the row stays tappable to retry.
      state = AsyncData(current.copyWith(loadingMore: false));
    }
  }
}

final kitchenMovementsProvider =
    AsyncNotifierProvider.autoDispose<MovementsNotifier, MovementsFeed>(
  MovementsNotifier.new,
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
/// Server-side search query for the recipes list (prefix-matches recipe name).
final recipeSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Current 1-based page for the recipes list. Reset to 1 whenever the search
/// changes (see RecipesTab) so a stale page never outlives a new filter.
final recipePageProvider = StateProvider.autoDispose<int>((ref) => 1);

final recipesProvider = FutureProvider.autoDispose<Paginated<Recipe>>(
  (ref) => ref.watch(kitchenRepositoryProvider).listRecipes(
        search: ref.watch(recipeSearchProvider),
        page: ref.watch(recipePageProvider),
      ),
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
