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
import 'pos_repository.dart';

/// One line of a cashier-edited online order. Quantity only — the server owns
/// pricing (see [OnlineOrdersRepository.settle]).
class SettleItemInput {
  const SettleItemInput({required this.productId, required this.quantity});
  final String productId;
  final int quantity;

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'quantity': quantity,
      };
}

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

  /// Take payment for an online order and convert it into a sale. The server
  /// decrements stock once, links the sale to the order (so revenue is counted
  /// once) and closes it. Returns the created [Sale] (for the receipt).
  ///
  /// [items] is the cashier's EDITED line-up, sent only when the register cart
  /// no longer matches what the customer ordered. Omitting it settles the order
  /// verbatim from its own stored snapshots — exact quoted totals, no re-pricing.
  /// The server prices any edited line itself (quoted price for a product that
  /// was on the order, live catalog price for one added at the counter), so no
  /// price ever travels from this client.
  ///
  /// For a prepaid order the server credits what was already paid, and
  /// [paymentMethod]/[amountPaid]/[payments] cover only the BALANCE — all of
  /// which may be omitted when nothing is left to collect.
  ///
  /// [closeUnfinishedKitchen] answers the server's `KITCHEN_NOT_READY` refusal:
  /// closing an order force-clears its kitchen ticket, so the server declines
  /// while the ticket is still New/Preparing until a human says to go ahead. Send
  /// it ONLY after the cashier has confirmed — never as a default.
  Future<Sale> settle(
    String id, {
    PaymentMethod? paymentMethod,
    double? amountPaid,
    List<SalePaymentInput>? payments,
    List<SettleItemInput>? items,
    OrderType? orderType,
    String? tableId,
    bool closeUnfinishedKitchen = false,
  }) =>
      _api.post<Sale>(
        '/pos/online-orders/$id/settle',
        body: {
          if (paymentMethod != null) 'paymentMethod': paymentMethod.wire,
          if (amountPaid != null) 'amountPaid': amountPaid,
          if (payments != null && payments.isNotEmpty)
            'payments': [for (final p in payments) p.toJson()],
          if (items != null) 'items': [for (final i in items) i.toJson()],
          if (orderType != null) 'orderType': orderType.wire,
          if (tableId != null) 'tableId': tableId,
          if (closeUnfinishedKitchen) 'closeUnfinishedKitchen': true,
        },
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );

  /// Tell the server the counter has taken this order on (PENDING → CONFIRMED).
  ///
  /// Nothing is charged and nothing is closed; this only stops the order looking
  /// unattended to the customer watching it — on the storefront's tracking page,
  /// or in the WhatsApp chat a marketplace order came from. Idempotent, so a
  /// re-opened tab costs nothing.
  Future<void> accept(String id) => _api.post<void>(
        '/pos/online-orders/$id/accept',
        parse: (_) {},
      );

  /// Close an already-paid (prepaid) online order without taking payment.
  ///
  /// Prepaid still has to be cooked, so this carries the same
  /// [closeUnfinishedKitchen] acknowledgement as [settle].
  Future<void> complete(String id, {bool closeUnfinishedKitchen = false}) =>
      _api.post<void>(
        '/pos/online-orders/$id/complete',
        body: {
          if (closeUnfinishedKitchen) 'closeUnfinishedKitchen': true,
        },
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
