import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/utils/formatters.dart';
import '../../storefront/presentation/paystack_pay.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../application/pre_order_providers.dart';
import '../data/pre_order_models.dart';
import 'pre_order_paystack.dart';

/// The customer tracking screen for a link-only pre-order — a faithful port of
/// the React `TrackingView.tsx`, forking the storefront `tracking_view.dart`
/// timeline visuals.
///
/// Self-contained: it owns the code input + the fetch (via
/// [PreOrderRepository.trackOrder]) and the self-cancel flow. Seed it with an
/// [initialCode] (from a `?track=` deep link, a Paystack return, or a fresh
/// confirmation) and it auto-tracks on mount.
class PreOrderTrackingView extends ConsumerStatefulWidget {
  const PreOrderTrackingView({
    super.key,
    required this.creds,
    required this.initialCode,
    required this.symbol,
  });

  final PreOrderCreds creds;
  final String initialCode;
  final String symbol;

  @override
  ConsumerState<PreOrderTrackingView> createState() =>
      _PreOrderTrackingViewState();
}

class _PreOrderTrackingViewState extends ConsumerState<PreOrderTrackingView> {
  late final TextEditingController _code;

  bool _loading = false;
  String? _error;
  PreOrderTracked? _order;

  bool _confirmCancel = false;
  bool _cancelling = false;
  String? _cancelError;

  /// Finishing a Paystack payment the customer walked away from.
  bool _paying = false;
  String? _payError;

  /// Set once a cancel succeeds; drives the green "your order was cancelled"
  /// banner. Kept across the post-cancel refresh (only cleared on a new lookup).
  ({num refundAmount, bool refunded, num storeCredit})? _cancelDone;

  @override
  void initState() {
    super.initState();
    _code = TextEditingController(text: widget.initialCode);
    final seed = widget.initialCode.trim();
    if (seed.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _track(seed));
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  /// Look up [code]. Does NOT clear [_cancelDone] — a fresh lookup from the form
  /// or the "other orders" list clears it explicitly first, while the
  /// post-cancel refresh keeps the banner visible (mirrors the web page).
  Future<void> _track(String code) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data =
          await ref.read(preOrderRepositoryProvider(widget.creds)).trackOrder(code);
      if (!mounted) return;
      setState(() {
        _order = data;
        _loading = false;
        _confirmCancel = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _order = null;
        _error = e.message.isNotEmpty ? e.message : 'Order not found';
        _loading = false;
      });
    }
  }

  /// Finish paying for a pay-online pre-order the customer never completed.
  ///
  /// This is the affordance the confirmation screen has always promised ("complete
  /// it from the tracking page") and that this page never had — leaving a customer
  /// who dismissed the Paystack sheet with no way to confirm their order, and no
  /// hint that it was about to be cancelled.
  Future<void> _completePayment(PreOrderTracked order) async {
    if (_paying) return;
    setState(() {
      _paying = true;
      _payError = null;
    });
    final repo = ref.read(preOrderRepositoryProvider(widget.creds));
    final result = await PreOrderPaystack.run(
      context,
      repo,
      widget.creds,
      () => repo.initializePayment(order.orderId, order.total),
    );
    if (!mounted) return;
    setState(() => _paying = false);

    if (result.status == PaystackStatus.paid ||
        result.status == PaystackStatus.pendingWeb) {
      // Paid in the WebView, or the hosted checkout is open in another tab. Either
      // way the server reconciles (verify + webhook), so just re-read the order.
      await _track(order.trackingCode);
      return;
    }
    setState(() {
      _payError = result.status == PaystackStatus.cancelled
          ? 'Payment was cancelled. Your order is only confirmed once it is paid.'
          : (result.error ?? 'Could not start payment. Please try again.');
    });
  }

  void _submitCode() {
    final code = _code.text.trim();
    if (code.isEmpty || _loading) return;
    setState(() => _cancelDone = null);
    _track(code);
  }

  void _trackOther(String code) {
    _code.text = code;
    setState(() => _cancelDone = null);
    _track(code);
  }

  Future<void> _cancel({String? method}) async {
    final order = _order;
    if (order == null) return;
    setState(() {
      _cancelling = true;
      _cancelError = null;
    });
    try {
      final result = await ref
          .read(preOrderRepositoryProvider(widget.creds))
          .cancelOrder(order.trackingCode, method: method);
      if (!mounted) return;
      setState(() {
        _cancelDone = (
          refundAmount: result.refundAmount,
          refunded: result.refunded,
          storeCredit: result.storeCreditAmount,
        );
        _confirmCancel = false;
        _cancelling = false;
      });
      _track(order.trackingCode); // refresh — keeps the cancelled banner
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _cancelError = e.message.isNotEmpty
            ? e.message
            : 'Could not cancel the order';
        _cancelling = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Sf.cream50,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _codeEntryCard(),
                  if (_cancelDone != null) ...[
                    const SizedBox(height: 14),
                    _cancelDoneBanner(_cancelDone!),
                  ],
                  if (_order != null) ...[
                    const SizedBox(height: 14),
                    _orderCard(_order!),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---- code entry ----

  Widget _codeEntryCard() {
    final brand = BrandScope.of(context);
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('TRACKING CODE', style: Sf.label(11.5)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _code,
                  style: Sf.body(15, weight: FontWeight.w600),
                  onSubmitted: (_) => _submitCode(),
                  decoration: _input('e.g. 123456'),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 46,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: brand.gradient,
                    borderRadius: BorderRadius.circular(Sf.radiusInput),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(Sf.radiusInput),
                      onTap: _loading ? null : _submitCode,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_loading)
                              const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor:
                                      AlwaysStoppedAnimation(Colors.white),
                                ),
                              )
                            else
                              const Icon(Icons.search_rounded,
                                  size: 18, color: Colors.white),
                            const SizedBox(width: 8),
                            Text('Track',
                                style: Sf.body(14.5,
                                    weight: FontWeight.w700,
                                    color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      size: 16, color: Sf.danger),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(_error!, style: Sf.body(13, color: Sf.danger)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _cancelDoneBanner(({num refundAmount, bool refunded, num storeCredit}) done) {
    final refundLine = done.storeCredit > 0
        ? ' ${_money(done.storeCredit)} has been added as store credit for a future order.'
        : done.refundAmount > 0
            ? (done.refunded
                ? ' A refund of ${_money(done.refundAmount)} is on its way back to you.'
                : ' Your refund of ${_money(done.refundAmount)} is being processed.')
            : '';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Sf.sage50,
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: const Color(0xFFD3E3D6)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_rounded, size: 20, color: Sf.sage600),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Your order was cancelled.$refundLine',
                style: Sf.body(13.5, color: Sf.sage700, height: 1.45)),
          ),
        ],
      ),
    );
  }

  // ---- order detail ----

  Widget _orderCard(PreOrderTracked order) {
    final cancelled = order.status.toUpperCase() == 'CANCELLED';
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('ORDER', style: Sf.label(11)),
                    const SizedBox(height: 3),
                    Text(order.orderNumber, style: Sf.display(19)),
                  ],
                ),
              ),
              _StatusPill(status: order.status),
            ],
          ),
          if (order.deliveryDate != null && order.deliveryDate!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.event_rounded, size: 16, color: Sf.ink400),
                const SizedBox(width: 8),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: 'For ',
                      style: Sf.body(13.5, color: Sf.ink700),
                      children: [
                        TextSpan(
                          text: _formatDeliveryDate(order.deliveryDate!),
                          style:
                              Sf.body(13.5, weight: FontWeight.w700, color: Sf.ink900),
                        ),
                        TextSpan(
                          text:
                              '  ·  ${order.orderType == PreOrderType.pickup ? 'Pickup' : 'Delivery'}',
                          style: Sf.body(13.5, color: Sf.ink400),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (!cancelled) ...[
            const SizedBox(height: 18),
            _Timeline(order: order),
          ],
          const SizedBox(height: 16),
          const Divider(height: 1, color: Sf.cream100),
          const SizedBox(height: 12),
          for (final item in order.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text('${item.quantity}× ${item.name}',
                        style: Sf.body(13.5, color: Sf.ink700)),
                  ),
                  SfPriceText(item.total,
                      symbol: widget.symbol, size: 13.5, color: Sf.ink700),
                ],
              ),
            ),
          const SizedBox(height: 6),
          const Divider(height: 1, color: Sf.cream100),
          const SizedBox(height: 10),
          _totalsRow('Subtotal', order.subtotal),
          if (order.deliveryFee > 0) _totalsRow('Delivery fee', order.deliveryFee),
          if (order.tax > 0) _totalsRow('Tax', order.tax),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text('Total',
                    style: Sf.body(14.5, weight: FontWeight.w700)),
              ),
              SfPriceText(order.total, symbol: widget.symbol, size: 17),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Payment', style: Sf.body(12.5, color: Sf.ink400)),
              Text(_paymentLabel(order),
                  style: Sf.body(12.5, weight: FontWeight.w600, color: Sf.ink600)),
            ],
          ),
          if (_refundLabel(order) != null) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Refund', style: Sf.body(12.5, color: Sf.ink400)),
                Text(_refundLabel(order)!,
                    style:
                        Sf.body(12.5, weight: FontWeight.w600, color: Sf.ink600)),
              ],
            ),
          ],
          // Never paid for, and not yet written off → let them finish paying.
          if (order.awaitingPayment &&
              !cancelled &&
              order.status.toUpperCase() != 'DELIVERED') ...[
            const SizedBox(height: 12),
            _completePaymentCard(order),
          ],
          if (order.otherOrders.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: Sf.cream100),
            const SizedBox(height: 12),
            Text('Your other orders', style: Sf.label(11.5, color: Sf.ink600)),
            const SizedBox(height: 8),
            for (final o in order.otherOrders) ...[
              _otherOrderTile(o),
              const SizedBox(height: 8),
            ],
          ],
          if (!cancelled && order.status.toUpperCase() != 'DELIVERED') ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: Sf.cream100),
            const SizedBox(height: 12),
            _cancelSection(order),
          ],
        ],
      ),
    );
  }

  Widget _totalsRow(String label, num amount) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: Sf.body(13.5, color: Sf.ink600)),
            SfPriceText(amount,
                symbol: widget.symbol,
                size: 13.5,
                color: Sf.ink600,
                weight: FontWeight.w500),
          ],
        ),
      );

  /// The amber "you never finished paying" block, with the button that actually
  /// finishes it. Same palette as the confirmation screen's pending note, so the
  /// two read as one story.
  Widget _completePaymentCard(PreOrderTracked order) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFCEFD6),
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: const Color(0xFFF0D9A8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.schedule_rounded,
                  size: 18, color: Color(0xFF9A6B00)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'This order has not been paid for, so the kitchen has not '
                  'received it. It is held for 30 minutes — pay now to confirm it.',
                  style:
                      Sf.body(12.5, color: const Color(0xFF7A5300), height: 1.45),
                ),
              ),
            ],
          ),
          if (_payError != null) ...[
            const SizedBox(height: 10),
            Text(_payError!, style: Sf.body(12, color: Sf.danger)),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SfPrimaryButton(
              label: 'Pay ${_money(order.total)} now',
              loading: _paying,
              onPressed: _paying ? null : () => _completePayment(order),
            ),
          ),
        ],
      ),
    );
  }

  String _paymentLabel(PreOrderTracked order) {
    switch (order.paymentStatus.toUpperCase()) {
      case 'COMPLETED':
        return 'Paid ${_money(order.amountPaid)}';
      case 'REFUNDED':
        return 'Refunded';
      default:
        // A pay-online order the customer never finished paying for ALSO rests at
        // PENDING — but it is not "Pay later". The shop cannot see it and it is
        // cancelled after 30 minutes, so calling it "Pay later" promises a counter
        // to pay at that will never exist.
        return order.awaitingPayment ? 'Payment not completed' : 'Pay later';
    }
  }

  String? _refundLabel(PreOrderTracked order) {
    final status = order.refundStatus;
    if (status == null || status.toUpperCase() == 'NONE') return null;
    final amount = order.refundAmount;
    if (status.toUpperCase() == 'REFUNDED') {
      return amount != null ? 'Refunded ${_money(amount)}' : 'Refunded';
    }
    return amount != null ? '${_money(amount)} processing' : 'Processing';
  }

  Widget _otherOrderTile(PreOrderOtherOrder o) {
    final label = (o.deliveryDate != null && o.deliveryDate!.isNotEmpty)
        ? _formatDeliveryDate(o.deliveryDate!)
        : o.orderNumber;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _trackOther(o.trackingCode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Sf.cream200),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: Sf.body(13.5, weight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text('${o.orderNumber} · ${_money(o.total)}',
                      style: Sf.body(11.5, color: Sf.ink400)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _StatusPill(status: o.status, compact: true),
          ],
        ),
      ),
    );
  }

  Widget _cancelSection(PreOrderTracked order) {
    if (!order.cancellation.allowed) {
      return Text(
        order.cancellation.reason ??
            'This order can no longer be cancelled online.',
        textAlign: TextAlign.center,
        style: Sf.body(12, color: Sf.ink400),
      );
    }
    if (!_confirmCancel) {
      return _DangerOutlineButton(
        label: 'Cancel this order',
        icon: Icons.close_rounded,
        onPressed: () => setState(() => _confirmCancel = true),
      );
    }
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: Sf.danger.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Sf.danger.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(
            _cancelPrompt(order),
            style: Sf.body(13, color: Sf.danger, height: 1.45),
          ),
          if (_cancelError != null) ...[
            const SizedBox(height: 6),
            Text(_cancelError!, style: Sf.body(12, color: Sf.danger)),
          ],
          const SizedBox(height: 12),
          if (order.paymentStatus.toUpperCase() == 'COMPLETED' &&
              order.cancellation.storeCreditEnabled &&
              order.cancellation.storeCreditAmount > 0) ...[
            // The customer picks: keep the value as store credit, or take the
            // cash refund the policy allows.
            _SolidDangerButton(
              label: 'Get ${_money(order.cancellation.storeCreditAmount)} store credit',
              loading: _cancelling,
              onPressed: _cancelling ? null : () => _cancel(method: 'CREDIT'),
            ),
            const SizedBox(height: 8),
            _DangerOutlineButton(
              label: order.cancellation.refundAmount > 0
                  ? 'Refund ${_money(order.cancellation.refundAmount)} instead'
                  : 'Cancel without a refund',
              icon: Icons.close_rounded,
              onPressed: () {
                if (!_cancelling) _cancel(method: 'REFUND');
              },
            ),
            const SizedBox(height: 8),
            _KeepButton(
              onPressed: _cancelling
                  ? null
                  : () => setState(() => _confirmCancel = false),
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: _SolidDangerButton(
                    label: 'Yes, cancel order',
                    loading: _cancelling,
                    onPressed: _cancelling ? null : () => _cancel(),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _KeepButton(
                    onPressed: _cancelling
                        ? null
                        : () => setState(() => _confirmCancel = false),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  TextSpan _cancelPrompt(PreOrderTracked order) {
    final c = order.cancellation;
    final paid = order.paymentStatus.toUpperCase() == 'COMPLETED';
    final children = <TextSpan>[];
    if (paid) {
      if (c.refundAmount > 0) {
        children.add(const TextSpan(text: ' You will be refunded '));
        children.add(TextSpan(
          text: '${_money(c.refundAmount)} (${c.refundPct}%)',
          style: Sf.body(13, weight: FontWeight.w700, color: Sf.danger),
        ));
        children.add(const TextSpan(text: '.'));
      } else {
        children.add(const TextSpan(text: ' No refund applies at this time.'));
      }
    }
    return TextSpan(
      text: 'Cancel order ${order.orderNumber}?',
      children: children,
    );
  }

  // ---- helpers ----

  InputDecoration _input(String? hint) {
    final brand = BrandScope.of(context);
    return InputDecoration(
      hintText: hint,
      hintStyle: Sf.body(14.5, color: Sf.ink400),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      filled: true,
      fillColor: Sf.cream50,
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        borderSide: const BorderSide(color: Sf.cream200),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        borderSide: BorderSide(color: brand.brand400, width: 1.5),
      ),
    );
  }

  String _money(num v) => Formatters.money(v, symbol: widget.symbol);
}

// ---------------------------------------------------------------------------
// Status pill
// ---------------------------------------------------------------------------

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status, this.compact = false});

  final String status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = status.toUpperCase();
    final Color bg;
    final Color fg;
    if (s == 'CANCELLED') {
      bg = Sf.danger.withValues(alpha: 0.10);
      fg = Sf.danger;
    } else if (s == 'DELIVERED') {
      bg = Sf.sage50;
      fg = Sf.sage700;
    } else {
      bg = const Color(0xFFFCEFD6);
      fg = const Color(0xFF8A5A00);
    }
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10, vertical: compact ? 3 : 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Sf.radiusPill),
      ),
      child: Text(s,
          style: Sf.body(compact ? 10.5 : 11.5,
              weight: FontWeight.w700, color: fg)),
    );
  }
}

// ---------------------------------------------------------------------------
// Timeline (forked from storefront tracking_view — vertical node list)
// ---------------------------------------------------------------------------

enum _Step {
  pending('PENDING', 'Order placed'),
  confirmed('CONFIRMED', 'Confirmed'),
  preparing('PREPARING', 'Preparing'),
  ready('READY', 'Ready'),
  dispatched('DISPATCHED', 'On the way'),
  delivered('DELIVERED', 'Delivered');

  const _Step(this.status, this.label);
  final String status;
  final String label;
}

class _Timeline extends StatelessWidget {
  const _Timeline({required this.order});

  final PreOrderTracked order;

  int get _progress {
    final i = _Step.values
        .indexWhere((s) => s.status == order.status.toUpperCase());
    return i < 0 ? 0 : i;
  }

  DateTime? _timeFor(_Step step) {
    switch (step) {
      case _Step.pending:
        return order.createdAt;
      case _Step.confirmed:
        return null; // no confirmedAt in the tracked payload
      case _Step.preparing:
        return order.preparingAt;
      case _Step.ready:
        return order.readyAt;
      case _Step.dispatched:
        return order.dispatchedAt;
      case _Step.delivered:
        return order.deliveredAt;
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    final steps = _Step.values;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < steps.length; i++)
          _TimelineNode(
            label: steps[i].label,
            time: _timeFor(steps[i]),
            state: i < progress
                ? _NodeState.done
                : i == progress
                    ? _NodeState.now
                    : _NodeState.future,
            isLast: i == steps.length - 1,
            connectorDone: i < progress,
          ),
      ],
    );
  }
}

enum _NodeState { done, now, future }

class _TimelineNode extends StatelessWidget {
  const _TimelineNode({
    required this.label,
    required this.time,
    required this.state,
    required this.isLast,
    required this.connectorDone,
  });

  final String label;
  final DateTime? time;
  final _NodeState state;
  final bool isLast;
  final bool connectorDone;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final isFuture = state == _NodeState.future;
    final subtitle = switch (state) {
      _NodeState.now when time == null => 'In progress…',
      _ when time != null => Formatters.time(time!),
      _ => null,
    };

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              _Node(state: state),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    color: connectorDone ? brand.brand400 : Sf.cream200,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 3, bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: Sf.body(14.5,
                        weight: FontWeight.w600,
                        color: isFuture ? Sf.ink400 : Sf.ink900),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, style: Sf.body(12, color: Sf.ink400)),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({required this.state});

  final _NodeState state;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    switch (state) {
      case _NodeState.done:
        return Container(
          width: 28,
          height: 28,
          decoration:
              BoxDecoration(shape: BoxShape.circle, color: brand.brand500),
          child: const Icon(Icons.check_rounded, color: Colors.white, size: 16),
        );
      case _NodeState.now:
        return const _PulsingNode();
      case _NodeState.future:
        return Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Sf.surface,
            border: Border.all(color: Sf.cream300, width: 2),
          ),
        );
    }
  }
}

class _PulsingNode extends StatefulWidget {
  const _PulsingNode();

  @override
  State<_PulsingNode> createState() => _PulsingNodeState();
}

class _PulsingNodeState extends State<_PulsingNode>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return SizedBox(
      width: 28,
      height: 28,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _controller.value;
              return Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: brand.brand500
                          .withValues(alpha: (0.5 * (1 - t)).clamp(0.0, 1.0)),
                      blurRadius: 0,
                      spreadRadius: 9 * t,
                    ),
                  ],
                ),
              );
            },
          ),
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: brand.brand50,
              border: Border.all(color: brand.brand500, width: 2),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 11,
              height: 11,
              decoration:
                  BoxDecoration(shape: BoxShape.circle, color: brand.brand500),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Cancel-flow buttons
// ---------------------------------------------------------------------------

class _DangerOutlineButton extends StatelessWidget {
  const _DangerOutlineButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          onTap: onPressed,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 13),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Sf.radiusInput),
              border: Border.all(color: Sf.danger.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: Sf.danger),
                const SizedBox(width: 8),
                Text(label,
                    style: Sf.body(14, weight: FontWeight.w700, color: Sf.danger)),
              ],
            ),
          ),
        ),
      );
}

class _SolidDangerButton extends StatelessWidget {
  const _SolidDangerButton({
    required this.label,
    required this.loading,
    required this.onPressed,
  });

  final String label;
  final bool loading;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: onPressed == null ? 0.6 : 1,
        child: Material(
          color: Sf.danger,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (loading) ...[
                    const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(Colors.white),
                      ),
                    ),
                    const SizedBox(width: 9),
                  ],
                  Flexible(
                    child: Text(label,
                        textAlign: TextAlign.center,
                        style: Sf.body(13.5,
                            weight: FontWeight.w700, color: Colors.white)),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _KeepButton extends StatelessWidget {
  const _KeepButton({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Material(
        color: Sf.surface,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 11),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Sf.cream300),
            ),
            child: Text('Keep order',
                style: Sf.body(13.5, weight: FontWeight.w600, color: Sf.ink700)),
          ),
        ),
      );
}

/// "Monday, 7 July 2026" from a UTC `YYYY-MM-DD` (the web page includes the year
/// on the tracking screen).
String _formatDeliveryDate(String ymd) {
  final parts = ymd.split('-');
  if (parts.length < 3) return ymd;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return ymd;
  return DateFormat('EEEE, d MMMM y').format(DateTime.utc(y, m, d));
}
