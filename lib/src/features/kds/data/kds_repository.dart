import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';

/// Port of `../client/src/api/kds.ts`.
class KdsRepository {
  KdsRepository(this._api);
  final ApiClient _api;

  Future<List<KdsOrder>> orders({KitchenStatus? status}) =>
      _api.get<List<KdsOrder>>(
        '/kds/orders',
        query: {if (status != null) 'status': status.wire},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KdsOrder.fromJson)
            .toList(),
      );

  Future<KdsStats> stats() => _api.get<KdsStats>('/kds/stats',
      parse: (d) => KdsStats.fromJson(d as Map<String, dynamic>));

  Future<KdsOrder> setStatus(String id, KitchenStatus status) =>
      _api.patch<KdsOrder>('/kds/orders/$id/status',
          body: {'status': status.wire},
          parse: (d) => KdsOrder.fromJson(d as Map<String, dynamic>));
}

final kdsRepositoryProvider = Provider<KdsRepository>(
  (ref) => KdsRepository(ref.watch(apiClientProvider)),
);

final kdsOrdersProvider = FutureProvider.autoDispose<List<KdsOrder>>(
  (ref) => ref.watch(kdsRepositoryProvider).orders(),
);

final kdsStatsProvider = FutureProvider.autoDispose<KdsStats>(
  (ref) => ref.watch(kdsRepositoryProvider).stats(),
);
