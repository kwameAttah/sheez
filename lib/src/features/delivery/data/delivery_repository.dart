import 'dart:async';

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
  Future<Paginated<DeliveryOrder>> listOrders({
    DeliveryOrderStatus? status,
    int page = 1,
  }) => _api.getPaginated(
    '/delivery-orders',
    query: {
      if (status != null) 'status': status.wire,
      'page': page,
      'limit': 25,
    },
    parseItem: DeliveryOrder.fromJson,
  );

  Future<DeliveryStats> stats() => _api.get<DeliveryStats>(
    '/delivery-orders/stats',
    parse: (d) => DeliveryStats.fromJson(d as Map<String, dynamic>),
  );

  Future<DeliveryOrder> setStatus(String id, DeliveryOrderStatus status) =>
      _api.put<DeliveryOrder>(
        '/delivery-orders/$id/status',
        body: {'status': status.wire},
        parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>),
      );

  Future<DeliveryOrder> assignDriver(String id, String driverId) =>
      _api.put<DeliveryOrder>(
        '/delivery-orders/$id/assign',
        body: {'driverId': driverId},
        parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>),
      );

  /// Record a (pay-later) payment against a delivery order. Port of the React
  /// `deliveryOrdersApi.recordPayment`. The server's `recordPaymentSchema`
  /// requires BOTH the amount collected and the tender, so [amountPaid] is
  /// mandatory (callers pass the order total for a full pay-later collection).
  /// `PUT /delivery-orders/:id/payment`.
  Future<DeliveryOrder> recordPayment(
    String id, {
    required num amountPaid,
    String method = 'CASH',
  }) => _api.put<DeliveryOrder>(
    '/delivery-orders/$id/payment',
    body: {'amountPaid': amountPaid, 'paymentMethod': method},
    parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>),
  );

  /// Create a delivery order taken in-store (phone / walk-in). The backend
  /// requires an existing [customerId]; the delivery fee is derived server-side
  /// from [deliveryZoneId] when given.
  Future<DeliveryOrder> createOrder({
    required String customerId,
    required String deliveryAddress,
    required OrderChannel channel,
    required PaymentMethod paymentMethod,
    required List<({String productId, int quantity, String? notes})> items,
    String? deliveryZoneId,
    String? landmark,
    String? customerNotes,
  }) => _api.post<DeliveryOrder>(
    '/delivery-orders',
    body: {
      'customerId': customerId,
      'deliveryAddress': deliveryAddress,
      'channel': channel.wire,
      'paymentMethod': paymentMethod.wire,
      'items': [
        for (final it in items)
          {
            'productId': it.productId,
            'quantity': it.quantity,
            if (it.notes != null && it.notes!.isNotEmpty) 'notes': it.notes,
          },
      ],
      if (deliveryZoneId != null) 'deliveryZoneId': deliveryZoneId,
      if (landmark != null && landmark.isNotEmpty) 'landmark': landmark,
      if (customerNotes != null && customerNotes.isNotEmpty)
        'customerNotes': customerNotes,
    },
    parse: (d) => DeliveryOrder.fromJson(d as Map<String, dynamic>),
  );

  // ---- zones ----
  // activeOnly=true → the admin lists the tenant's live zones. Without it the
  // server route (`list(activeOnly === 'true')`) defaults to isActive==false and
  // returns nothing, so the Zones tab looked empty despite zones existing.
  Future<List<DeliveryZone>> listZones() => _api.get<List<DeliveryZone>>(
    '/delivery-zones',
    query: const {'activeOnly': 'true'},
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
  }) => _api.post<DeliveryZone>(
    '/delivery-zones',
    body: {
      'name': name,
      'deliveryFee': deliveryFee,
      'minOrderAmount': minOrderAmount,
      'estimatedTime': estimatedTime,
      'areas': areas,
    },
    parse: (d) => DeliveryZone.fromJson(d as Map<String, dynamic>),
  );

  Future<DeliveryZone> updateZone(
    String id, {
    String? name,
    double? deliveryFee,
    double? minOrderAmount,
    int? estimatedTime,
    List<String>? areas,
  }) => _api.put<DeliveryZone>(
    '/delivery-zones/$id',
    body: {
      if (name != null) 'name': name,
      if (deliveryFee != null) 'deliveryFee': deliveryFee,
      if (minOrderAmount != null) 'minOrderAmount': minOrderAmount,
      if (estimatedTime != null) 'estimatedTime': estimatedTime,
      if (areas != null) 'areas': areas,
    },
    parse: (d) => DeliveryZone.fromJson(d as Map<String, dynamic>),
  );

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

/// Loads delivery orders for the active status filter and keeps the list fresh
/// by polling every 12s (mirrors the POS online-orders board). Polling assigns
/// a new `AsyncData` directly so the list never flashes a skeleton on refresh.
class DeliveryOrdersNotifier
    extends AutoDisposeAsyncNotifier<Paginated<DeliveryOrder>> {
  static const _pollInterval = Duration(seconds: 12);
  Timer? _timer;

  @override
  Future<Paginated<DeliveryOrder>> build() async {
    final status = ref.watch(deliveryStatusFilterProvider);
    _timer?.cancel();
    _timer = Timer.periodic(_pollInterval, (_) => _poll(status));
    ref.onDispose(() => _timer?.cancel());
    return ref.read(deliveryRepositoryProvider).listOrders(status: status);
  }

  Future<void> _poll(DeliveryOrderStatus? status) async {
    try {
      final fresh = await ref
          .read(deliveryRepositoryProvider)
          .listOrders(status: status);
      state = AsyncData(fresh);
    } catch (_) {
      // Keep the current list on a transient fetch failure.
    }
  }
}

final deliveryOrdersProvider =
    AsyncNotifierProvider.autoDispose<
      DeliveryOrdersNotifier,
      Paginated<DeliveryOrder>
    >(DeliveryOrdersNotifier.new);

final deliveryStatsProvider = FutureProvider.autoDispose<DeliveryStats>(
  (ref) => ref.watch(deliveryRepositoryProvider).stats(),
);

final deliveryZonesProvider = FutureProvider.autoDispose<List<DeliveryZone>>(
  (ref) => ref.watch(deliveryRepositoryProvider).listZones(),
);

final driversProvider = FutureProvider.autoDispose<List<Driver>>(
  (ref) => ref.watch(deliveryRepositoryProvider).listDrivers(),
);
