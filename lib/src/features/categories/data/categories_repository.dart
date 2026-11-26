import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/category.dart';

/// Port of `../client/src/api/categories.ts`.
class CategoriesRepository {
  CategoriesRepository(this._api);
  final ApiClient _api;

  Future<List<Category>> list({bool includeInactive = false}) =>
      _api.get<List<Category>>(
        '/categories',
        query: {'includeInactive': includeInactive},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Category.fromJson)
            .toList(),
      );

  Future<Category> create({
    required String name,
    String? description,
    String? color,
    int? sortOrder,
    String? group,
    List<String>? branchIds,
  }) =>
      _api.post<Category>(
        '/categories',
        body: {
          'name': name,
          if (description != null) 'description': description,
          if (color != null) 'color': color,
          if (sortOrder != null) 'sortOrder': sortOrder,
          if (group != null) 'group': group,
          if (branchIds != null && branchIds.isNotEmpty) 'branchIds': branchIds,
        },
        parse: (d) => Category.fromJson(d as Map<String, dynamic>),
      );

  Future<Category> update(
    String id, {
    String? name,
    String? description,
    String? color,
    int? sortOrder,
    bool? isActive,
    // Pass '' to clear the group; the server trims empty -> null.
    String? group,
    // The branches whose till sells it; an empty list means every branch.
    // Leave null to keep what is stored.
    List<String>? branchIds,
  }) =>
      _api.put<Category>(
        '/categories/$id',
        body: {
          if (name != null) 'name': name,
          if (description != null) 'description': description,
          if (color != null) 'color': color,
          if (sortOrder != null) 'sortOrder': sortOrder,
          if (isActive != null) 'isActive': isActive,
          if (group != null) 'group': group,
          if (branchIds != null) 'branchIds': branchIds,
        },
        parse: (d) => Category.fromJson(d as Map<String, dynamic>),
      );

  Future<void> delete(String id) => _api.delete('/categories/$id');
}

final categoriesRepositoryProvider = Provider<CategoriesRepository>(
  (ref) => CategoriesRepository(ref.watch(apiClientProvider)),
);

final categoriesListProvider = FutureProvider.autoDispose<List<Category>>(
  (ref) => ref.watch(categoriesRepositoryProvider).list(includeInactive: true),
);

/// Current 1-based page for the categories list. Categories are fetched in full
/// (the same provider also feeds the product-form dropdown and POS chips), so
/// this paginates the display client-side. Clamped to range in the page.
final categoriesPageProvider = StateProvider.autoDispose<int>((ref) => 1);
