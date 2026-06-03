import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';
import '../application/kds_alert_controller.dart';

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

/// Selected stage filter tab. `null` means "All".
final kdsStageFilterProvider =
    StateProvider.autoDispose<KitchenStatus?>((ref) => null);

/// Loads kitchen orders and keeps the board fresh by polling every 10 seconds.
///
/// Unlike a plain `FutureProvider`, polling sets [state] to a new `AsyncData`
/// directly (never `AsyncLoading`), so the grid does not flash a skeleton on
/// each refresh. When a previously-unseen `NEW` ticket appears it triggers the
/// audible alert via [KdsAlertController].
class KdsOrdersNotifier extends AutoDisposeAsyncNotifier<List<KdsOrder>> {
  static const _pollInterval = Duration(seconds: 10);

  final Set<String> _seenNewIds = {};
  Timer? _timer;

  @override
  Future<List<KdsOrder>> build() async {
    _timer = Timer.periodic(_pollInterval, (_) => _poll());
    ref.onDispose(() => _timer?.cancel());

    final orders = await ref.read(kdsRepositoryProvider).orders();
    // Seed seen IDs so orders already on the board at first load don't alarm.
    _seenNewIds
      ..clear()
      ..addAll(_newIds(orders));
    return orders;
  }

  /// Manual refresh (Refresh button / after advancing a ticket). Same logic as
  /// the timer poll, but awaitable.
  Future<void> refresh() => _poll();

  Future<void> _poll() async {
    final List<KdsOrder> fresh;
    try {
      fresh = await ref.read(kdsRepositoryProvider).orders();
    } catch (_) {
      // Keep the existing board on a transient fetch failure.
      return;
    }

    final freshNewIds = _newIds(fresh);
    final hasNewArrivals = freshNewIds.any((id) => !_seenNewIds.contains(id));

    _seenNewIds
      ..clear()
      ..addAll(freshNewIds);

    state = AsyncData(fresh);

    if (hasNewArrivals) {
      await ref.read(kdsAlertControllerProvider.notifier).onNewOrders();
    }
  }

  Iterable<String> _newIds(List<KdsOrder> orders) => orders
      .where((o) => o.kitchenStatus == KitchenStatus.newOrder)
      .map((o) => o.id);
}

final kdsOrdersProvider =
    AsyncNotifierProvider.autoDispose<KdsOrdersNotifier, List<KdsOrder>>(
  KdsOrdersNotifier.new,
);

final kdsStatsProvider = FutureProvider.autoDispose<KdsStats>(
  (ref) => ref.watch(kdsRepositoryProvider).stats(),
);
