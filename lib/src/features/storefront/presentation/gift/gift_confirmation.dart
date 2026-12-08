import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/utils/formatters.dart';
import '../../application/storefront_providers.dart';
import '../../data/storefront_models.dart';
import '../../data/storefront_repository.dart';
import '../storefront_theme.dart';
import '../storefront_widgets.dart';
import 'gift_flow.dart';

/// Step 4 — CONFIRMATION. A sage success check, the gift order number + total,
/// a short "from → to" gift summary with the items, and two actions:
/// "Order another gift" (resets the flow) and "Done" (exits to the storefront).
/// Mirrors `GiftConfirmationView.tsx`.
///
/// When [pendingPaymentReference] is set (web Paystack opened in a browser tab
/// and the order is still PENDING), the badge switches to an amber clock and a
/// manual "I've paid — verify" action calls
/// [StorefrontRepository.verifyPayment]; a successful verify flips into the
/// paid treatment.
class GiftConfirmation extends ConsumerStatefulWidget {
  const GiftConfirmation({
    super.key,
    required this.slug,
    required this.order,
    required this.detail,
    required this.onOrderAnother,
    required this.onDone,
    this.pendingPaymentReference,
  });

  final String slug;
  final GiftOrderResponse order;
  final PlacedGiftDetail detail;
  final VoidCallback onOrderAnother;
  final VoidCallback onDone;
  final String? pendingPaymentReference;

  @override
  ConsumerState<GiftConfirmation> createState() => _GiftConfirmationState();
}

class _GiftConfirmationState extends ConsumerState<GiftConfirmation> {
  bool _verifying = false;
  bool _verified = false;
  String? _verifyMessage;

  bool get _pending =>
      widget.pendingPaymentReference != null && !_verified;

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
        setState(() => _verifyMessage =
            'Payment not confirmed yet — try again in a moment.');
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
    final detail = widget.detail;
    final symbol = ref.watch(storeBrandingProvider(widget.slug)).maybeWhen(
          data: (b) => b.currencySymbol,
          orElse: () => '₵',
        );

    final pending = _pending;
    final heading = pending ? 'Payment pending' : 'Gift order placed!';
    final subline = pending
        ? 'Complete your payment, then verify below.'
        : 'Your gift will be delivered with care.';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _StatusBadge(pending: pending)),
            const SizedBox(height: 22),
            Text(heading, textAlign: TextAlign.center, style: Sf.display(26)),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!pending) ...[
                  Icon(Icons.favorite_rounded, size: 15, color: brand.brand500),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    subline,
                    textAlign: TextAlign.center,
                    style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),
            _summaryCard(order, detail, symbol, brand),
            const SizedBox(height: 20),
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
              const SizedBox(height: 11),
              _GhostButton(label: 'Done', onPressed: widget.onDone),
            ] else ...[
              SfPrimaryButton(
                label: 'Order another gift',
                icon: Icons.card_giftcard_rounded,
                onPressed: widget.onOrderAnother,
              ),
              const SizedBox(height: 11),
              _GhostButton(label: 'Done', onPressed: widget.onDone),
            ],
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(
    GiftOrderResponse order,
    PlacedGiftDetail detail,
    String symbol,
    BrandPalette brand,
  ) {
    return SfCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Order number.
          Center(
            child: Column(
              children: [
                Text('Order number', style: Sf.body(12.5, color: Sf.ink400)),
                const SizedBox(height: 4),
                Text(
                  order.orderNumber,
                  style: Sf.display(22, color: brand.brand600, letterSpacing: 0.2),
                ),
              ],
            ),
          ),
          const Divider(color: Sf.cream200, height: 26),

          // From → To.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('FROM', style: Sf.label(10.5)),
                    const SizedBox(height: 3),
                    Text(
                      detail.senderName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.body(14.5, weight: FontWeight.w700, color: Sf.ink900),
                    ),
                  ],
                ),
              ),
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Sf.plum50,
                ),
                child: const Icon(Icons.card_giftcard_rounded, size: 17, color: Sf.plum500),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('TO', style: Sf.label(10.5)),
                    const SizedBox(height: 3),
                    Text(
                      detail.receiverName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: Sf.body(14.5, weight: FontWeight.w700, color: Sf.ink900),
                    ),
                  ],
                ),
              ),
            ],
          ),

          // Occasion.
          if (detail.occasion != null && detail.occasion!.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Text('Occasion', style: Sf.body(13.5, color: Sf.ink600)),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: Sf.plum50,
                    borderRadius: BorderRadius.circular(Sf.radiusPill),
                  ),
                  child: Text(
                    detail.occasion!,
                    style: Sf.body(12.5, weight: FontWeight.w600, color: Sf.plum600),
                  ),
                ),
              ],
            ),
          ],

          // Items.
          if (order.items.isNotEmpty) ...[
            const Divider(color: Sf.cream200, height: 26),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('ITEMS', style: Sf.label(10.5)),
            ),
            const SizedBox(height: 10),
            for (final item in order.items) ...[
              Row(
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      color: Sf.cream100,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '${item.quantity}',
                      style: Sf.body(11.5, weight: FontWeight.w700, color: Sf.ink700),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.body(13.5, color: Sf.ink700),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    Formatters.money(item.total, symbol: symbol),
                    style: Sf.body(13.5, weight: FontWeight.w600, color: Sf.ink900),
                  ),
                ],
              ),
              const SizedBox(height: 10),
            ],
          ],

          const Divider(color: Sf.cream200, height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('Total', style: Sf.display(17)),
              const Spacer(),
              SfPriceText(order.total, symbol: symbol, size: 22, color: brand.brand600),
            ],
          ),
        ],
      ),
    );
  }
}

/// The large status circle — a sage check for placed/paid, an amber clock while
/// a web payment is pending — inside a soft pulsing ring. Matches the food
/// confirmation badge so both flows feel like one app.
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
    final glow =
        widget.pending ? const Color(0x5225703D) : const Color(0x66456B50);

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
                BoxShadow(color: glow, blurRadius: 34, offset: const Offset(0, 16)),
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

/// Secondary cream-outline ghost button (matches the food confirmation).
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
