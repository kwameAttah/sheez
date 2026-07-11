import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/utils/formatters.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../data/pre_order_models.dart';

/// The post-order confirmation for the link-only pre-ordering page — a faithful
/// port of the `view === 'confirmation'` block in the React
/// `PrivateOrderPage.tsx`, forking the storefront `confirmation_view.dart`
/// visuals (branded success badge + code tile + primary/ghost button pair).
///
/// Always a success treatment (a pre-order is placed the moment the order is
/// created); a still-unpaid Paystack order is surfaced as an amber note rather
/// than a different badge — matching the web page.
class PreOrderConfirmationView extends StatelessWidget {
  const PreOrderConfirmationView({
    super.key,
    required this.order,
    required this.symbol,
    required this.paymentPending,
    required this.onTrack,
    required this.onOrderAnother,
  });

  final PreOrderResponse order;
  final String symbol;

  /// True when an online payment is still awaiting completion (the customer
  /// closed Paystack, or the web checkout opened in a browser tab).
  final bool paymentPending;

  /// Track this order (opens the tracking view seeded with [order.trackingCode]).
  final void Function(String trackingCode) onTrack;

  /// Start a fresh pre-order for another day (returns to the calendar).
  final VoidCallback onOrderAnother;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return ColoredBox(
      color: Sf.cream50,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(26, 32, 26, 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: _SuccessBadge()),
                const SizedBox(height: 24),
                Text(
                  'Pre-order placed!',
                  textAlign: TextAlign.center,
                  style: Sf.display(27),
                ),
                const SizedBox(height: 8),
                Text.rich(
                  TextSpan(
                    text: 'Your food is booked for ',
                    style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
                    children: [
                      TextSpan(
                        text: _formatDeliveryDate(order.deliveryDate),
                        style: Sf.body(14.5,
                            weight: FontWeight.w700,
                            color: Sf.ink700,
                            height: 1.5),
                      ),
                      const TextSpan(text: '.'),
                    ],
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                SfCard(
                  padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 18),
                  child: Column(
                    children: [
                      Text('TRACKING CODE', style: Sf.label(11.5)),
                      const SizedBox(height: 8),
                      Text(
                        order.trackingCode,
                        textAlign: TextAlign.center,
                        style: Sf.display(30,
                            color: brand.brand600, letterSpacing: 3),
                      ),
                    ],
                  ),
                ),
                if (paymentPending) ...[
                  const SizedBox(height: 14),
                  _PendingNote(),
                ],
                const SizedBox(height: 16),
                Text(
                  "We've sent you an SMS with this code and a tracking link.",
                  textAlign: TextAlign.center,
                  style: Sf.body(12.5, color: Sf.ink400, height: 1.5),
                ),
                const SizedBox(height: 22),
                SfPrimaryButton(
                  label: 'Track this order',
                  onPressed: () => onTrack(order.trackingCode),
                ),
                const SizedBox(height: 11),
                _GhostButton(
                  label: 'Order for another day',
                  onPressed: onOrderAnother,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The multi-day (batch) confirmation — one success screen for a whole batch of
/// per-day orders. Ports the React `batch` confirmation branch: the day count,
/// grand total, a tappable list of {day · code · total}, and the "any code opens
/// all your orders" note.
class PreOrderBatchConfirmationView extends StatelessWidget {
  const PreOrderBatchConfirmationView({
    super.key,
    required this.batch,
    required this.symbol,
    required this.paymentPending,
    required this.onTrack,
    required this.onOrderAnother,
  });

  final PreOrderBatchResponse batch;
  final String symbol;
  final bool paymentPending;
  final void Function(String trackingCode) onTrack;
  final VoidCallback onOrderAnother;

  @override
  Widget build(BuildContext context) {
    final orders = batch.orders;
    return ColoredBox(
      color: Sf.cream50,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(26, 32, 26, 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: _SuccessBadge()),
                const SizedBox(height: 24),
                Text('${batch.dayCount} pre-orders placed!',
                    textAlign: TextAlign.center, style: Sf.display(27)),
                const SizedBox(height: 8),
                Text.rich(
                  TextSpan(
                    text: 'Total ',
                    style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
                    children: [
                      TextSpan(
                        text: Formatters.money(batch.grandTotal, symbol: symbol),
                        style: Sf.body(14.5,
                            weight: FontWeight.w700, color: Sf.ink700, height: 1.5),
                      ),
                      TextSpan(text: ' across ${batch.dayCount} days.'),
                    ],
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 22),
                SfCard(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    children: [
                      for (var i = 0; i < orders.length; i++) ...[
                        if (i > 0) const Divider(height: 1, color: Sf.cream100),
                        _BatchOrderRow(
                          order: orders[i],
                          symbol: symbol,
                          onTap: () => onTrack(orders[i].trackingCode),
                        ),
                      ],
                    ],
                  ),
                ),
                if (paymentPending) ...[
                  const SizedBox(height: 14),
                  _PendingNote(),
                ],
                const SizedBox(height: 16),
                Text(
                  "We've sent one SMS covering all your orders — any code above "
                  'opens them all.',
                  textAlign: TextAlign.center,
                  style: Sf.body(12.5, color: Sf.ink400, height: 1.5),
                ),
                const SizedBox(height: 22),
                if (orders.isNotEmpty)
                  SfPrimaryButton(
                    label: 'Track my orders',
                    onPressed: () => onTrack(orders.first.trackingCode),
                  ),
                const SizedBox(height: 11),
                _GhostButton(
                  label: 'Order for more days',
                  onPressed: onOrderAnother,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BatchOrderRow extends StatelessWidget {
  const _BatchOrderRow({
    required this.order,
    required this.symbol,
    required this.onTap,
  });

  final PreOrderBatchOrderSummary order;
  final String symbol;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_formatDeliveryDate(order.deliveryDate),
                        style: Sf.body(14, weight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('Code ${order.trackingCode}',
                        style: Sf.body(11.5,
                            color: brand.brand600, weight: FontWeight.w700)),
                  ],
                ),
              ),
              SfPriceText(order.total, symbol: symbol, size: 14),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right_rounded, size: 20, color: Sf.ink400),
            ],
          ),
        ),
      ),
    );
  }
}

/// Amber "payment still pending" callout, shown when a Paystack order was left
/// unpaid. Mirrors the web page's amber line under the tracking code.
///
/// An unpaid pay-online pre-order is NOT sent to the kitchen and is cancelled if
/// it's still unpaid after 30 minutes, so the copy has to say so — "pay later"
/// would read as a promise we don't keep.
class _PendingNote extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFCEFD6),
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: const Color(0xFFF0D9A8)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.schedule_rounded, size: 18, color: Color(0xFF9A6B00)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Payment is still pending — complete it from the tracking page to '
              'confirm your order. It is held for 30 minutes.',
              style: Sf.body(12.5, color: const Color(0xFF7A5300), height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

/// Branded success circle with a soft pulsing ring (the storefront
/// confirmation's `_StatusBadge`, fixed to the brand accent — a pre-order is
/// always "placed").
class _SuccessBadge extends StatefulWidget {
  const _SuccessBadge();

  @override
  State<_SuccessBadge> createState() => _SuccessBadgeState();
}

class _SuccessBadgeState extends State<_SuccessBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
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
      width: 124,
      height: 124,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _controller.value;
              return Opacity(
                opacity: (0.7 * (1 - t)).clamp(0.0, 1.0),
                child: Transform.scale(
                  scale: 0.9 + 0.35 * t,
                  child: Container(
                    width: 104,
                    height: 104,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: brand.brand400.withValues(alpha: 0.55),
                          width: 2),
                    ),
                  ),
                ),
              );
            },
          ),
          Container(
            width: 104,
            height: 104,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: brand.gradient,
              boxShadow: brand.ctaShadow,
            ),
            child: const Icon(Icons.check_rounded, color: Colors.white, size: 52),
          ),
        ],
      ),
    );
  }
}

/// Secondary cream-outline ghost button (the storefront confirmation's
/// `.btn-ghost`).
class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          onTap: onPressed,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Sf.radiusInput),
              border: Border.all(color: Sf.cream300),
            ),
            padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 18),
            alignment: Alignment.center,
            child: Text(
              label,
              style: Sf.body(15.5, weight: FontWeight.w600, color: Sf.ink700),
            ),
          ),
        ),
      );
}

/// "Monday, 7 July" from a UTC `YYYY-MM-DD` (matches the web page's
/// `toLocaleDateString(..., { timeZone: 'UTC' })`).
String _formatDeliveryDate(String ymd) {
  final parts = ymd.split('-');
  if (parts.length < 3) return ymd;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return ymd;
  return DateFormat('EEEE, d MMMM').format(DateTime.utc(y, m, d));
}
