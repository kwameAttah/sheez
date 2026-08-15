import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../coupons/data/coupons_repository.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../offline/application/sync_controller.dart';
import '../../sales/data/sales_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/cart_controller.dart';
import '../data/online_orders_repository.dart';
import '../data/pos_repository.dart';
import 'fulfillment_picker.dart';
import 'kitchen_not_ready_dialog.dart';
import 'receipt_document.dart';

/// One editable line of a split payment (method + amount field).
class _SplitLine {
  _SplitLine(this.method, [String text = ''])
      : controller = TextEditingController(text: text);
  PaymentMethod method;
  final TextEditingController controller;
  double get amount => Formatters.parseMoney(controller.text) ?? 0;
}

/// Payment capture: choose a method, (for cash) enter tender to compute change,
/// or split across methods, then create the sale via `/pos/sales`.
///
/// The same sheet closes an ONLINE order the cashier accepted into the register
/// ([onlineOrder]): identical payment capture, but it settles the source order
/// (`/pos/online-orders/:id/settle`) instead of creating a standalone sale — the
/// only path that links the sale to the order, so revenue is counted once and
/// stock moves once.
class CheckoutSheet extends ConsumerStatefulWidget {
  const CheckoutSheet({
    super.key,
    required this.total,
    this.onlineOrder,
    this.alreadyPaid = 0,
  });

  /// Full total of the sale (goods + the order's tax/delivery fee for an online
  /// order; the plain cart subtotal for a walk-in).
  final double total;

  /// The online order being settled, when this tab came from one.
  final DeliveryOrder? onlineOrder;

  /// Already collected online — credited against [total], so the cashier only
  /// takes the balance.
  final double alreadyPaid;

  @override
  ConsumerState<CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends ConsumerState<CheckoutSheet> {
  /// Seeded from the tenant's `posDefaultPayment` in initState — see the note there.
  late PaymentMethod _method;
  final _tendered = TextEditingController();
  final _custName = TextEditingController();
  final _custPhone = TextEditingController();
  final _couponCode = TextEditingController();
  bool _submitting = false;
  bool _validatingCoupon = false;
  String? _error;
  Map<String, dynamic>? _appliedCoupon;
  String? _couponError;

  // Online-order settlement: how it leaves the counter. Pre-filled with what the
  // customer chose, and only editable when the kitchen display is off (with a
  // KDS in the loop the order's own type stands).
  late OrderType _fulfillment;
  String? _tableId;

  // Split payment across multiple methods.
  bool _splitMode = false;
  final List<_SplitLine> _split = [];

  DeliveryOrder? get _order => widget.onlineOrder;
  bool get _isOnlineOrder => _order != null;

  /// What the cashier collects now: the total less anything already paid online.
  double get _amountDue {
    final due = widget.total - widget.alreadyPaid;
    return due < 0 ? 0 : due;
  }

  /// Prepaid order, nothing left to collect — there is no payment to capture, so
  /// the sheet is just a confirmation.
  bool get _nothingToCollect => _isOnlineOrder && _amountDue < 0.005;

  @override
  void initState() {
    super.initState();
    // Open on the method most of this shop's money actually comes in as.
    //
    // `posDefaultPayment` has been editable in Settings, saved to Firestore and seeded
    // onto every new tenant for a long time — and read by nobody. The sheet hardcoded
    // Cash, so an admin could set "Default payment: Mobile Money", get a success toast,
    // and watch the POS open on Cash forever. Read it here, once, at open.
    _method = ref.read(storeSettingsProvider).valueOrNull?.posDefaultPayment ??
        PaymentMethod.cash;
    _tendered.text = _amountDue.toStringAsFixed(2);
    _fulfillment = _order?.orderType ?? OrderType.dineIn;
    // Online orders already know who the customer is — carry the number through
    // so the SMS receipt on the success dialog is one tap.
    _custPhone.text = _order?.customer?.phone?.trim() ?? '';
  }

  @override
  void dispose() {
    _tendered.dispose();
    _custName.dispose();
    _custPhone.dispose();
    _couponCode.dispose();
    for (final l in _split) {
      l.controller.dispose();
    }
    super.dispose();
  }

  double get _amountPaid =>
      Formatters.parseMoney(_tendered.text) ?? _amountDue;
  double get _change =>
      _method == PaymentMethod.cash ? (_amountPaid - _amountDue) : 0;

  // ---- split payment ----
  double get _splitPaid => _split.fold(0.0, (s, l) => s + l.amount);
  double get _splitRemaining => _amountDue - _splitPaid;
  bool get _splitBalanced => _splitRemaining.abs() < 0.005;

  PaymentMethod get _secondMethod => PaymentMethod.values
      .firstWhere((m) => m != PaymentMethod.cash, orElse: () => PaymentMethod.cash);

  void _setSplit(bool on) => setState(() {
        _splitMode = on;
        _error = null;
        if (on && _split.isEmpty) {
          _split
            ..add(_SplitLine(PaymentMethod.cash))
            ..add(_SplitLine(_secondMethod));
        }
      });

  void _addLine() => setState(() {
        final used = _split.map((l) => l.method).toSet();
        final next = PaymentMethod.values
            .firstWhere((m) => !used.contains(m), orElse: () => PaymentMethod.cash);
        final line = _SplitLine(next);
        final rem = _splitRemaining;
        if (rem > 0) line.controller.text = rem.toStringAsFixed(2);
        _split.add(line);
      });

  void _removeLine(int i) => setState(() {
        _split[i].controller.dispose();
        _split.removeAt(i);
      });

  void _fillRemaining(int i) {
    var others = 0.0;
    for (var j = 0; j < _split.length; j++) {
      if (j != i) others += _split[j].amount;
    }
    final rem = _amountDue - others;
    setState(() =>
        _split[i].controller.text = (rem > 0 ? rem : 0).toStringAsFixed(2));
  }

  List<Widget> _splitSection() => [
        const Text('Split across methods',
            style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        for (var i = 0; i < _split.length; i++) _splitLineRow(i),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed:
                _split.length >= PaymentMethod.values.length ? null : _addLine,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add payment method'),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Remaining',
                style: TextStyle(color: AppColors.charcoal600)),
            Text(
              Formatters.money(_splitRemaining),
              style: AppTypography.mono(
                size: 18,
                weight: FontWeight.w700,
                color: _splitBalanced
                    ? AppColors.sage600
                    : (_splitRemaining < 0
                        ? AppColors.danger
                        : AppColors.charcoal700),
              ),
            ),
          ],
        ),
      ];

  Widget _splitLineRow(int i) {
    final line = _split[i];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: DropdownButton<PaymentMethod>(
              value: line.method,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              items: [
                for (final m in PaymentMethod.values)
                  DropdownMenuItem(value: m, child: Text(m.label)),
              ],
              onChanged: (m) => setState(() => line.method = m ?? line.method),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: TextField(
              controller: line.controller,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                prefixText: '₵ ',
                hintText: '0.00',
                suffixIcon: IconButton(
                  tooltip: 'Pay remaining',
                  icon: const Icon(Icons.south_east, size: 16),
                  onPressed: () => _fillRemaining(i),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.close, size: 18),
            color: AppColors.charcoal400,
            onPressed: _split.length > 1 ? () => _removeLine(i) : null,
          ),
        ],
      ),
    );
  }

  Future<void> _validateCoupon() async {
    final code = _couponCode.text.trim();
    if (code.isEmpty) return;

    setState(() {
      _validatingCoupon = true;
      _couponError = null;
    });

    try {
      final cart = ref.read(cartControllerProvider);
      final coupon = await ref.read(couponsRepositoryProvider).validateCoupon(
            code: code,
            cartSubtotal: cart.subtotal,
            cartItemCount: cart.lines.length,
            cartProductIds: cart.lines.map((l) => l.product.id).toList(),
            cartCategoryIds: cart.lines
                .map((l) => l.product.categoryId)
                .where((id) => id != null)
                .cast<String>()
                .toList(),
            cartItems: [
              for (final l in cart.lines)
                {
                  'productId': l.product.id,
                  'categoryId': l.product.categoryId,
                  'lineTotal': l.lineTotal,
                  'quantity': l.quantity,
                },
            ],
            customerId: _custName.text.trim().isNotEmpty ? 'customer' : null,
          );

      if (coupon['valid'] == true) {
        setState(() {
          _appliedCoupon = coupon;
          _couponError = null;
        });
      } else {
        setState(() {
          _couponError = coupon['reason'] as String? ?? 'Invalid coupon';
          _appliedCoupon = null;
        });
      }
    } catch (e) {
      setState(() {
        _couponError = 'Failed to validate coupon: ${e.toString()}';
        _appliedCoupon = null;
      });
    } finally {
      if (mounted) setState(() => _validatingCoupon = false);
    }
  }

  Future<void> _charge() async {
    final online = ref.read(syncControllerProvider).isOnline;

    if (_nothingToCollect) {
      // Prepaid and unedited (or edited downward and already covered): there is
      // no money to take, so skip every tender check.
    } else if (_splitMode) {
      if (_split.any((l) => l.amount <= 0)) {
        setState(() =>
            _error = 'Each payment line needs an amount greater than zero.');
        return;
      }
      if (!_splitBalanced) {
        setState(() => _error = _splitRemaining > 0
            ? 'Still ${Formatters.money(_splitRemaining)} left to allocate.'
            : 'Split is over the total by ${Formatters.money(-_splitRemaining)}.');
        return;
      }
      if (!online) {
        setState(() =>
            _error = 'Split payments require an internet connection.');
        return;
      }
    } else if (_method == PaymentMethod.cash && _amountPaid < _amountDue) {
      setState(() => _error = 'Amount tendered is less than the total.');
      return;
    }

    if (_isOnlineOrder) {
      await _settleOnlineOrder(isOnline: online);
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final cart = ref.read(cartControllerProvider);
    final payments = _splitMode
        ? [for (final l in _split) SalePaymentInput(method: l.method, amount: l.amount)]
        : null;
    final primaryMethod = _splitMode
        ? _split.reduce((a, b) => b.amount > a.amount ? b : a).method
        : _method;
    final input = CreateSaleInput(
      items: [
        for (final l in cart.lines)
          CreateSaleLine(productId: l.product.id, quantity: l.quantity),
      ],
      paymentMethod: primaryMethod,
      amountPaid: _splitMode
          ? widget.total
          : (_method == PaymentMethod.cash ? _amountPaid : widget.total),
      payments: payments,
      customerName: _custName.text.trim(),
      customerPhone: _custPhone.text.trim(),
      couponCode: _appliedCoupon != null ? _couponCode.text.trim() : null,
    );

    try {
      if (online) {
        // Try live; if the network drops mid-request, fall back to offline.
        try {
          final sale = await ref.read(posRepositoryProvider).createSale(input);
          _onComplete(sale, offline: false);
          return;
        } on ApiException catch (e) {
          if (!e.isNetworkError) rethrow;
          if (_splitMode) {
            // A split sale must hit the live API — the offline path only
            // records a single payment, so don't silently downgrade it.
            setState(() => _error =
                'Lost connection — reconnect to complete the split payment.');
            return;
          }
        }
      }
      final sale = await _completeOffline(input, cart);
      if (sale == null) {
        setState(() => _error =
            'Offline cache is not ready yet — connect once to enable offline sales.');
        return;
      }
      _onComplete(sale, offline: true);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Close an accepted online order through the register.
  ///
  /// The sale is created BY the settle endpoint rather than by `/pos/sales`:
  /// that is the only path that links it to the source order (`settledSaleId`),
  /// which is what keeps revenue counted once, stock decremented once and the
  /// order off the cashier's list and the kitchen board.
  ///
  /// An UNTOUCHED order sends no item list at all, so it settles from its own
  /// stored snapshots at exactly the price the customer was quoted.
  Future<void> _settleOnlineOrder({required bool isOnline}) async {
    final order = _order!;
    final tab = ref.read(cartControllerProvider).activeTab;
    final totals = OnlineOrderTotals.of(tab);

    if (tab.lines.isEmpty) {
      setState(() => _error =
          'This order has no items left. Add something, or remove the order '
          'from the Online Orders tab.');
      return;
    }
    if (totals.needsRefund) {
      setState(() => _error =
          'That is ${Formatters.money(-totals.amountDue)} less than the customer '
          'already paid. Cancel and refund the order from Delivery Orders instead.');
      return;
    }
    if (!isOnline) {
      // The offline outbox can only create standalone sales; settling has to
      // reach the server or the order would stay open and be paid for twice.
      setState(() =>
          _error = 'Settling an online order needs an internet connection.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final collecting = !_nothingToCollect;
    final payments = (collecting && _splitMode)
        ? [
            for (final l in _split)
              SalePaymentInput(method: l.method, amount: l.amount)
          ]
        : null;
    final single = collecting && !_splitMode;
    final kitchenOn = ref.read(kitchenOrdersEnabledProvider);

    // One call, reusable so the KITCHEN_NOT_READY retry sends exactly the same
    // charge — re-typing the arguments is how the confirmed attempt drifts from
    // the refused one.
    Future<Sale> charge({required bool closeUnfinishedKitchen}) =>
        ref.read(onlineOrdersRepositoryProvider).settle(
              order.id,
              items: tab.isEditedFromOnlineOrder
                  ? [
                      for (final l in tab.lines)
                        SettleItemInput(
                            productId: l.product.id, quantity: l.quantity)
                    ]
                  : null,
              payments: payments,
              paymentMethod: single ? _method : null,
              // Cash carries the TENDER (the server derives change from it);
              // anything else pays the balance exactly.
              amountPaid: single
                  ? (_method == PaymentMethod.cash ? _amountPaid : _amountDue)
                  : null,
              orderType: _fulfillment,
              tableId: (!kitchenOn && _fulfillment == OrderType.dineIn)
                  ? _tableId
                  : null,
              closeUnfinishedKitchen: closeUnfinishedKitchen,
            );

    try {
      Sale sale;
      try {
        sale = await charge(closeUnfinishedKitchen: false);
      } on ApiException catch (e) {
        // The kitchen still has this ticket. Nothing has been charged — the
        // server refused before writing — so ask, and only re-send if the
        // cashier says the food has already been handed over.
        if (!isKitchenNotReady(e) || !mounted) rethrow;
        final ok = await confirmCloseUnfinishedKitchen(
          context,
          message: e.message,
          orderNumber: order.orderNumber,
        );
        if (!ok) return; // `finally` clears _submitting
        sale = await charge(closeUnfinishedKitchen: true);
      }
      ref.read(onlineOrdersProvider.notifier).refresh();
      _onComplete(sale, offline: false);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<Sale?> _completeOffline(CreateSaleInput input, CartState cart) async {
    final sync = ref.read(syncControllerProvider.notifier);
    final checkout = sync.checkout();
    if (checkout == null) return null;
    final settings =
        ref.read(storeSettingsProvider).valueOrNull ?? StoreSettings.fromJson(const {});
    final sale = await checkout.enqueueSale(
        input: input, cart: cart, settings: settings);
    await sync.notifyEnqueued();
    return sale;
  }

  void _onComplete(Sale sale, {required bool offline}) {
    // Charged order leaves the register: close its tab if others are open
    // (focus moves to the next), otherwise just empty the single tab.
    //
    // A settled ONLINE tab is always closed — emptying it would leave a tab
    // still bound to an order that no longer exists on the list.
    final cartNotifier = ref.read(cartControllerProvider.notifier);
    final cart = ref.read(cartControllerProvider);
    if (cart.tabs.length > 1 || cart.activeTab.isOnlineOrder) {
      cartNotifier.closeTab(cart.activeTabId);
    } else {
      cartNotifier.clear();
    }
    ref.invalidate(currentSessionProvider);
    ref.invalidate(posProductsProvider);
    ref.invalidate(salesListProvider);
    ref.invalidate(salesStatsProvider);
    ref.invalidate(dashboardStatsProvider);
    final settings = ref.read(storeSettingsProvider).valueOrNull ??
        StoreSettings.fromJson(const {});
    final phone = _custPhone.text.trim();
    if (mounted) {
      Navigator.pop(context);
      showDialog<void>(
        context: context,
        builder: (_) => _SaleSuccessDialog(
          sale: sale,
          settings: settings,
          offline: offline,
          initialPhone: phone,
        ),
      );
    }
  }

  /// Amount block at the top of the sheet. A prepaid online order shows its full
  /// total and the credit, so the cashier can see WHY they are only collecting
  /// the balance (or nothing at all).
  List<Widget> _amountHeader() {
    if (!_isOnlineOrder || widget.alreadyPaid <= 0) {
      return [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Amount due', style: AppTypography.display(size: 20)),
            MoneyText(_isOnlineOrder ? _amountDue : widget.total, size: 24),
          ],
        ),
      ];
    }
    return [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text('Order total',
              style: TextStyle(color: AppColors.charcoal600)),
          MoneyText(widget.total, size: 15, weight: FontWeight.w500),
        ],
      ),
      const SizedBox(height: 4),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text('Paid online',
              style: TextStyle(color: AppColors.charcoal600)),
          Text(
            '− ${Formatters.money(widget.alreadyPaid)}',
            style: AppTypography.mono(
                size: 15, weight: FontWeight.w600, color: AppColors.sage600),
          ),
        ],
      ),
      const Divider(height: 20),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('Amount due', style: AppTypography.display(size: 20)),
          MoneyText(_amountDue, size: 24),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(storeSettingsProvider).valueOrNull;
    // An online order carries the customer it was placed by (the sale keeps that
    // link server-side), so the walk-in capture fields would only confuse.
    final showCustomer = (settings?.posShowCustomer ?? false) && !_isOnlineOrder;
    final splitEnabled =
        (settings?.posShowSplitPayment ?? false) && !_nothingToCollect;
    final showMethod = settings?.posShowPaymentMethod ?? true;
    // With no kitchen display in the loop, the cashier is the one deciding how
    // the order leaves the counter.
    final showFulfillment =
        _isOnlineOrder && !ref.watch(kitchenOrdersEnabledProvider);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
          const SizedBox(height: 16),
          if (_isOnlineOrder) ...[
            Row(
              children: [
                Expanded(
                  child: Text(_order!.orderNumber,
                      style: AppTypography.mono(
                          size: 15, weight: FontWeight.w700)),
                ),
                StatusChip(
                  _order!.isPaid ? 'Paid online' : 'Unpaid',
                  tone: _order!.isPaid ? StatusTone.success : StatusTone.warning,
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          ..._amountHeader(),
          const SizedBox(height: 20),
          if (showFulfillment) ...[
            const Text('Fulfillment',
                style: TextStyle(fontWeight: FontWeight.w600)),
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
            const SizedBox(height: 20),
          ],
          if (_nothingToCollect)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.sage100,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                children: [
                  Icon(Icons.verified_rounded,
                      size: 18, color: AppColors.sage600),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Already paid online — nothing to collect. Hand it over '
                      'and close.',
                      style: TextStyle(fontSize: 13, color: AppColors.sage600),
                    ),
                  ),
                ],
              ),
            ),
          if (splitEnabled)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Split payment',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                Switch(
                  value: _splitMode,
                  activeThumbColor: AppColors.brand500,
                  onChanged: _setSplit,
                ),
              ],
            ),
          if (_nothingToCollect)
            const SizedBox.shrink()
          else if (_splitMode)
            ..._splitSection()
          else ...[
            // Hidden when the tenant turns "Show payment method" off — a shop that only
            // ever takes one kind of money doesn't want the tap. The sale is still
            // recorded against `_method`, which is their configured default. (This
            // switch has been in Settings all along, wired to nothing.)
            if (showMethod) ...[
              const Text('Payment method',
                  style: TextStyle(fontWeight: FontWeight.w600)),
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
              const SizedBox(height: 16),
              TextField(
                controller: _tendered,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Amount tendered',
                  prefixText: '₵ ',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Change',
                      style: TextStyle(color: AppColors.charcoal600)),
                  Text(
                    Formatters.money(_change < 0 ? 0 : _change),
                    style: AppTypography.mono(
                        size: 18,
                        weight: FontWeight.w700,
                        color: AppColors.sage600),
                  ),
                ],
              ),
            ],
          ],
          if (showCustomer) ...[
            const SizedBox(height: 16),
            const Text('Customer (optional)',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            TextField(
              controller: _custName,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _custPhone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Phone (for SMS receipt)',
              ),
            ),
          ],
          // Coupons are a walk-in affordance. An online order already went
          // through coupon validation at checkout and its discount rides along
          // in the totals — a second code here would have to re-price a sale the
          // customer may already have paid for.
          if (!_isOnlineOrder &&
              (ref.watch(storeSettingsProvider).valueOrNull?.posShowCoupon ??
                  false)) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _couponCode,
                    decoration: const InputDecoration(
                      labelText: 'Coupon code (optional)',
                      prefixIcon: Icon(Icons.local_offer),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 54,
                  child: FilledButton.tonalIcon(
                    onPressed: _validatingCoupon ? null : _validateCoupon,
                    icon: _validatingCoupon
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: AppColors.sage700))
                        : const Icon(Icons.check),
                    label: const Text('Apply'),
                  ),
                ),
              ],
            ),
            if (_appliedCoupon != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.sage100,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _appliedCoupon!['name'] as String? ?? 'Coupon',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Discount: -${Formatters.money((_appliedCoupon!['discountAmount'] as num?) ?? 0)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() {
                        _appliedCoupon = null;
                        _couponCode.clear();
                        _couponError = null;
                      }),
                    ),
                  ],
                ),
              ),
            ],
            if (_couponError != null) ...[
              const SizedBox(height: 8),
              Text(
                _couponError!,
                style: const TextStyle(color: AppColors.danger, fontSize: 12),
              ),
            ],
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
          ],
          const SizedBox(height: 20),
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: _submitting ? null : _charge,
              child: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: Colors.white),
                    )
                  : Text(_nothingToCollect
                      ? 'Complete & close'
                      : 'Complete sale · ${Formatters.money(_isOnlineOrder ? _amountDue : widget.total)}'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SaleSuccessDialog extends ConsumerStatefulWidget {
  const _SaleSuccessDialog({
    required this.sale,
    required this.settings,
    required this.initialPhone,
    this.offline = false,
  });
  final Sale sale;
  final StoreSettings settings;
  final String initialPhone;
  final bool offline;

  @override
  ConsumerState<_SaleSuccessDialog> createState() => _SaleSuccessDialogState();
}

class _SaleSuccessDialogState extends ConsumerState<_SaleSuccessDialog> {
  late final TextEditingController _phone =
      TextEditingController(text: widget.initialPhone);
  bool _printing = false;
  bool _smsing = false;
  bool _smsSent = false;
  String? _message;
  bool _messageError = false;

  Sale get sale => widget.sale;
  StoreSettings get settings => widget.settings;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _print() async {
    setState(() => _printing = true);
    try {
      await printEnabledReceipts(sale, settings);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = 'Could not open the print dialog.';
          _messageError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Future<void> _sendSms() async {
    final phone = _phone.text.trim();
    if (phone.replaceAll(RegExp(r'[^0-9]'), '').length < 10) {
      setState(() {
        _message = 'Enter a valid phone number.';
        _messageError = true;
      });
      return;
    }
    setState(() {
      _smsing = true;
      _message = null;
    });
    try {
      await ref.read(posRepositoryProvider).sendSmsReceipt(sale.id, phone);
      if (mounted) {
        setState(() {
          _smsSent = true;
          _message = 'Receipt sent to $phone.';
          _messageError = false;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _message = e.message;
          _messageError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _smsing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final offline = widget.offline;
    final accent = offline ? AppColors.warning : AppColors.sage600;
    final canSms = settings.posShowSmsReceipt && !offline;
    return AlertDialog(
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: offline ? const Color(0xFFFBF1DD) : AppColors.sage100,
                  shape: BoxShape.circle),
              child: Icon(
                  offline ? Icons.cloud_off_rounded : Icons.check_rounded,
                  color: accent,
                  size: 36),
            ),
            const SizedBox(height: 16),
            Text(offline ? 'Saved offline' : 'Sale complete',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 4),
            Text(sale.receiptNumber,
                style:
                    AppTypography.mono(size: 13, color: AppColors.charcoal500)),
            if (offline) ...[
              const SizedBox(height: 6),
              const Text('Will sync automatically when back online.',
                  textAlign: TextAlign.center,
                  style:
                      TextStyle(fontSize: 12, color: AppColors.charcoal500)),
            ],
            if (sale.change > 0) ...[
              const SizedBox(height: 16),
              const Text('Change due',
                  style: TextStyle(color: AppColors.charcoal600)),
              MoneyText(sale.change, size: 24, color: AppColors.sage600),
            ],
            if (settings.posPrintReceipt) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _printing ? null : _print,
                  icon: _printing
                      ? const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.print_rounded),
                  label: const Text('Print receipt'),
                ),
              ),
            ],
            if (canSms) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                enabled: !_smsSent,
                decoration: const InputDecoration(
                  labelText: 'Customer phone',
                  prefixIcon: Icon(Icons.sms_outlined),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: (_smsing || _smsSent) ? null : _sendSms,
                  icon: _smsing
                      ? const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(_smsSent
                          ? Icons.check_rounded
                          : Icons.send_rounded),
                  label:
                      Text(_smsSent ? 'Receipt sent' : 'Send SMS receipt'),
                ),
              ),
            ],
            if (_message != null) ...[
              const SizedBox(height: 10),
              Text(_message!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12,
                      color: _messageError
                          ? AppColors.danger
                          : AppColors.sage600)),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('New sale'),
        ),
      ],
    );
  }
}
