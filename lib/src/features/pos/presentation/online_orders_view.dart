import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../settings/data/settings_repository.dart';
import '../application/cart_controller.dart';
import '../application/online_order_alert_controller.dart';
import '../data/online_orders_repository.dart';
import '../data/pos_repository.dart';
import 'fulfillment_picker.dart';
import 'kitchen_not_ready_dialog.dart';
import 'receipt_document.dart';

/// Which face of the POS register is showing.
enum PosView { register, onlineOrders }

// Not autoDispose: the global alarm banner sets this to `onlineOrders` before
// navigating to the POS screen, so the value must survive until POS builds.
final posViewProvider = StateProvider<PosView>((ref) => PosView.register);

/// Segmented toggle pinned at the top of the register: Register ⇄ Online Orders.
/// The Online Orders side carries a live badge with the open-order count.
class PosViewToggle extends ConsumerWidget {
  const PosViewToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(posViewProvider);
    final count = ref.watch(openOnlineOrdersCountProvider);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: const BoxDecoration(
        color: AppColors.cream50,
        border: Border(bottom: BorderSide(color: AppColors.cream200)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _Segment(
              label: 'Register',
              icon: Icons.point_of_sale_rounded,
              active: view == PosView.register,
              onTap: () =>
                  ref.read(posViewProvider.notifier).state = PosView.register,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Segment(
              label: 'Online Orders',
              icon: Icons.storefront_rounded,
              active: view == PosView.onlineOrders,
              badge: count,
              onTap: () => ref.read(posViewProvider.notifier).state =
                  PosView.onlineOrders,
            ),
          ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.badge = 0,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : AppColors.charcoal700;
    return Material(
      color: active ? AppColors.brand700 : Colors.white,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? AppColors.brand700 : AppColors.cream300,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(color: fg, fontWeight: FontWeight.w700),
              ),
              if (badge > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: active ? Colors.white24 : AppColors.brand50,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$badge',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: active ? Colors.white : AppColors.brand700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The Online Orders tab: a polling list of open public orders the cashier
/// settles (and, when the kitchen is off, fulfils) from the register.
///
/// While this view is on screen it counts as "attending" the queue: it stops
/// any live alarm and flags [onlineOrdersViewActiveProvider] so the poller won't
/// ring for orders the cashier is already watching.
class OnlineOrdersView extends ConsumerStatefulWidget {
  const OnlineOrdersView({super.key});

  @override
  ConsumerState<OnlineOrdersView> createState() => _OnlineOrdersViewState();
}

class _OnlineOrdersViewState extends ConsumerState<OnlineOrdersView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(onlineOrdersViewActiveProvider.notifier).state = true;
      ref.read(onlineOrderAlertControllerProvider.notifier).acknowledge();
    });
  }

  @override
  void dispose() {
    ref.read(onlineOrdersViewActiveProvider.notifier).state = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orders = ref.watch(onlineOrdersProvider);
    final kitchenOn = ref.watch(kitchenOrdersEnabledProvider);

    return AsyncValueView<List<DeliveryOrder>>(
      value: orders,
      onRetry: () => ref.invalidate(onlineOrdersProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'No online orders',
        message: 'Public orders appear here as customers place them.',
        icon: Icons.storefront_outlined,
      ),
      data: (list) => RefreshIndicator(
        onRefresh: () => ref.read(onlineOrdersProvider.notifier).refresh(),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          itemCount: list.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, i) =>
              _OnlineOrderCard(order: list[i], kitchenOn: kitchenOn),
        ),
      ),
    );
  }
}

/// Accent + chip tone for an order, driven by kitchen stage (kitchen on) or by
/// whether it still needs payment (kitchen off).
({Color accent, StatusTone tone, String label}) _statusFor(
  DeliveryOrder order,
  bool kitchenOn,
) {
  if (kitchenOn && order.kitchenStatus != null) {
    return switch (order.kitchenStatus!) {
      KitchenStatus.newOrder => (
        accent: AppColors.warning,
        tone: StatusTone.warning,
        label: 'New',
      ),
      KitchenStatus.preparing => (
        accent: AppColors.info,
        tone: StatusTone.info,
        label: 'Preparing',
      ),
      KitchenStatus.ready => (
        accent: AppColors.sage600,
        tone: StatusTone.success,
        label: 'Ready',
      ),
      KitchenStatus.served => (
        accent: AppColors.charcoal400,
        tone: StatusTone.neutral,
        label: 'Served',
      ),
    };
  }
  // Kitchen off (or no kitchen stage): tone by payment state.
  return order.isPaid
      ? (accent: AppColors.brand500, tone: StatusTone.brand, label: 'Paid')
      : (
          accent: AppColors.warning,
          tone: StatusTone.warning,
          label: 'To collect',
        );
}

String _primaryLabel(DeliveryOrder order, bool kitchenOn) {
  // Accepting hands the order to the register, where it is served exactly like a
  // walk-in sale. Gift orders (no catalog products) can't go in the cart and
  // keep the one-shot settle sheet.
  if (order.isRegisterEditable) return 'Accept & open in register';
  if (order.isPaid) return 'Mark collected';
  return kitchenOn ? 'Receive payment' : 'Settle & close';
}

/// Accept an online order into the POS register: load it as its own tab and
/// switch to the Register view.
///
/// The catalog is fetched so the cart gets real products (stock, category,
/// image) to work with; if that call fails the order still opens, priced from
/// its own stored snapshots.
Future<void> _acceptIntoRegister(
  BuildContext context,
  WidgetRef ref,
  DeliveryOrder order,
) async {
  // Captured before the await: these are container-scoped, so they stay valid
  // even if this card scrolls out of the list meanwhile.
  final cart = ref.read(cartControllerProvider.notifier);
  final view = ref.read(posViewProvider.notifier);
  final repo = ref.read(posRepositoryProvider);
  final orders = ref.read(onlineOrdersRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);

  // Tell the server the counter has taken this order on (PENDING → CONFIRMED),
  // which is what moves the customer's own tracking off "order placed" and, for
  // a WhatsApp order, tells them the shop has accepted it. Fire-and-forget on
  // purpose: accepting into the register is a local act the cashier must be able
  // to do on a flaky connection, and the settle reports the outcome regardless.
  unawaited(orders.accept(order.id).catchError((_) {}));

  List<Product> catalog = const [];
  try {
    catalog = await repo.getProducts();
  } catch (_) {
    // Degraded/offline catalog — the order's own line snapshots carry it.
  }
  cart.openOnlineOrder(order, catalog);
  view.state = PosView.register;
  // Without an open session the register shows "open a register" instead of the
  // cart — say so, rather than sending the cashier to a screen with no sign of
  // the order they just accepted (it is waiting for them there).
  final session = ref.read(currentSessionProvider).valueOrNull;
  messenger.showSnackBar(
    SnackBar(
      content: Text(session?.isOpen == true
          ? '${order.orderNumber} is on the register.'
          : 'Open the register to serve ${order.orderNumber}.'),
    ),
  );
}

/// Badge label + tone for an order's fulfillment intent. `takeAway` reads as
/// "Pickup" to match the storefront + settle-sheet vocabulary.
({String label, StatusTone tone}) _fulfillmentBadge(OrderType t) => switch (t) {
  OrderType.delivery => (label: 'Delivery', tone: StatusTone.info),
  OrderType.takeAway => (label: 'Pickup', tone: StatusTone.warning),
  OrderType.dineIn => (label: 'Dine-in', tone: StatusTone.neutral),
};

class _OnlineOrderCard extends ConsumerWidget {
  const _OnlineOrderCard({required this.order, required this.kitchenOn});

  final DeliveryOrder order;
  final bool kitchenOn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = _statusFor(order, kitchenOn);
    final summary = order.items
        .map((i) => '${i.quantity.toStringAsFixed(0)}× ${i.productName}')
        .join(', ');

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _openSheet(context),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cream200),
        ),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 5, color: s.accent),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            order.orderNumber,
                            style: AppTypography.mono(
                              size: 14,
                              weight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 8),
                          StatusChip(s.label, tone: s.tone),
                          const Spacer(),
                          MoneyText(order.total, size: 16),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (order.orderType != null) ...[
                            StatusChip(
                              _fulfillmentBadge(order.orderType!).label,
                              tone: _fulfillmentBadge(order.orderType!).tone,
                            ),
                            const SizedBox(width: 6),
                          ],
                          // The customer is waiting in a WhatsApp chat, not on
                          // our storefront, and they can only quote this code.
                          if (order.isMarketplaceOrder) ...[
                            StatusChip(
                              order.externalCode?.trim().isNotEmpty == true
                                  ? 'WhatsApp · ${order.externalCode!.trim()}'
                                  : 'WhatsApp',
                              tone: StatusTone.success,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              '${order.customer?.name ?? 'Online customer'} · '
                              '${order.items.length} item(s) · '
                              '${Formatters.smartDate(order.createdAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (summary.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.charcoal700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: order.isRegisterEditable
                              ? () => _acceptIntoRegister(context, ref, order)
                              : () => _openSheet(context),
                          icon: Icon(
                            order.isRegisterEditable
                                ? Icons.point_of_sale_rounded
                                : order.isPaid
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.payments_outlined,
                            size: 18,
                          ),
                          label: Text(_primaryLabel(order, kitchenOn)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _OnlineOrderSheet(order: order, kitchenOn: kitchenOn),
    );
  }
}

/// Settlement sheet: items + totals, an optional fulfillment selector (kitchen
/// off), and either a payment capture (unpaid) or a "mark collected" action
/// (prepaid). On success it closes the order and offers the receipt.
class _OnlineOrderSheet extends ConsumerStatefulWidget {
  const _OnlineOrderSheet({required this.order, required this.kitchenOn});

  final DeliveryOrder order;
  final bool kitchenOn;

  @override
  ConsumerState<_OnlineOrderSheet> createState() => _OnlineOrderSheetState();
}

class _OnlineOrderSheetState extends ConsumerState<_OnlineOrderSheet> {
  // Pre-select what the customer actually chose; the cashier can still override.
  late OrderType _fulfillment = widget.order.orderType ?? OrderType.dineIn;
  String? _tableId;

  /// How the money actually arrived. The customer only chose "pay on collection" — they
  /// never said WHETHER it would be cash, momo or card — so this opens on the shop's
  /// configured default rather than always Cash. (`posDefaultPayment` was editable in
  /// Settings and read by nothing until now.)
  late PaymentMethod _method =
      ref.read(storeSettingsProvider).valueOrNull?.posDefaultPayment ??
          PaymentMethod.cash;
  late final TextEditingController _tendered = TextEditingController(
    text: widget.order.total.toStringAsFixed(2),
  );
  bool _submitting = false;
  String? _error;

  DeliveryOrder get order => widget.order;
  bool get kitchenOn => widget.kitchenOn;

  @override
  void dispose() {
    _tendered.dispose();
    super.dispose();
  }

  double get _amountPaid =>
      Formatters.parseMoney(_tendered.text) ?? order.total;
  double get _change =>
      _method == PaymentMethod.cash ? (_amountPaid - order.total) : 0;

  Future<void> _submit() async {
    if (!order.isPaid &&
        _method == PaymentMethod.cash &&
        _amountPaid < order.total) {
      setState(() => _error = 'Amount tendered is less than the total.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    final repo = ref.read(onlineOrdersRepositoryProvider);

    // Both closes take the same KITCHEN_NOT_READY acknowledgement, so the retry
    // re-issues the identical call with the cashier's answer attached.
    Future<Sale?> close({required bool closeUnfinishedKitchen}) async {
      if (order.isPaid) {
        await repo.complete(order.id,
            closeUnfinishedKitchen: closeUnfinishedKitchen);
        return null;
      }
      return repo.settle(
        order.id,
        paymentMethod: _method,
        amountPaid: _method == PaymentMethod.cash ? _amountPaid : order.total,
        // Always record the fulfillment on the sale. When the kitchen display
        // is on the selector is hidden, but `_fulfillment` is pre-filled from
        // the order's type, so the sale still reflects what the customer chose
        // instead of silently defaulting to Dine-in.
        orderType: _fulfillment,
        tableId:
            (!kitchenOn && _fulfillment == OrderType.dineIn) ? _tableId : null,
        closeUnfinishedKitchen: closeUnfinishedKitchen,
      );
    }

    try {
      Sale? sale;
      try {
        sale = await close(closeUnfinishedKitchen: false);
      } on ApiException catch (e) {
        // Refused before anything was written or charged: the kitchen still has
        // this ticket. Ask, then honour the answer.
        if (!isKitchenNotReady(e) || !mounted) rethrow;
        final ok = await confirmCloseUnfinishedKitchen(
          context,
          message: e.message,
          orderNumber: order.orderNumber,
        );
        if (!ok) return; // `finally` clears _submitting
        sale = await close(closeUnfinishedKitchen: true);
      }
      _onClosed(sale: sale);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _onClosed({Sale? sale}) {
    // Drop the order from the list + refresh register state.
    ref.read(onlineOrdersProvider.notifier).refresh();
    ref.invalidate(currentSessionProvider);
    ref.invalidate(posProductsProvider);
    if (!mounted) return;
    Navigator.pop(context);
    if (sale != null) {
      final settings =
          ref.read(storeSettingsProvider).valueOrNull ??
          StoreSettings.fromJson(const {});
      showDialog<void>(
        context: context,
        builder: (_) => _SettleSuccessDialog(sale: sale, settings: settings),
      );
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${order.orderNumber} closed.')));
    }
  }

  /// Soft-remove an unpaid order the customer walked away from. The server
  /// cancels it (keeping a record); this drops it off the list and offers an
  /// inline Undo — nothing is destroyed, mirroring the customer trash's Undo.
  Future<void> _dismiss() async {
    // Capture everything that must outlive the sheet BEFORE popping / awaiting:
    // the Undo fires after this sheet is gone, so its callback can't touch `ref`.
    final repo = ref.read(onlineOrdersRepositoryProvider);
    final notifier = ref.read(onlineOrdersProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await repo.dismiss(order.id);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = e.message;
        });
      }
      return;
    }

    notifier.refresh(); // drop the card immediately
    navigator.pop();
    messenger.showSnackBar(
      SnackBar(
        content: Text('${order.orderNumber} removed.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            // Best-effort: the order may no longer be restorable (409), or the
            // cashier may have navigated away from POS, disposing the notifier.
            // Neither is actionable — swallow and move on.
            try {
              await repo.restore(order.id);
              notifier.refresh();
            } catch (_) {}
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Everything below the totals — fulfillment, payment capture — belongs to
    // the legacy one-shot settle path, which now only serves gift orders. A
    // normal order is accepted into the register and paid for there.
    final registerFlow = order.isRegisterEditable;
    final showFulfillment = !registerFlow && !kitchenOn && !order.isPaid;
    final showMethod =
        ref.watch(storeSettingsProvider).valueOrNull?.posShowPaymentMethod ?? true;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 12,
          bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        ),
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.cream300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  order.orderNumber,
                  style: AppTypography.display(size: 22),
                ),
              ),
              if (order.orderType != null) ...[
                StatusChip(
                  _fulfillmentBadge(order.orderType!).label,
                  tone: _fulfillmentBadge(order.orderType!).tone,
                ),
                const SizedBox(width: 6),
              ],
              StatusChip(
                order.isPaid ? 'Paid online' : 'Unpaid',
                tone: order.isPaid ? StatusTone.success : StatusTone.warning,
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Everything the customer entered at checkout — name, phone (tap to
          // call), delivery address + zone, and any note. Cashiers and drivers
          // need these to fulfil the order, so they sit right under the header.
          _CustomerInfoCard(order: order),
          const Divider(height: 28),
          for (final item in order.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Text(
                    '${item.quantity.toStringAsFixed(0)}× ',
                    style: AppTypography.mono(size: 14),
                  ),
                  Expanded(child: Text(item.productName)),
                  MoneyText(item.total, size: 13, weight: FontWeight.w500),
                ],
              ),
            ),
          const Divider(height: 28),
          _totalRow('Subtotal', order.subtotal),
          if (order.tax > 0) _totalRow('Tax', order.tax),
          if (order.deliveryFee > 0)
            _totalRow('Delivery fee', order.deliveryFee),
          _totalRow('Total', order.total, bold: true),

          if (showFulfillment) ...[
            const SizedBox(height: 20),
            Text('Fulfillment', style: AppTypography.display(size: 16)),
            const SizedBox(height: 8),
            FulfillmentPicker(
              value: _fulfillment,
              onChanged: (v) => setState(() => _fulfillment = v),
            ),
            if (_fulfillment == OrderType.dineIn) ...[
              const SizedBox(height: 12),
              TablePicker(
                selectedId: _tableId,
                onChanged: (id) => setState(() => _tableId = id),
              ),
            ],
          ],

          if (registerFlow) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.brand50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.point_of_sale_rounded,
                      size: 18, color: AppColors.brand700),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      order.isPaid
                          ? 'Accepting opens it on the register — adjust the '
                              'order if the customer changes it, then close it '
                              'out. What they paid online is already credited.'
                          : 'Accepting opens it on the register — adjust the '
                              'order if the customer changes it, then take '
                              'payment exactly like a walk-in sale.',
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.brand700),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (!order.isPaid) ...[
            // Same rule as the register: a shop that only takes one kind of money can
            // hide the picker, and the sale records their default.
            if (showMethod) ...[
              const SizedBox(height: 20),
              Text('Payment', style: AppTypography.display(size: 16)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final m in PaymentMethod.values)
                    ChoiceChip(
                      label: Text(m.label),
                      selected: _method == m,
                      onSelected: (_) => setState(() => _method = m),
                    ),
                ],
              ),
            ],
            if (_method == PaymentMethod.cash) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _tendered,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Amount tendered',
                  prefixText: '₵ ',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Change',
                    style: TextStyle(color: AppColors.charcoal600),
                  ),
                  Text(
                    Formatters.money(_change < 0 ? 0 : _change),
                    style: AppTypography.mono(
                      size: 18,
                      weight: FontWeight.w700,
                      color: AppColors.sage600,
                    ),
                  ),
                ],
              ),
            ],
          ] else ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.sage100,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.verified_rounded,
                    size: 18,
                    color: AppColors.sage600,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Already paid online — just hand it over and close.',
                      style: TextStyle(fontSize: 13, color: AppColors.sage600),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
          ],
          const SizedBox(height: 20),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              onPressed: _submitting
                  ? null
                  : registerFlow
                      ? () {
                          Navigator.pop(context);
                          _acceptIntoRegister(context, ref, order);
                        }
                      : _submit,
              icon: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      registerFlow
                          ? Icons.point_of_sale_rounded
                          : order.isPaid
                              ? Icons.check_circle_outline_rounded
                              : Icons.payments_outlined,
                      size: 18,
                    ),
              label: Text(
                registerFlow
                    ? 'Accept & open in register'
                    : order.isPaid
                        ? 'Mark collected & close'
                        : 'Receive payment & close · ${Formatters.money(order.total)}',
              ),
            ),
          ),
          // Escape hatch for an unpaid order the customer no longer wants: soft-
          // remove it so it stops clogging the list. Paid orders are excluded —
          // those need a refund, which the server enforces too. Undo is offered.
          if (!order.isPaid) ...[
            const SizedBox(height: 6),
            Center(
              child: TextButton.icon(
                onPressed: _submitting ? null : _dismiss,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Remove — customer no longer wants it'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.charcoal500,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _totalRow(String label, double amount, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
        MoneyText(amount, size: bold ? 16 : 13),
      ],
    ),
  );
}

/// The contact + delivery details a customer entered at checkout, surfaced on
/// the settle sheet so staff can actually reach and deliver to them.
///
/// Only rows with data show: an unnamed order falls back to "Online customer",
/// the phone row (with a tap-to-call button) appears when a number is on file,
/// the address block only for orders that carry one (delivery), and the note
/// only when the customer left one. Phone and address are [SelectableText] so
/// they can be copied on a desktop POS as well as long-pressed on mobile.
class _CustomerInfoCard extends StatelessWidget {
  const _CustomerInfoCard({required this.order});

  final DeliveryOrder order;

  @override
  Widget build(BuildContext context) {
    final name = (order.customer?.name.trim().isNotEmpty ?? false)
        ? order.customer!.name.trim()
        : 'Online customer';
    final phone = order.customer?.phone?.trim() ?? '';
    // The storefront only captures an address for delivery, so a non-empty
    // value is exactly "this is a delivery" — safe even on legacy payloads
    // where orderType is null.
    final address = order.deliveryAddress.trim();
    final zone = order.zoneName?.trim() ?? '';
    final notes = order.customerNotes?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cream300),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _row(
                icon: Icons.person_outline_rounded,
                content: Text(
                  name,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal800,
                  ),
                ),
              ),
              // A legacy marketplace order carries an `asetena:prof_…` sentinel
              // instead of a number. Showing it with a Call button gave the
              // cashier a button that dialled its leftover digits, so the whole
              // row is withheld unless the number is real.
              if (phone.isNotEmpty && order.hasDialableCustomerPhone) ...[
                const SizedBox(height: 10),
                _row(
                  icon: Icons.phone_outlined,
                  content: SelectableText(
                    phone,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal800,
                    ),
                  ),
                  trailing: _CallButton(phone: phone),
                ),
              ] else if (order.isMarketplaceOrder) ...[
                const SizedBox(height: 10),
                _row(
                  icon: Icons.phone_disabled_outlined,
                  content: const Text(
                    'No phone number — placed before WhatsApp orders carried one.',
                    style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                ),
              ],
              if (address.isNotEmpty) ...[
                const SizedBox(height: 10),
                _row(
                  icon: Icons.location_on_outlined,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        address,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          color: AppColors.charcoal800,
                        ),
                      ),
                      if (zone.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Zone · $zone',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: AppColors.warning.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.sticky_note_2_outlined,
                  size: 18,
                  color: AppColors.warning,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Customer note',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                          color: AppColors.charcoal500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        notes,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.3,
                          color: AppColors.charcoal800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _row({
    required IconData icon,
    required Widget content,
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 18, color: AppColors.charcoal400),
        ),
        const SizedBox(width: 10),
        Expanded(child: content),
        if (trailing != null) ...[const SizedBox(width: 8), trailing],
      ],
    );
  }
}

/// Compact "Call" affordance next to a customer's phone number. Opens the OS
/// dialer via a `tel:` link; best-effort, since a desktop POS may have no
/// handler — the number stays visible and selectable regardless.
class _CallButton extends StatelessWidget {
  const _CallButton({required this.phone});

  final String phone;

  Future<void> _call() async {
    final digits = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.isEmpty) return;
    try {
      await launchUrl(
        Uri(scheme: 'tel', path: digits),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // No dialer available — nothing to do; the number is shown above.
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _call,
      icon: const Icon(Icons.call_rounded, size: 16),
      label: const Text('Call'),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.brand700,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

/// Lightweight success dialog after settling an online order: confirms the
/// receipt number and offers to print (reusing the POS print path).
class _SettleSuccessDialog extends StatefulWidget {
  const _SettleSuccessDialog({required this.sale, required this.settings});
  final Sale sale;
  final StoreSettings settings;

  @override
  State<_SettleSuccessDialog> createState() => _SettleSuccessDialogState();
}

class _SettleSuccessDialogState extends State<_SettleSuccessDialog> {
  bool _printing = false;

  Future<void> _print() async {
    setState(() => _printing = true);
    try {
      await printEnabledReceipts(widget.sale, widget.settings);
    } catch (_) {
      // Best-effort; the order is already settled regardless of printing.
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sale = widget.sale;
    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
              color: AppColors.sage100,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              color: AppColors.sage600,
              size: 36,
            ),
          ),
          const SizedBox(height: 16),
          Text('Order closed', style: AppTypography.display(size: 22)),
          const SizedBox(height: 4),
          Text(
            sale.receiptNumber,
            style: AppTypography.mono(size: 13, color: AppColors.charcoal500),
          ),
          if (sale.change > 0) ...[
            const SizedBox(height: 16),
            const Text(
              'Change due',
              style: TextStyle(color: AppColors.charcoal600),
            ),
            MoneyText(sale.change, size: 24, color: AppColors.sage600),
          ],
          if (widget.settings.posPrintReceipt) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _printing ? null : _print,
                icon: _printing
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.print_rounded),
                label: const Text('Print receipt'),
              ),
            ),
          ],
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
