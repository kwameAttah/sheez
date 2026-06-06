import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/product.dart';

class ProductFilters {
  const ProductFilters({this.search, this.categoryId, this.lowStock, this.page = 1, this.limit = 30});
  final String? search;
  final String? categoryId;
  final bool? lowStock;
  final int page;
  final int limit;

  Map<String, dynamic> toQuery() => {
        if (search != null && search!.isNotEmpty) 'search': search,
        if (categoryId != null) 'categoryId': categoryId,
        if (lowStock == true) 'lowStock': 'true',
        'page': page,
        'limit': limit,
      };
}

/// Port of `../client/src/api/products.ts` (read paths; write paths added with
/// the product editor).
class ProductsRepository {
  ProductsRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Product>> list(ProductFilters filters) => _api.getPaginated(
        '/products',
        query: filters.toQuery(),
        parseItem: Product.fromJson,
      );

  Future<Product> getById(String id) => _api.get<Product>(
        '/products/$id',
        parse: (d) => Product.fromJson(d as Map<String, dynamic>),
      );

  Future<List<Product>> lowStock() => _api.get<List<Product>>(
        '/products/low-stock',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Product.fromJson)
            .toList(),
      );

  // ---- write paths (POST/PUT/DELETE /products) ----

  Future<Product> create(Map<String, dynamic> input) => _api.post<Product>(
        '/products',
        body: input,
        parse: (d) => Product.fromJson(d as Map<String, dynamic>),
      );

  Future<Product> update(String id, Map<String, dynamic> input) =>
      _api.put<Product>(
        '/products/$id',
        body: input,
        parse: (d) => Product.fromJson(d as Map<String, dynamic>),
      );

  Future<void> deleteProduct(String id) => _api.delete('/products/$id');
}

final productsRepositoryProvider = Provider<ProductsRepository>(
  (ref) => ProductsRepository(ref.watch(apiClientProvider)),
);

/// Current product search query (client state).
final productSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Current 1-based page for the products list. Reset to 1 whenever the search
/// changes (see ProductsPage) so a stale page never outlives a new filter.
final productPageProvider = StateProvider.autoDispose<int>((ref) => 1);

final productListProvider =
    FutureProvider.autoDispose<Paginated<Product>>((ref) {
  final search = ref.watch(productSearchProvider);
  final page = ref.watch(productPageProvider);
  return ref
      .watch(productsRepositoryProvider)
      .list(ProductFilters(search: search, page: page));
});
