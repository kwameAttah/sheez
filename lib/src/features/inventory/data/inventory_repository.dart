import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../../models/stock_adjustment.dart';

class StockLevels {
  const StockLevels({required this.products, required this.summary});
  final List<Product> products;
  final StockSummary summary;
}

/// Port of `../client/src/api/stock.ts`.
class InventoryRepository {
  InventoryRepository(this._api);
  final ApiClient _api;

  Future<StockLevels> getStockLevels({String? categoryId, bool lowStockOnly = false}) =>
      _api.get<StockLevels>(
        '/stock',
        query: {
          if (categoryId != null) 'categoryId': categoryId,
          if (lowStockOnly) 'lowStockOnly': 'true',
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return StockLevels(
            products: asMapList(m['products']).map(Product.fromJson).toList(),
            summary: StockSummary.fromJson((m['summary'] as Map<String, dynamic>?) ?? const {}),
          );
        },
      );

  Future<Paginated<StockAdjustment>> getAdjustments({String? productId, int page = 1}) =>
      _api.getPaginated(
        '/stock/adjustments',
        query: {if (productId != null) 'productId': productId, 'page': page, 'limit': 25},
        parseItem: StockAdjustment.fromJson,
      );

  /// Move [quantity] of [productId] from [fromBranchId] to [toBranchId].
  /// Server enforces PER_BRANCH stock mode + access to both branches.
  Future<Map<String, dynamic>> transferStock({
    required String productId,
    required String fromBranchId,
    required String toBranchId,
    required double quantity,
    String? reason,
  }) => _api.post<Map<String, dynamic>>(
    '/stock/transfer',
    body: {
      'productId': productId,
      'fromBranchId': fromBranchId,
      'toBranchId': toBranchId,
      'quantity': quantity,
      if (reason != null && reason.isNotEmpty) 'reason': reason,
    },
    parse: (d) => (d as Map<String, dynamic>?) ?? const {},
  );

  Future<StockAdjustment> createAdjustment({
    required String productId,
    required StockAdjustmentType type,
    required double quantity,
    String? reason,
    String? reference,
    // Optional: what one unit cost on a purchase (pesewas). Only sent when the
    // store keeps stock in its books (finance_accounting); the server stores it
    // on the adjustment and nothing else reads it.
    int? unitCostCents,
  }) => _api.post<StockAdjustment>(
    '/stock/adjust',
    body: {
      'productId': productId,
      'type': type.wire,
      'quantity': quantity,
      if (reason != null) 'reason': reason,
      if (reference != null) 'reference': reference,
      if (unitCostCents != null) 'unitCost': unitCostCents / 100,
    },
    parse: (d) => StockAdjustment.fromJson(d as Map<String, dynamic>),
  );
}

final inventoryRepositoryProvider = Provider<InventoryRepository>(
  (ref) => InventoryRepository(ref.watch(apiClientProvider)),
);

final stockLevelsProvider = FutureProvider.autoDispose<StockLevels>(
  (ref) => ref.watch(inventoryRepositoryProvider).getStockLevels(),
);

final stockAdjustmentsProvider = FutureProvider.autoDispose<Paginated<StockAdjustment>>(
  (ref) => ref.watch(inventoryRepositoryProvider).getAdjustments(),
);
