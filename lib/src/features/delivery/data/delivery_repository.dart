import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/delivery.dart';
import '../../../models/driver.dart';
import '../../../models/enums.dart';

/// Port of `delivery-orders.ts`, `delivery-zones.ts`, `drivers.ts`.
class DeliveryRepository {
  DeliveryRepository(this._api);
  final ApiClient _api;

  // ---- orders ----
  Future<Paginated<DeliveryOrder>> listOrders(
          {DeliveryOrderStatus? status, int page = 1}) =>
      _api.getPaginated(
        '/delivery-orders',
        query: {if (status != null) 'status': status.wire, 'page': page, 'limit': 25},
        parseItem: DeliveryOrder.fromJson,
      );

  Future<DeliveryStats> stats() => _api.get<DeliveryStats>(
        '/delivery-orders/stats',
        parse: (d) => DeliveryStats.fromJson(d as Map<String, dynamic>),
      );

  Future<DeliveryOrder> setStatus(String id, DeliveryOrderStatus status) =>
      _api.put<DeliveryOrder>('/delivery-orders/$id/status',
          body: {'status': status.wire},
          parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>));

  Future<DeliveryOrder> assignDriver(String id, String driverId) =>
      _api.put<DeliveryOrder>('/delivery-orders/$id/assign',
          body: {'driverId': driverId},
          parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>));

  // ---- zones ----
  Future<List<DeliveryZone>> listZones() => _api.get<List<DeliveryZone>>(
        '/delivery-zones',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(DeliveryZone.fromJson)
            .toList(),
      );

  Future<DeliveryZone> createZone({
    required String name,
    required double deliveryFee,
    double minOrderAmount = 0,
    int estimatedTime = 30,
    List<String> areas = const [],
  }) =>
      _api.post<DeliveryZone>('/delivery-zones',
          body: {
            'name': name,
            'deliveryFee': deliveryFee,
            'minOrderAmount': minOrderAmount,
            'estimatedTime': estimatedTime,
            'areas': areas,
          },
          parse: (d) => DeliveryZone.fromJson(d as Map<String, dynamic>));

  Future<void> deleteZone(String id) => _api.delete('/delivery-zones/$id');

  // ---- drivers ----
  Future<List<Driver>> listDrivers() => _api.get<List<Driver>>(
        '/drivers',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Driver.fromJson)
            .toList(),
      );
}

final deliveryRepositoryProvider = Provider<DeliveryRepository>(
  (ref) => DeliveryRepository(ref.watch(apiClientProvider)),
);

final deliveryStatusFilterProvider =
    StateProvider.autoDispose<DeliveryOrderStatus?>((ref) => null);

final deliveryOrdersProvider =
    FutureProvider.autoDispose<Paginated<DeliveryOrder>>(
  (ref) => ref
      .watch(deliveryRepositoryProvider)
      .listOrders(status: ref.watch(deliveryStatusFilterProvider)),
);

final deliveryStatsProvider = FutureProvider.autoDispose<DeliveryStats>(
  (ref) => ref.watch(deliveryRepositoryProvider).stats(),
);

final deliveryZonesProvider = FutureProvider.autoDispose<List<DeliveryZone>>(
  (ref) => ref.watch(deliveryRepositoryProvider).listZones(),
);

final driversProvider = FutureProvider.autoDispose<List<Driver>>(
  (ref) => ref.watch(deliveryRepositoryProvider).listDrivers(),
);
