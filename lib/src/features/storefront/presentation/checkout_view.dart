import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/terms_consent_row.dart';
import '../../../core/widgets/terms_policy_sheet.dart';
import '../application/order_type_pref.dart';
import '../application/storefront_cart_controller.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import 'paystack_pay.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// The merged Review + Checkout screen — the heart of the step reduction. The
/// old storefront's separate cart sheet and checkout page collapse into ONE
/// screen: order type (asked once, remembered), editable lines, contact fields,
/// optional note/coupon, payment, and a single place-order CTA.
class CheckoutView extends ConsumerStatefulWidget {
  const CheckoutView({
    super.key,
    required this.slug,
    required this.onBack,
    required this.onConfirmed,
  });

  final String slug;
  final VoidCallback onBack;

  /// Called once the order is created. [pendingPaymentReference] is set when an
  /// online payment is awaiting confirmation (web Paystack / closed checkout).
  final void Function(
    PublicOrderResponse order, {
    String? pendingPaymentReference,
  })
  onConfirmed;

  @override
  ConsumerState<CheckoutView> createState() => _CheckoutViewState();
}

class _CheckoutViewState extends ConsumerState<CheckoutView> {
  late StoreOrderType _orderType;
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _notes = TextEditingController();
  final _coupon = TextEditingController();

  bool _showNotes = false;
  bool _showCoupon = false;
  String _payMethod = PayMethod.cash;

  /// Chosen delivery zone id (DELIVERY orders, tenants with active zones).
  String? _selectedZoneId;

  /// Search query controller for the zone picker — shown when the tenant has
  /// many zones (e.g. Smoovie's ~106 destinations) so customers can filter.
  final _zoneSearch = TextEditingController();

  CouponValidationResult? _appliedCoupon;
  String? _couponError;
  bool _validatingCoupon = false;

  bool _placing = false;
  String? _error;
  // Customer ticked "I agree to the Terms & Refund Policy". Only meaningful (and
  // gated on) when the tenant has terms enabled — see [_TermsConsent].
  bool _acceptedTerms = false;
  final _fieldErrors = <String, String>{};

  /// Set once the order is created, so a retry after a cancelled/failed payment
  /// reuses the same order instead of creating a duplicate.
  PublicOrderResponse? _createdOrder;

  @override
  void initState() {
    super.initState();
    _orderType = OrderTypePref.load();
    // Fire-and-forget analytics.
    final repo = ref.read(storefrontRepositoryProvider);
    repo.trackEvent(
      widget.slug,
      'CHECKOUT_START',
      ref.read(storeSessionIdProvider),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _address.dispose();
    _notes.dispose();
    _coupon.dispose();
    _zoneSearch.dispose();
    super.dispose();
  }

  double get _discount =>
      _appliedCoupon?.valid == true ? (_appliedCoupon!.discountAmount ?? 0) : 0;

  List<DeliveryZone> _zones() =>
      ref.read(storeDeliveryZonesProvider(widget.slug)).valueOrNull ??
      const <DeliveryZone>[];

  DeliveryZone? _selectedZoneFrom(List<DeliveryZone> zones) {
    for (final z in zones) {
      if (z.id == _selectedZoneId) return z;
    }
    return null;
  }

  double _deliveryFee() => _orderType == StoreOrderType.delivery
      ? (_selectedZoneFrom(_zones())?.deliveryFee ?? 0)
      : 0;

  String _symbol() =>
      ref
          .read(storeBrandingProvider(widget.slug))
          .valueOrNull
          ?.currencySymbol ??
      '₵';

  void _setOrderType(StoreOrderType t) {
    setState(() {
      _orderType = t;
      _fieldErrors.remove('address');
      if (t != StoreOrderType.delivery) {
        _fieldErrors.remove('zone');
        _zoneSearch.clear();
      }
    });
    OrderTypePref.save(t);
  }

  Future<void> _applyCoupon(StoreCartState cart) async {
    final code = _coupon.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _validatingCoupon = true;
      _couponError = null;
    });
    final fee = _deliveryFee();
    // Resolve each line's category from the cached menu tree so a
    // category-scoped coupon previews the same discount the server will charge
    // (MenuProduct carries no categoryId of its own).
    final menu = ref.read(storeMenuProvider(widget.slug)).valueOrNull;
    final categoryOf = <String, String>{};
    if (menu != null) {
      for (final c in menu.categories) {
        for (final p in c.products) {
          categoryOf[p.id] = c.id;
        }
      }
    }
    try {
      final res = await ref
          .read(storefrontRepositoryProvider)
          .validateCoupon(
            widget.slug,
            code: code,
            cartSubtotal: cart.subtotal,
            cartItemCount: cart.itemCount,
            cartProductIds: cart.lines.map((l) => l.product.id).toList(),
            cartCategoryIds: cart.lines
                .map((l) => categoryOf[l.product.id])
                .whereType<String>()
                .toSet()
                .toList(),
            cartItems: [
              for (final l in cart.lines)
                {
                  'productId': l.product.id,
                  'categoryId': categoryOf[l.product.id],
                  'lineTotal': l.lineTotal,
                  'quantity': l.quantity,
                },
            ],
            deliveryFee: fee > 0 ? fee : null,
          );
      if (!mounted) return;
      setState(() {
        if (res.valid) {
          _appliedCoupon = res;
          _couponError = null;
        } else {
          _appliedCoupon = null;
          _couponError = res.reason ?? 'That coupon isn\'t valid.';
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _couponError = e.message);
    } finally {
      if (mounted) setState(() => _validatingCoupon = false);
    }
  }

  void _removeCoupon() {
    setState(() {
      _appliedCoupon = null;
      _couponError = null;
      _coupon.clear();
    });
  }

  bool _validate() {
    _fieldErrors.clear();
    if (_name.text.trim().isEmpty) {
      _fieldErrors['name'] = 'Please enter your name';
    }
    if (_phone.text.trim().isEmpty) {
      _fieldErrors['phone'] = 'Please enter your phone number';
    }
    if (_orderType.needsAddress && _address.text.trim().isEmpty) {
      _fieldErrors['address'] = 'Please enter a delivery address';
    }
    if (_orderType == StoreOrderType.delivery) {
      final zones = _zones();
      if (zones.isNotEmpty) {
        final zone = _selectedZoneFrom(zones);
        if (zone == null) {
          _fieldErrors['zone'] = 'Please choose a delivery zone';
        } else if (zone.minOrderAmount > 0 &&
            ref.read(storeCartProvider).subtotal < zone.minOrderAmount) {
          _fieldErrors['zone'] =
              'Minimum order for ${zone.name} is ${_money(zone.minOrderAmount, _symbol())}';
        }
      }
    }
    setState(() {});
    return _fieldErrors.isEmpty;
  }

  Future<void> _placeOrder(StoreCartState cart, String payMethod) async {
    if (cart.isEmpty || !_validate()) return;
    // Terms of Service + Refund Policy gate: when the tenant has terms enabled,
    // the customer must tick "I agree" before we place the order. (The server
    // enforces this too.)
    final branding = ref.read(storeBrandingProvider(widget.slug)).valueOrNull;
    if (branding?.termsEnabled == true && !_acceptedTerms) {
      setState(() => _error =
          'Please accept the Terms of Service & Refund Policy to continue.');
      return;
    }
    setState(() {
      _placing = true;
      _error = null;
    });
    final repo = ref.read(storefrontRepositoryProvider);
    try {
      final order =
          _createdOrder ??
          await repo.createOrder(
            widget.slug,
            orderType: _orderType,
            name: _name.text.trim(),
            phone: _phone.text.trim(),
            address: _orderType.needsAddress ? _address.text.trim() : null,
            items: ref.read(storeCartProvider.notifier).toOrderLines(),
            notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
            couponCode: _appliedCoupon?.valid == true
                ? (_appliedCoupon!.code ?? _coupon.text.trim())
                : null,
            sessionId: ref.read(storeSessionIdProvider),
            deliveryZoneId: _orderType == StoreOrderType.delivery
                ? _selectedZoneFrom(_zones())?.id
                : null,
            paymentMethod: payMethod,
            termsAcceptedVersion:
                branding?.termsEnabled == true ? branding!.termsVersion : null,
          );
      _createdOrder = order;
      repo.trackEvent(
        widget.slug,
        'ORDER_PLACED',
        ref.read(storeSessionIdProvider),
      );

      if (payMethod == PayMethod.cash) {
        ref.read(storeCartProvider.notifier).clear();
        if (mounted) widget.onConfirmed(order);
        return;
      }

      // Paystack: order is created (PENDING); run the hosted checkout.
      if (!mounted) return;
      final res = await StorefrontPaystack.pay(
        context,
        ref,
        slug: widget.slug,
        orderId: order.orderId,
        amount: order.total,
      );
      if (!mounted) return;
      if (res.status == PaystackStatus.paid) {
        ref.read(storeCartProvider.notifier).clear();
        widget.onConfirmed(order);
      } else if (res.status == PaystackStatus.pendingWeb) {
        ref.read(storeCartProvider.notifier).clear();
        widget.onConfirmed(order, pendingPaymentReference: res.reference);
      } else if (res.status == PaystackStatus.cancelled) {
        setState(() {
          _placing = false;
          // Don't promise "pay on collection" any more: an unpaid online order
          // is held for 30 minutes and never reaches the shop, so there is no
          // counter to pay at. Paying here is the only way to confirm it.
          _error =
              'Payment was cancelled. Your order is held for 30 minutes — tap to pay again to confirm it.';
        });
      } else {
        setState(() {
          _placing = false;
          _error = res.error ?? 'Could not start payment. Please try again.';
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _placing = false;
          _error = e.message;
        });
      }
    }
  }

  String get _cashLabel => switch (_orderType) {
    StoreOrderType.delivery => 'Pay on delivery',
    StoreOrderType.pickup => 'Pay on pickup',
    StoreOrderType.dineIn => 'Pay at the counter',
  };

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(storeCartProvider);
    final branding = ref.watch(storeBrandingProvider(widget.slug)).valueOrNull;
    final symbol = branding?.currencySymbol ?? '₵';
    // The fulfilment types this store offers. Until branding loads (or for an older
    // server) show all three — the historical default. Never left empty: the server keeps
    // at least one on, but fall back defensively so the selector can't render blank.
    final offeredTypes = branding?.offeredOrderTypes ?? StoreOrderType.values;
    final offered = offeredTypes.isEmpty ? StoreOrderType.values : offeredTypes;
    // A returning customer's saved order type may now be switched off. Clamp the field to
    // an offered type once — post-frame, so we don't setState during build — so every read
    // of `_orderType` below, and in _validate() / _placeOrder() / _deliveryFee(), uses a
    // type the store actually offers. Mirrors how selectedMethod clamps the payment choice.
    if (!offered.contains(_orderType)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !offered.contains(_orderType)) _setOrderType(offered.first);
      });
    }
    // Payment modes are per fulfilment type: a store can require prepayment for delivery
    // and still let a dine-in customer pay cash at the counter. So these depend on the
    // order type currently selected, and change when the customer switches it.
    final canPayOnline = branding?.canPayOnlineFor(_orderType) ?? false;
    final canPayCash = branding?.canPayCashFor(_orderType) ?? true;
    // A real payment choice is offered only when both methods are open to this type.
    final bothAvailable = canPayCash && canPayOnline;
    // Nothing to pay with (online-only type whose Paystack keys aren't usable yet).
    // The server invariant makes this unreachable via settings, but a key can break
    // after the fact — so the checkout still has to say something honest.
    final noPaymentMethod = !canPayCash && !canPayOnline;
    // Clamp the user's pick to what's actually offered (no setState in build).
    final selectedMethod = bothAvailable
        ? _payMethod
        : (canPayOnline ? PayMethod.paystack : PayMethod.cash);
    final zones =
        ref.watch(storeDeliveryZonesProvider(widget.slug)).valueOrNull ??
        const <DeliveryZone>[];
    final showZones = _orderType == StoreOrderType.delivery && zones.isNotEmpty;
    final selectedZone = _selectedZoneFrom(zones);
    final deliveryFee = _orderType == StoreOrderType.delivery
        ? (selectedZone?.deliveryFee ?? 0)
        : 0.0;
    final goodsTotal =
        (cart.subtotal - _discount).clamp(0, double.infinity).toDouble() +
        deliveryFee;
    // Online processing fee — added only when the customer is paying online.
    final feePercent = branding?.onlineProcessingFeePercent ?? 0;
    final payingOnline = selectedMethod == PayMethod.paystack;
    final processingFee = (payingOnline && feePercent > 0)
        ? goodsTotal * feePercent / 100
        : 0.0;
    final total = goodsTotal + processingFee;

    if (cart.isEmpty) {
      return _EmptyCheckout(onBack: widget.onBack);
    }

    return Column(
      children: [
        _TopBar(title: 'Review & checkout', onBack: widget.onBack),
        Expanded(
          // Checkout is a form flow — cap it at a readable column on desktop
          // (mirrors the pre-order checkout's 560 cap).
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                children: [
                  // Only a real choice gets a selector. With one type offered it's forced
                  // (see the clamp above) and no control shows — mirrors how the payment
                  // card is hidden when only one method is available.
                  if (offered.length > 1) ...[
                    _OrderTypeSelector(
                      value: _orderType,
                      options: offered,
                      onChanged: _setOrderType,
                    ),
                    const SizedBox(height: 14),
                  ],
                  _linesCard(cart, symbol),
                  const SizedBox(height: 14),
                  _contactCard(),
                  if (showZones) ...[
                    const SizedBox(height: 14),
                    _zoneCard(zones, symbol),
                  ],
                  const SizedBox(height: 12),
                  _disclosure(
                    icon: Icons.sticky_note_2_outlined,
                    label: 'Add a note for the kitchen',
                    expanded: _showNotes,
                    onTap: () => setState(() => _showNotes = !_showNotes),
                    child: TextField(
                      controller: _notes,
                      maxLines: 2,
                      decoration: _input('Anything we should know?'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _disclosure(
                    icon: Icons.local_offer_outlined,
                    label: 'Have a coupon?',
                    expanded: _showCoupon,
                    onTap: () => setState(() => _showCoupon = !_showCoupon),
                    child: _couponField(cart, symbol),
                  ),
                  const SizedBox(height: 14),
                  // Show the picker only when both methods are on (a real choice). With
                  // just one method it's forced (see selectedMethod) and no card shows —
                  // preserving today's "online off → cash, no card" behaviour.
                  if (bothAvailable) _paymentCard(),
                  if (bothAvailable) const SizedBox(height: 14),
                  if (noPaymentMethod) _noPaymentNotice(),
                  if (noPaymentMethod) const SizedBox(height: 14),
                  _summaryCard(
                    cart,
                    symbol,
                    total,
                    deliveryFee,
                    _orderType == StoreOrderType.delivery
                        ? selectedZone?.name
                        : null,
                    processingFee,
                    feePercent,
                  ),
                  if (branding?.termsEnabled == true) ...[
                    const SizedBox(height: 12),
                    TermsConsentRow(
                      accepted: _acceptedTerms,
                      onChanged: (v) => setState(() => _acceptedTerms = v),
                      onView: () => showTermsPolicySheet(
                        context,
                        text: branding?.termsText ?? '',
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: Sf.body(13.5, color: Sf.danger)),
                  ],
                ],
              ),
            ),
          ),
        ),
        _ctaBar(cart, symbol, total, selectedMethod, !noPaymentMethod),
      ],
    );
  }

  // ---- sections ----

  Widget _linesCard(StoreCartState cart, String symbol) {
    return SfCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        children: [
          for (final line in cart.lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          line.product.name,
                          style: Sf.body(14.5, weight: FontWeight.w600),
                        ),
                        if (line.modifierLabel != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              line.modifierLabel!,
                              style: Sf.body(11.5, color: Sf.ink400),
                            ),
                          ),
                        if (line.notes != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              'Note: ${line.notes}',
                              style: Sf.body(11.5, color: Sf.ink600),
                            ),
                          ),
                      ],
                    ),
                  ),
                  _Stepper(
                    quantity: line.quantity,
                    onMinus: () => ref
                        .read(storeCartProvider.notifier)
                        .decrementSig(line.signature),
                    onPlus: () => ref
                        .read(storeCartProvider.notifier)
                        .incrementSig(line.signature),
                  ),
                  const SizedBox(width: 12),
                  // Intrinsic width — a fixed 58px box wrapped "GH₵500.00"
                  // onto two lines.
                  SfPriceText(line.lineTotal, symbol: symbol, size: 15),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _contactCard() {
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _field('Your name', _name, hint: 'e.g. Ama Mensah', errorKey: 'name'),
          const SizedBox(height: 12),
          _field(
            'Phone number',
            _phone,
            hint: '024 000 0000',
            keyboard: TextInputType.phone,
            errorKey: 'phone',
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: _orderType.needsAddress
                ? Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _field(
                      'Delivery address',
                      _address,
                      hint: 'House · area · landmark',
                      maxLines: 2,
                      errorKey: 'address',
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String? hint,
    TextInputType? keyboard,
    int maxLines = 1,
    String? errorKey,
  }) {
    final error = errorKey == null ? null : _fieldErrors[errorKey];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label.toUpperCase(), style: Sf.label(11.5)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          keyboardType: keyboard,
          maxLines: maxLines,
          style: Sf.body(15),
          decoration: _input(hint, hasError: error != null),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(error, style: Sf.body(12, color: Sf.danger)),
          ),
      ],
    );
  }

  InputDecoration _input(String? hint, {bool hasError = false}) {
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
        borderSide: BorderSide(color: hasError ? Sf.danger : Sf.cream200),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        borderSide: BorderSide(
          color: hasError ? Sf.danger : brand.brand400,
          width: 1.5,
        ),
      ),
    );
  }

  Widget _disclosure({
    required IconData icon,
    required String label,
    required bool expanded,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return Column(
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Sf.cream300, style: BorderStyle.solid),
            ),
            child: Row(
              children: [
                Icon(icon, size: 19, color: Sf.ink600),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    label,
                    style: Sf.body(
                      14,
                      weight: FontWeight.w600,
                      color: Sf.ink600,
                    ),
                  ),
                ),
                Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: Sf.ink400,
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: expanded
              ? Padding(padding: const EdgeInsets.only(top: 10), child: child)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  Widget _couponField(StoreCartState cart, String symbol) {
    final brand = BrandScope.of(context);
    if (_appliedCoupon?.valid == true) {
      final c = _appliedCoupon!;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Sf.sage50,
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          border: Border.all(color: const Color(0xFFD3E3D6)),
        ),
        child: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: Sf.sage600, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${c.code ?? 'Coupon'} applied · −${_money(_discount, symbol)}',
                style: Sf.body(
                  13.5,
                  weight: FontWeight.w600,
                  color: Sf.sage700,
                ),
              ),
            ),
            InkWell(
              onTap: _removeCoupon,
              child: const Icon(
                Icons.close_rounded,
                size: 18,
                color: Sf.ink400,
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _coupon,
                textCapitalization: TextCapitalization.characters,
                style: Sf.body(14.5, weight: FontWeight.w600),
                decoration: _input('COUPON CODE'),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 44,
              child: OutlinedButton(
                onPressed: _validatingCoupon ? null : () => _applyCoupon(cart),
                style: OutlinedButton.styleFrom(
                  foregroundColor: brand.brand600,
                  side: BorderSide(color: brand.brand400),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(Sf.radiusInput),
                  ),
                ),
                child: _validatingCoupon
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        'Apply',
                        style: Sf.body(
                          14,
                          weight: FontWeight.w700,
                          color: brand.brand600,
                        ),
                      ),
              ),
            ),
          ],
        ),
        if (_couponError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_couponError!, style: Sf.body(12, color: Sf.danger)),
          ),
      ],
    );
  }

  /// Above this many zones the picker gets a search box + capped scroll
  /// (a flat radio list of ~100 destinations is an unusable scroll).
  static const _zoneSearchThreshold = 8;

  Widget _zoneCard(List<DeliveryZone> zones, String symbol) {
    final brand = BrandScope.of(context);
    final error = _fieldErrors['zone'];
    final searchable = zones.length > _zoneSearchThreshold;
    final query = _zoneSearch.text.trim().toLowerCase();
    final visible = searchable && query.isNotEmpty
        ? zones
              .where(
                (z) =>
                    z.name.toLowerCase().contains(query) ||
                    z.areas.any((a) => a.toLowerCase().contains(query)),
              )
              .toList()
        : zones;

    Widget optionList = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _zoneOption(visible[i], symbol, brand),
        ],
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No area matches “${_zoneSearch.text.trim()}”.',
              style: Sf.body(12.5, color: Sf.ink400),
            ),
          ),
      ],
    );
    if (searchable) {
      optionList = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(child: optionList),
      );
    }

    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.local_shipping_outlined,
                size: 18,
                color: Sf.ink600,
              ),
              const SizedBox(width: 8),
              Text('DELIVERY ZONE', style: Sf.label(11.5)),
            ],
          ),
          const SizedBox(height: 12),
          if (searchable) ...[
            TextField(
              controller: _zoneSearch,
              onChanged: (_) => setState(() {}),
              style: Sf.body(14.5),
              decoration: _input('Search your area…').copyWith(
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: Sf.ink400,
                ),
                suffixIcon: _zoneSearch.text.isEmpty
                    ? null
                    : InkWell(
                        onTap: () => setState(() => _zoneSearch.clear()),
                        child: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: Sf.ink400,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          optionList,
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error, style: Sf.body(12, color: Sf.danger)),
            ),
        ],
      ),
    );
  }

  Widget _zoneOption(DeliveryZone zone, String symbol, BrandPalette brand) {
    final selected = zone.id == _selectedZoneId;
    final bits = <String>[
      if (zone.areas.isNotEmpty) zone.areas.join(', '),
      if (zone.minOrderAmount > 0) 'Min ${_money(zone.minOrderAmount, symbol)}',
      if (zone.estimatedTime > 0) '~${zone.estimatedTime} min',
    ];
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() {
        _selectedZoneId = zone.id;
        _fieldErrors.remove('zone');
      }),
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: selected ? brand.brand50 : Sf.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? brand.brand500 : Sf.cream200,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zone.name,
                    style: Sf.body(14.5, weight: FontWeight.w600),
                  ),
                  if (bits.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        bits.join(' · '),
                        style: Sf.body(11.5, color: Sf.ink400),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              zone.deliveryFee > 0 ? _money(zone.deliveryFee, symbol) : 'Free',
              style: Sf.body(
                14,
                weight: FontWeight.w700,
                color: brand.brand700,
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? brand.brand500 : Sf.cream300,
                  width: 2,
                ),
                color: selected ? brand.brand500 : Colors.transparent,
              ),
              child: selected
                  ? const Icon(Icons.circle, size: 8, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _paymentCard() {
    return Column(
      children: [
        _payOption(
          selected: _payMethod == PayMethod.cash,
          icon: Icons.payments_outlined,
          title: _cashLabel,
          subtitle: 'Cash / mobile money on collection',
          onTap: () => setState(() => _payMethod = PayMethod.cash),
        ),
        const SizedBox(height: 10),
        _payOption(
          selected: _payMethod == PayMethod.paystack,
          icon: Icons.bolt_rounded,
          title: 'Pay now',
          subtitle: 'Mobile money / card',
          onTap: () => setState(() => _payMethod = PayMethod.paystack),
        ),
      ],
    );
  }

  /// Shown when the tenant offers no usable payment method (online-only but the
  /// Paystack keys aren't ready yet). Ordering is blocked via the disabled CTA.
  Widget _noPaymentNotice() {
    return SfCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 20, color: Sf.ink400),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Online payment is being set up for this store. Please check back '
              'soon to place your order.',
              style: Sf.body(13, color: Sf.ink600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _payOption({
    required bool selected,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final brand = BrandScope.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? brand.brand50 : Sf.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? brand.brand500 : Sf.cream200,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: selected ? Sf.surface : Sf.cream100,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: brand.brand600, size: 20),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Sf.body(14.5, weight: FontWeight.w600)),
                  Text(subtitle, style: Sf.body(12, color: Sf.ink400)),
                ],
              ),
            ),
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? brand.brand500 : Sf.cream300,
                  width: 2,
                ),
                color: selected ? brand.brand500 : Colors.transparent,
              ),
              child: selected
                  ? const Icon(Icons.circle, size: 8, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(
    StoreCartState cart,
    String symbol,
    double total,
    double deliveryFee,
    String? zoneName,
    double processingFee,
    double feePercent,
  ) {
    final feeLabel = feePercent > 0
        ? 'Online processing fee (${_trimPct(feePercent)}%)'
        : 'Online processing fee';
    return SfCard(
      child: Column(
        children: [
          _summaryRow('Subtotal', _money(cart.subtotal, symbol)),
          if (_discount > 0)
            _summaryRow(
              'Discount',
              '−${_money(_discount, symbol)}',
              color: Sf.sage700,
            ),
          if (deliveryFee > 0)
            _summaryRow(
              zoneName != null ? 'Delivery · $zoneName' : 'Delivery',
              _money(deliveryFee, symbol),
            ),
          if (processingFee > 0)
            _summaryRow(feeLabel, _money(processingFee, symbol)),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, color: Sf.cream100),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Total', style: Sf.body(15, weight: FontWeight.w600)),
              SfPriceText(total, symbol: symbol, size: 22),
            ],
          ),
          if (processingFee > 0) ...[
            const SizedBox(height: 8),
            Text(
              'A ${_trimPct(feePercent)}% online processing fee is added when paying online.',
              style: Sf.body(11.5, color: Sf.ink600),
            ),
          ],
        ],
      ),
    );
  }

  /// Render a percent without a trailing ".0" (1.0 → "1", 1.5 → "1.5").
  String _trimPct(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  Widget _summaryRow(String label, String value, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: Sf.body(14, color: Sf.ink600)),
        Text(
          value,
          style: Sf.body(
            14,
            weight: FontWeight.w600,
            color: color ?? Sf.ink900,
          ),
        ),
      ],
    ),
  );

  Widget _ctaBar(
    StoreCartState cart,
    String symbol,
    double total,
    String payMethod,
    bool canOrder,
  ) {
    final paying = payMethod == PayMethod.paystack;
    return Container(
      padding: EdgeInsets.fromLTRB(
        18,
        12,
        18,
        12 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: const BoxDecoration(
        color: Sf.cream50,
        border: Border(top: BorderSide(color: Sf.cream200)),
      ),
      // Bar background spans the viewport; the button matches the 560-cap
      // content column above (560 − 18px padding each side).
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 524),
          child: SfPrimaryButton(
            label: !canOrder
                ? 'Ordering unavailable'
                : paying
                ? 'Pay & place order · ${_money(total, symbol)}'
                : 'Place order · ${_money(total, symbol)}',
            loading: _placing,
            onPressed: canOrder ? () => _placeOrder(cart, payMethod) : null,
          ),
        ),
      ),
    );
  }

  String _money(num v, String symbol) => '$symbol${v.toStringAsFixed(2)}';
}

// ---------------------------------------------------------------------------
// Small private widgets
// ---------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  const _TopBar({required this.title, required this.onBack});
  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
    // 524 = the checkout column's inner width, so the back chip and title
    // line up with the cards below on desktop.
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 524),
        child: Row(
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onBack,
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Sf.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Sf.cream200),
                ),
                child: const Icon(Icons.chevron_left_rounded, color: Sf.ink700),
              ),
            ),
            const SizedBox(width: 12),
            Text(title, style: Sf.display(18)),
          ],
        ),
      ),
    ),
  );
}

class _OrderTypeSelector extends StatelessWidget {
  const _OrderTypeSelector({
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final StoreOrderType value;

  /// The fulfilment types the store offers — only these get a segment. The caller hides
  /// the whole selector when there is a single option, so this always has at least two.
  final List<StoreOrderType> options;
  final ValueChanged<StoreOrderType> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Sf.cream100,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Sf.cream200),
      ),
      child: Row(
        children: [
          for (final t in options)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(t),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(
                    color: value == t ? Sf.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: value == t ? Sf.warmShadow : null,
                  ),
                  child: Text(
                    t.label,
                    textAlign: TextAlign.center,
                    style: Sf.body(
                      14,
                      weight: FontWeight.w600,
                      color: value == t ? Sf.ink900 : Sf.ink600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.quantity,
    required this.onMinus,
    required this.onPlus,
  });
  final int quantity;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      decoration: BoxDecoration(
        color: brand.brand50,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFF1D6B3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _btn(Icons.remove_rounded, onMinus, brand),
          SizedBox(
            width: 24,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: Sf.body(
                14,
                weight: FontWeight.w700,
                color: brand.brand700,
              ),
            ),
          ),
          _btn(Icons.add_rounded, onPlus, brand),
        ],
      ),
    );
  }

  Widget _btn(IconData icon, VoidCallback onTap, BrandPalette brand) => InkWell(
    onTap: onTap,
    child: SizedBox(
      width: 30,
      height: 32,
      child: Icon(icon, size: 18, color: brand.brand700),
    ),
  );
}

class _EmptyCheckout extends StatelessWidget {
  const _EmptyCheckout({required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.shopping_basket_outlined,
            size: 48,
            color: Sf.ink400,
          ),
          const SizedBox(height: 14),
          Text('Your cart is empty', style: Sf.display(20)),
          const SizedBox(height: 6),
          Text(
            'Add a few items to get started.',
            style: Sf.body(14, color: Sf.ink600),
          ),
          const SizedBox(height: 20),
          SfPrimaryButton(label: 'Browse the menu', onPressed: onBack),
        ],
      ),
    ),
  );
}
