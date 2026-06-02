import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/restaurant_table.dart';

/// Port of `../client/src/api/tables.ts`.
class TablesRepository {
  TablesRepository(this._api);
  final ApiClient _api;

  Future<List<RestaurantTable>> list() => _api.get<List<RestaurantTable>>(
        '/tables',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(RestaurantTable.fromJson)
            .toList(),
      );

  Future<RestaurantTable> create(
          {required String number, String? name, required int capacity}) =>
      _api.post<RestaurantTable>('/tables',
          body: {'number': number, if (name != null) 'name': name, 'capacity': capacity},
          parse: (d) => RestaurantTable.fromJson(d as Map<String, dynamic>));

  Future<RestaurantTable> setStatus(String id, TableStatus status) =>
      _api.patch<RestaurantTable>('/tables/$id/status',
          body: {'status': status.wire},
          parse: (d) => RestaurantTable.fromJson(d as Map<String, dynamic>));

  Future<void> delete(String id) => _api.delete('/tables/$id');
}

final tablesRepositoryProvider = Provider<TablesRepository>(
  (ref) => TablesRepository(ref.watch(apiClientProvider)),
);

final tablesProvider = FutureProvider.autoDispose<List<RestaurantTable>>(
  (ref) => ref.watch(tablesRepositoryProvider).list(),
);
