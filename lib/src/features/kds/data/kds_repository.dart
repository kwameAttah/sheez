import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';
import '../../pos/application/online_order_sounds.dart';
import '../../settings/data/settings_repository.dart';
import '../application/kds_alert_controller.dart';

/// Port of `../client/src/api/kds.ts`.
class KdsRepository {
  KdsRepository(this._api);
  final ApiClient _api;

  /// Active board (no [date]) returns today's unfinished tickets. Passing a
  /// [date] switches the backend to history mode for that calendar day.
  Future<List<KdsOrder>> orders({KitchenStatus? status, DateTime? date}) =>
      _api.get<List<KdsOrder>>(
        '/kds/orders',
        query: {
          if (status != null) 'status': status.wire,
          if (date != null) 'date': _ymd(date),
        },
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KdsOrder.fromJson)
            .toList(),
      );

  Future<KdsStats> stats() => _api.get<KdsStats>('/kds/stats',
      parse: (d) => KdsStats.fromJson(d as Map<String, dynamic>));

  /// Pre-orders whose delivery day is [date], shaped as kitchen tickets — the
  /// Scheduled view. Includes ones not yet fired to the kitchen.
  Future<List<KdsOrder>> scheduled(DateTime date) => _api.get<List<KdsOrder>>(
        '/kds/scheduled',
        query: {'date': _ymd(date)},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KdsOrder.fromJson)
            .toList(),
      );

  /// Per-day pre-order counts for [month]'s calendar (keyed 'YYYY-MM-DD').
  Future<Map<String, int>> scheduledCalendar(DateTime month) =>
      _api.get<Map<String, int>>(
        '/kds/scheduled/calendar',
        query: {'month': _ym(month)},
        parse: (d) {
          final days = ((d as Map<String, dynamic>)['days'] as List? ?? const [])
              .whereType<Map<String, dynamic>>();
          return {
            for (final day in days)
              (day['date'] ?? '').toString(): (day['count'] as num?)?.toInt() ?? 0,
          };
        },
      );

  /// [source] ('online' for pre-orders/delivery) lets the server skip the POS
  /// lookup and hit the delivery branch directly; omit it for POS tickets (the
  /// server falls back to the online branch when no sale matches the id).
  Future<KdsOrder> setStatus(String id, KitchenStatus status, {String? source}) =>
      _api.patch<KdsOrder>(
          '/kds/orders/$id/status${source != null ? '?source=$source' : ''}',
          body: {'status': status.wire},
          parse: (d) => KdsOrder.fromJson(d as Map<String, dynamic>));

  /// Clear a single ticket off the board (stamps it SERVED + cleared marker on
  /// the server). It stays visible in History.
  Future<KdsOrder> clearOrder(String id, {String? source}) =>
      _api.post<KdsOrder>(
        '/kds/orders/$id/clear',
        body: {if (source != null) 'source': source},
        parse: (d) => KdsOrder.fromJson(d as Map<String, dynamic>),
      );

  /// Bulk clear the board. [scope] is `olderThanToday` or `allActive`. Returns
  /// the number of tickets cleared.
  Future<int> bulkClear(String scope) => _api.post<int>(
        '/kds/clear',
        body: {'scope': scope},
        parse: (d) =>
            ((d as Map<String, dynamic>)['cleared'] as num?)?.toInt() ?? 0,
      );
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _ym(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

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
      // Ring the admin-selected alert tone. The sound choice + master on/off are
      // shared with the POS online-order alarm (`posOnlineOrderSound*` settings);
      // the KDS sound-arm button still gates whether it actually plays.
      final settings = ref.read(storeSettingsProvider).valueOrNull;
      if (settings?.posOnlineOrderSound ?? true) {
        final asset = soundForKey(settings?.posOnlineOrderSoundName).asset;
        await ref.read(kdsAlertControllerProvider.notifier).onNewOrders(asset);
      }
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

/// Selected day for the History tab (defaults to today, normalized to midnight
/// so the [kdsHistoryProvider] family key stays stable across rebuilds).
final kdsHistoryDateProvider = StateProvider.autoDispose<DateTime>((ref) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
});

/// Loads kitchen tickets for a given day (all statuses) for the History view.
/// A plain [FutureProvider] — no polling and no new-order alarm — so browsing
/// history never feeds the live board's alarm logic.
final kdsHistoryProvider =
    FutureProvider.autoDispose.family<List<KdsOrder>, DateTime>(
  (ref, day) => ref.watch(kdsRepositoryProvider).orders(date: day),
);

// ==================== Scheduled (pre-orders) view ====================

/// Which board the Kitchen Display is showing: the live queue or the
/// day-navigated pre-order (Scheduled) view.
enum KdsBoardMode { live, scheduled }

final kdsBoardModeProvider =
    StateProvider.autoDispose<KdsBoardMode>((ref) => KdsBoardMode.live);

/// Selected delivery day in the Scheduled view (defaults to today, normalized to
/// midnight so the family key stays stable across rebuilds).
final kdsScheduledDateProvider = StateProvider.autoDispose<DateTime>((ref) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
});

/// Month visible in the Scheduled calendar popover (first-of-month, normalized).
final kdsScheduledMonthProvider = StateProvider.autoDispose<DateTime>((ref) {
  final n = DateTime.now();
  return DateTime(n.year, n.month);
});

/// The selected day's pre-orders (all statuses), for the Scheduled tickets +
/// prep-sheet views. Plain FutureProvider — no alarm; the live board owns the
/// sound for auto-fired pre-orders.
final kdsScheduledDayProvider =
    FutureProvider.autoDispose.family<List<KdsOrder>, DateTime>(
  (ref, day) => ref.watch(kdsRepositoryProvider).scheduled(day),
);

/// Per-day pre-order counts for a month (keyed 'YYYY-MM-DD') — calendar badges.
final kdsScheduledCalendarProvider =
    FutureProvider.autoDispose.family<Map<String, int>, DateTime>(
  (ref, month) => ref.watch(kdsRepositoryProvider).scheduledCalendar(month),
);
