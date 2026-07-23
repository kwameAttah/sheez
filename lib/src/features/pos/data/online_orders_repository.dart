import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/sale.dart';
import '../../settings/data/settings_repository.dart';
import '../application/online_order_alert_controller.dart';
import '../application/online_order_sounds.dart';

/// Public/online orders the cashier handles from the POS "Online Orders" tab.
///
/// Backed by `/pos/online-orders` (open orders), `/settle` (take payment +
/// convert to a sale) and `/complete` (close an already-paid order). All three
/// are gated by `pos.access` so cashiers can use them without delivery perms.
class OnlineOrdersRepository {
  OnlineOrdersRepository(this._api);
  final ApiClient _api;

  Future<List<DeliveryOrder>> listOpen() => _api.get<List<DeliveryOrder>>(
        '/pos/online-orders',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(DeliveryOrder.fromJson)
            .toList(),
      );

  /// Take payment for an unpaid online order and convert it into a sale. The
  /// server copies the order's line items verbatim, decrements stock once, and
  /// closes the source order. Returns the created [Sale] (for the receipt).
  Future<Sale> settle(
    String id, {
    required PaymentMethod paymentMethod,
    required double amountPaid,
    OrderType? orderType,
    String? tableId,
  }) =>
      _api.post<Sale>(
        '/pos/online-orders/$id/settle',
        body: {
          'paymentMethod': paymentMethod.wire,
          'amountPaid': amountPaid,
          if (orderType != null) 'orderType': orderType.wire,
          if (tableId != null) 'tableId': tableId,
        },
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );

  /// Close an already-paid (prepaid) online order without taking payment.
  Future<void> complete(String id) => _api.post<void>(
        '/pos/online-orders/$id/complete',
        parse: (_) {},
      );

  /// Soft-remove an unpaid online order the customer no longer wants: the server
  /// cancels it, dropping it off this list (and the KDS) while keeping a record.
  /// Paid orders are refused server-side — those need the cancel-and-refund flow.
  Future<void> dismiss(String id) => _api.post<void>(
        '/pos/online-orders/$id/dismiss',
        parse: (_) {},
      );

  /// Undo a [dismiss] — put the order back on the cashier's list.
  Future<void> restore(String id) => _api.post<void>(
        '/pos/online-orders/$id/restore',
        parse: (_) {},
      );
}

final onlineOrdersRepositoryProvider = Provider<OnlineOrdersRepository>(
  (ref) => OnlineOrdersRepository(ref.watch(apiClientProvider)),
);

/// Loads open online orders and keeps the list fresh by polling every 12s.
///
/// Like the KDS board, polling assigns a new `AsyncData` directly (never
/// `AsyncLoading`) so the list doesn't flash a skeleton on each refresh. When a
/// previously-unseen order appears it triggers the audible alert via
/// [OnlineOrderAlertController] — but only when the `posOnlineOrderSound` store
/// setting is on.
class OnlineOrdersNotifier
    extends AutoDisposeAsyncNotifier<List<DeliveryOrder>> {
  static const _pollInterval = Duration(seconds: 12);

  final Set<String> _seenIds = {};
  Timer? _timer;

  @override
  Future<List<DeliveryOrder>> build() async {
    _timer = Timer.periodic(_pollInterval, (_) => _poll());
    ref.onDispose(() => _timer?.cancel());

    final orders = await ref.read(onlineOrdersRepositoryProvider).listOpen();
    // Seed seen IDs so orders already open at first load don't alarm.
    _seenIds
      ..clear()
      ..addAll(orders.map((o) => o.id));
    return orders;
  }

  /// Awaitable refresh (pull-to-refresh / after settling an order).
  Future<void> refresh() => _poll();

  Future<void> _poll() async {
    final List<DeliveryOrder> fresh;
    try {
      fresh = await ref.read(onlineOrdersRepositoryProvider).listOpen();
    } catch (_) {
      // Keep the current list on a transient fetch failure.
      return;
    }

    final hasNewArrivals = fresh.any((o) => !_seenIds.contains(o.id));

    _seenIds
      ..clear()
      ..addAll(fresh.map((o) => o.id));

    state = AsyncData(fresh);

    final settings = ref.read(storeSettingsProvider).valueOrNull;
    final soundOn = settings?.posOnlineOrderSound ?? true;
    // Don't ring while the cashier is already looking at the Online Orders list.
    final viewActive = ref.read(onlineOrdersViewActiveProvider);
    if (hasNewArrivals && soundOn && !viewActive) {
      final asset = soundForKey(settings?.posOnlineOrderSoundName).asset;
      await ref
          .read(onlineOrderAlertControllerProvider.notifier)
          .onNewOrders(asset);
    }
  }
}

/// True while the POS Online Orders list is on screen. The poller reads this to
/// suppress the alarm for orders the cashier is already watching; the view also
/// stops any live ring when it appears. See `OnlineOrdersView`.
final onlineOrdersViewActiveProvider = StateProvider<bool>((ref) => false);

final onlineOrdersProvider = AsyncNotifierProvider.autoDispose<
    OnlineOrdersNotifier, List<DeliveryOrder>>(OnlineOrdersNotifier.new);

/// Count of open online orders, for the POS tab badge. 0 while loading/error.
final openOnlineOrdersCountProvider = Provider.autoDispose<int>((ref) {
  return ref.watch(onlineOrdersProvider).valueOrNull?.length ?? 0;
});
