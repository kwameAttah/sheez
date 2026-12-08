import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Screen 4 of the storefront — the post-order confirmation (mirrors the
/// "Confirmation" frame in `design/storefront-prototype.html`).
///
/// Two visual states:
///  * **success** (paid / cash) — a sage check circle with a soft animated ring,
///    "Order placed!", and a Track / Order again pair.
///  * **pending payment** — shown when a web Paystack checkout was opened and the
///    order is still PENDING ([pendingPaymentReference] is non-null). Swaps the
///    sage check for an amber clock and offers a manual "I've paid — verify"
///    action that calls [StorefrontRepository.verifyPayment]; a successful verify
///    flips into the success treatment.
class ConfirmationView extends ConsumerStatefulWidget {
  const ConfirmationView({
    super.key,
    required this.slug,
    required this.order,
    required this.onTrack,
    required this.onOrderAgain,
    this.pendingPaymentReference,
    this.paidJustNow = false,
  });

  final String slug;
  final PublicOrderResponse order;
  final void Function(String orderNumber) onTrack;
  final VoidCallback onOrderAgain;

  /// Non-null when a web Paystack payment is awaiting verification.
  final String? pendingPaymentReference;

  /// True when the customer just returned from a Paystack checkout — leads the
  /// success state with "Payment successful!" instead of "Order placed!".
  final bool paidJustNow;

  @override
  ConsumerState<ConfirmationView> createState() => _ConfirmationViewState();
}

class _ConfirmationViewState extends ConsumerState<ConfirmationView> {
  bool _verifying = false;
  bool _verified = false;
  String? _verifyMessage;

  /// True while the order still awaits payment (pending reference present and a
  /// successful verify hasn't flipped us into the paid treatment yet).
  bool get _pending => widget.pendingPaymentReference != null && !_verified;

  Future<void> _verify() async {
    setState(() {
      _verifying = true;
      _verifyMessage = null;
    });
    try {
      final result = await ref
          .read(storefrontRepositoryProvider)
          .verifyPayment(widget.slug, widget.pendingPaymentReference!);
      if (!mounted) return;
      if (result.verified) {
        setState(() => _verified = true);
      } else {
        setState(
          () => _verifyMessage =
              'Payment not confirmed yet — try again in a moment.',
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _verifyMessage = e.message);
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final order = widget.order;
    final symbol = ref
        .watch(storeBrandingProvider(widget.slug))
        .maybeWhen(data: (b) => b.currencySymbol, orElse: () => '₵');

    final pending = _pending;
    final heading = pending
        ? 'Payment pending'
        : (widget.paidJustNow ? 'Payment successful!' : 'Order placed!');
    final subline = pending
        ? 'Complete your payment, then verify below.'
        : _successSubline(order.orderType);

    return ColoredBox(
      color: Sf.cream50,
      child: SafeArea(
        child: Center(
          // Capped like the pre-order confirmation (520) so the success card
          // doesn't stretch on desktop.
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(26, 32, 26, 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: _StatusBadge(pending: pending)),
                  const SizedBox(height: 24),
                  Text(
                    heading,
                    textAlign: TextAlign.center,
                    style: Sf.display(27),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    subline,
                    textAlign: TextAlign.center,
                    style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
                  ),
                  const SizedBox(height: 24),
                  SfCard(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Text(
                          order.orderNumber,
                          textAlign: TextAlign.center,
                          style: Sf.display(20, letterSpacing: 0.2),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${order.itemCount} items · ${order.orderType.label}',
                          textAlign: TextAlign.center,
                          style: Sf.body(13, color: Sf.ink400),
                        ),
                        const SizedBox(height: 14),
                        SfPriceText(
                          order.total,
                          symbol: symbol,
                          size: 30,
                          color: brand.brand600,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  if (pending) ...[
                    SfPrimaryButton(
                      label: "I've paid — verify",
                      loading: _verifying,
                      onPressed: _verifying ? null : _verify,
                    ),
                    if (_verifyMessage != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _verifyMessage!,
                        textAlign: TextAlign.center,
                        style: Sf.body(13, color: Sf.danger, height: 1.4),
                      ),
                    ],
                  ] else
                    SfPrimaryButton(
                      label: 'Track my order',
                      onPressed: () => widget.onTrack(order.orderNumber),
                    ),
                  const SizedBox(height: 11),
                  _GhostButton(
                    label: 'Order again',
                    onPressed: widget.onOrderAgain,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _successSubline(StoreOrderType type) {
    switch (type) {
      case StoreOrderType.pickup:
        return "We'll text you when it's ready for pickup.";
      case StoreOrderType.delivery:
        return "We'll text you when it's on the way.";
      case StoreOrderType.dineIn:
        return "We'll have it ready for you.";
    }
  }
}

/// The large status circle: a sage check for the paid state, an amber clock for
/// the pending-payment state. Both sit inside a soft pulsing ring (the
/// prototype's `@keyframes ring`).
class _StatusBadge extends StatefulWidget {
  const _StatusBadge({required this.pending});

  final bool pending;

  @override
  State<_StatusBadge> createState() => _StatusBadgeState();
}

class _StatusBadgeState extends State<_StatusBadge>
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
    final gradient = widget.pending
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [brand.brand400, brand.brand600],
          )
        : const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Sf.sage500, Sf.sage700],
          );
    final ringColor = widget.pending ? brand.brand400 : Sf.sage600;
    final glow = widget.pending
        ? const Color(0x5225703D)
        : const Color(0x66456B50);

    return SizedBox(
      width: 124,
      height: 124,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Soft ring that scales out and fades — mirrors the prototype's pulse.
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
                        color: ringColor.withValues(alpha: 0.55),
                        width: 2,
                      ),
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
              gradient: gradient,
              boxShadow: [
                BoxShadow(
                  color: glow,
                  blurRadius: 34,
                  offset: const Offset(0, 16),
                ),
              ],
            ),
            child: Icon(
              widget.pending ? Icons.schedule_rounded : Icons.check_rounded,
              color: Colors.white,
              size: 52,
            ),
          ),
        ],
      ),
    );
  }
}

/// Secondary cream-outline ghost button (the prototype's `.btn-ghost`).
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
