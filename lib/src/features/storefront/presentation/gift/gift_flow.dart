import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/storefront_models.dart';
import '../storefront_theme.dart';
import 'gift_browse.dart';
import 'gift_checkout.dart';
import 'gift_confirmation.dart';

/// Self-contained "gift packages" mini-flow for the customer storefront, in full
/// parity with the React storefront (`client/src/features/order/Gift*.tsx`).
///
/// It owns its own step machine (browse → cart → checkout → confirmation) via a
/// private enum + [setState] rather than go_router, so the whole experience is a
/// single embeddable widget the storefront can drop into the "Send a gift" entry
/// and tear down with [onExit].
///
/// Gifts use the plum accent (`Sf.plum*`) as a secondary highlight on top of the
/// warm terracotta system, keeping them visually distinct from the food order
/// flow while sharing the same market-table chrome.
class GiftFlow extends ConsumerStatefulWidget {
  const GiftFlow({super.key, required this.slug, required this.onExit});

  /// Store slug — scopes every public API call and the branding/currency lookup.
  final String slug;

  /// Pops the whole gift flow, returning the customer to the storefront welcome.
  final VoidCallback onExit;

  @override
  ConsumerState<GiftFlow> createState() => _GiftFlowState();
}

/// The four steps of the gift flow.
enum _GiftStep { browse, cart, checkout, confirmation }

/// One selected package + quantity in the local gift cart.
class GiftCartLine {
  const GiftCartLine({required this.package, required this.quantity});

  final PublicGiftPackage package;
  final int quantity;

  double get lineTotal => package.price * quantity;

  GiftCartLine copyWith({int? quantity}) =>
      GiftCartLine(package: package, quantity: quantity ?? this.quantity);
}

class _GiftFlowState extends ConsumerState<GiftFlow> {
  _GiftStep _step = _GiftStep.browse;

  /// Local gift cart keyed by package id, preserving insertion order so the cart
  /// and summary read in the order things were added.
  final Map<String, GiftCartLine> _cart = {};

  /// The placed order + the gift details we need to echo on the confirmation
  /// screen (the API response doesn't return sender/receiver/occasion back).
  GiftOrderResponse? _placedOrder;
  PlacedGiftDetail? _placedDetail;
  String? _pendingPaymentReference;

  // ---- cart mutations -------------------------------------------------------

  int _qtyOf(String packageId) => _cart[packageId]?.quantity ?? 0;

  int get _cartCount =>
      _cart.values.fold(0, (sum, line) => sum + line.quantity);

  double get _cartSubtotal =>
      _cart.values.fold(0.0, (sum, line) => sum + line.lineTotal);

  void _addOne(PublicGiftPackage pkg) {
    setState(() {
      final existing = _cart[pkg.id];
      _cart[pkg.id] = existing == null
          ? GiftCartLine(package: pkg, quantity: 1)
          : existing.copyWith(quantity: existing.quantity + 1);
    });
  }

  void _bump(String packageId, int delta) {
    setState(() {
      final existing = _cart[packageId];
      if (existing == null) return;
      final next = existing.quantity + delta;
      if (next <= 0) {
        _cart.remove(packageId);
      } else {
        _cart[packageId] = existing.copyWith(quantity: next);
      }
    });
  }

  void _remove(String packageId) => setState(() => _cart.remove(packageId));

  // ---- navigation -----------------------------------------------------------

  void _go(_GiftStep step) => setState(() => _step = step);

  /// Handles the result of a successfully created gift order, deciding which
  /// confirmation treatment to show (paid vs payment-pending).
  void _onOrderPlaced(
    GiftOrderResponse order,
    PlacedGiftDetail detail, {
    String? pendingPaymentReference,
  }) {
    setState(() {
      _placedOrder = order;
      _placedDetail = detail;
      _pendingPaymentReference = pendingPaymentReference;
      _step = _GiftStep.confirmation;
    });
  }

  /// Resets the entire flow back to an empty browse screen ("Order another
  /// gift").
  void _reset() {
    setState(() {
      _cart.clear();
      _placedOrder = null;
      _placedDetail = null;
      _pendingPaymentReference = null;
      _step = _GiftStep.browse;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Sf.cream50,
      child: SafeArea(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: child,
          ),
          child: _buildStep(),
        ),
      ),
    );
  }

  Widget _buildStep() {
    switch (_step) {
      case _GiftStep.browse:
        return GiftBrowse(
          key: const ValueKey('gift-browse'),
          slug: widget.slug,
          quantityOf: _qtyOf,
          onAdd: _addOne,
          onBump: _bump,
          cartCount: _cartCount,
          cartSubtotal: _cartSubtotal,
          onViewCart: () => _go(_GiftStep.cart),
          onExit: widget.onExit,
        );
      case _GiftStep.cart:
        return GiftCart(
          key: const ValueKey('gift-cart'),
          slug: widget.slug,
          lines: _cart.values.toList(growable: false),
          subtotal: _cartSubtotal,
          onBump: _bump,
          onRemove: _remove,
          onCheckout: () => _go(_GiftStep.checkout),
          onBack: () => _go(_GiftStep.browse),
        );
      case _GiftStep.checkout:
        return GiftCheckout(
          key: const ValueKey('gift-checkout'),
          slug: widget.slug,
          lines: _cart.values.toList(growable: false),
          subtotal: _cartSubtotal,
          onBack: () => _go(_GiftStep.cart),
          onPlaced: _onOrderPlaced,
        );
      case _GiftStep.confirmation:
        return GiftConfirmation(
          key: const ValueKey('gift-confirmation'),
          slug: widget.slug,
          order: _placedOrder!,
          detail: _placedDetail!,
          pendingPaymentReference: _pendingPaymentReference,
          onOrderAnother: _reset,
          onDone: widget.onExit,
        );
    }
  }
}

/// The gift specifics we carry into the confirmation screen — the create-order
/// response only echoes line items and the total, so the flow holds onto the
/// sender/receiver/occasion to render the "from → to" summary.
class PlacedGiftDetail {
  const PlacedGiftDetail({
    required this.senderName,
    required this.receiverName,
    this.occasion,
  });

  final String senderName;
  final String receiverName;
  final String? occasion;
}
