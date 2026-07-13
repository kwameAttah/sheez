import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/utils/formatters.dart';
import '../../application/storefront_providers.dart';
import '../../data/storefront_models.dart';
import '../../data/storefront_repository.dart';
import '../paystack_pay.dart';
import '../storefront_theme.dart';
import '../storefront_widgets.dart';
import 'gift_flow.dart';
import 'gift_widgets.dart';

/// Step 3 — CHECKOUT. A single scrollable screen capturing sender, receiver,
/// gift message, occasion, delivery date, an optional coupon, and the payment
/// method, then placing the gift order (and running Paystack when chosen).
/// Mirrors `GiftCheckoutView.tsx`, adapted for the warm Flutter system.
class GiftCheckout extends ConsumerStatefulWidget {
  const GiftCheckout({
    super.key,
    required this.slug,
    required this.lines,
    required this.subtotal,
    required this.onBack,
    required this.onPlaced,
  });

  final String slug;
  final List<GiftCartLine> lines;
  final double subtotal;
  final VoidCallback onBack;

  /// Called with the created order + the gift detail to echo on confirmation;
  /// [pendingPaymentReference] is set when a web Paystack checkout was opened and
  /// payment is still pending verification.
  final void Function(
    GiftOrderResponse order,
    PlacedGiftDetail detail, {
    String? pendingPaymentReference,
  }) onPlaced;

  @override
  ConsumerState<GiftCheckout> createState() => _GiftCheckoutState();
}

/// Common occasions offered in addition to whatever the selected packages carry
/// (mirrors `OCCASION_OPTIONS` in the React checkout).
const _commonOccasions = <String>[
  'Birthday',
  'Anniversary',
  'Valentine',
  'Thank You',
  'Congratulations',
  'Get Well',
  'Wedding',
];

class _GiftCheckoutState extends ConsumerState<GiftCheckout> {
  final _senderName = TextEditingController();
  final _senderPhone = TextEditingController();
  final _receiverName = TextEditingController();
  final _receiverPhone = TextEditingController();
  final _receiverAddress = TextEditingController();
  final _cardMessage = TextEditingController();
  final _couponCode = TextEditingController();

  /// Inline per-field errors (keyed by field name), populated on submit.
  final Map<String, String> _errors = {};

  String? _occasion;
  String? _deliveryDate; // ISO yyyy-MM-dd
  bool _showCoupon = false;

  /// Payment method — defaults to cash; only switchable when the store can take
  /// online payments.
  String _paymentMethod = PayMethod.cash;

  // Coupon validation state.
  bool _validatingCoupon = false;
  CouponValidationResult? _coupon;
  String? _couponError;

  bool _placing = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _cardMessage.addListener(_onCardMessageChanged);
  }

  @override
  void dispose() {
    _cardMessage.removeListener(_onCardMessageChanged);
    _senderName.dispose();
    _senderPhone.dispose();
    _receiverName.dispose();
    _receiverPhone.dispose();
    _receiverAddress.dispose();
    _cardMessage.dispose();
    _couponCode.dispose();
    super.dispose();
  }

  /// Drives the card-message character counter.
  void _onCardMessageChanged() => setState(() {});

  /// Union of common occasions + every occasion attached to the packages in the
  /// cart, de-duplicated and stable-ordered (common first, then extras).
  List<String> get _occasionOptions {
    final seen = <String>{..._commonOccasions};
    final extras = <String>[];
    for (final line in widget.lines) {
      for (final o in line.package.occasions) {
        if (seen.add(o)) extras.add(o);
      }
    }
    return [..._commonOccasions, ...extras];
  }

  /// The discount the validated coupon applies to this order (0 when none).
  double get _discount => (_coupon?.valid ?? false)
      ? (_coupon?.discountAmount ?? 0).clamp(0, widget.subtotal).toDouble()
      : 0;

  double get _total => (widget.subtotal - _discount).clamp(0, double.infinity);

  // ---- coupon ---------------------------------------------------------------

  Future<void> _applyCoupon() async {
    final code = _couponCode.text.trim();
    if (code.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _validatingCoupon = true;
      _couponError = null;
      _coupon = null;
    });
    try {
      final result = await ref.read(storefrontRepositoryProvider).validateCoupon(
            widget.slug,
            code: code,
            cartSubtotal: widget.subtotal,
            cartItemCount:
                widget.lines.fold<int>(0, (s, l) => s + l.quantity),
          );
      if (!mounted) return;
      setState(() {
        if (result.valid) {
          _coupon = result;
          _couponError = null;
        } else {
          _coupon = null;
          _couponError = result.reason ?? 'This coupon is not valid.';
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _couponError = e.message);
    } finally {
      if (mounted) setState(() => _validatingCoupon = false);
    }
  }

  // ---- delivery date --------------------------------------------------------

  Future<void> _pickDeliveryDate() async {
    final brand = BrandScope.of(context);
    final now = DateTime.now();
    final initial = _deliveryDate != null
        ? (DateTime.tryParse(_deliveryDate!) ?? now)
        : now.add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(now) ? now : initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: ColorScheme.light(
            primary: brand.brand500,
            onPrimary: Colors.white,
            onSurface: Sf.ink900,
          ),
        ),
        child: child!,
      ),
    );
    if (picked == null) return;
    setState(() {
      // Store as ISO yyyy-MM-dd (date only).
      _deliveryDate =
          '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    });
  }

  // ---- validation + submit --------------------------------------------------

  /// Loose phone check matching the React form (8+ phone-ish characters).
  bool _looksLikePhone(String v) =>
      RegExp(r'^[\d\s\-+()]{8,}$').hasMatch(v.trim());

  bool _validate() {
    final errors = <String, String>{};
    if (_senderName.text.trim().isEmpty) {
      errors['senderName'] = 'Sender name is required';
    }
    if (_senderPhone.text.trim().isEmpty) {
      errors['senderPhone'] = 'Sender phone is required';
    } else if (!_looksLikePhone(_senderPhone.text)) {
      errors['senderPhone'] = 'Enter a valid phone number';
    }
    if (_receiverName.text.trim().isEmpty) {
      errors['receiverName'] = "Receiver's name is required";
    }
    if (_receiverPhone.text.trim().isEmpty) {
      errors['receiverPhone'] = "Receiver's phone is required";
    } else if (!_looksLikePhone(_receiverPhone.text)) {
      errors['receiverPhone'] = 'Enter a valid phone number';
    }
    if (_receiverAddress.text.trim().isEmpty) {
      errors['receiverAddress'] = 'Delivery address is required';
    }
    setState(() => _errors
      ..clear()
      ..addAll(errors));
    return errors.isEmpty;
  }

  /// [payMethod] is the CLAMPED choice from build(), not the raw `_paymentMethod` —
  /// this screen used to submit whatever radio happened to be selected, including a
  /// cash option it rendered even for stores that accept no cash at all.
  Future<void> _placeOrder(String payMethod) async {
    FocusScope.of(context).unfocus();
    setState(() => _submitError = null);
    if (!_validate()) return;

    setState(() => _placing = true);
    final repo = ref.read(storefrontRepositoryProvider);
    final detail = PlacedGiftDetail(
      senderName: _senderName.text.trim(),
      receiverName: _receiverName.text.trim(),
      occasion: _occasion,
    );

    try {
      final order = await repo.createGiftOrder(
        widget.slug,
        packages: [
          for (final line in widget.lines)
            (giftPackageId: line.package.id, quantity: line.quantity),
        ],
        senderName: _senderName.text.trim(),
        senderPhone: _senderPhone.text.trim(),
        receiverName: _receiverName.text.trim(),
        receiverPhone: _receiverPhone.text.trim(),
        receiverAddress: _receiverAddress.text.trim(),
        cardMessage: _cardMessage.text.trim().isEmpty ? null : _cardMessage.text.trim(),
        occasion: _occasion,
        deliveryDate: _deliveryDate,
        couponCode: (_coupon?.valid ?? false) ? _coupon?.code : null,
        sessionId: ref.read(storeSessionIdProvider),
        paymentMethod: payMethod,
      );

      if (!mounted) return;

      if (payMethod == PayMethod.paystack) {
        final result = await StorefrontPaystack.pay(
          context,
          ref,
          slug: widget.slug,
          orderId: order.orderId,
          amount: order.total,
        );
        if (!mounted) return;
        switch (result.status) {
          case PaystackStatus.paid:
            widget.onPlaced(order, detail);
          case PaystackStatus.pendingWeb:
            widget.onPlaced(order, detail,
                pendingPaymentReference: result.reference);
          case PaystackStatus.cancelled:
            setState(() {
              _placing = false;
              _submitError =
                  'Payment was cancelled. Your gift order is held for 30 minutes — pay to confirm it.';
            });
          case PaystackStatus.failed:
            setState(() {
              _placing = false;
              _submitError = result.error ?? 'Payment could not be started.';
            });
        }
        return;
      }

      // Cash: straight to the confirmation.
      widget.onPlaced(order, detail);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _placing = false;
        _submitError = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _placing = false;
        _submitError = 'Something went wrong. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final branding = ref.watch(storeBrandingProvider(widget.slug)).maybeWhen(
          data: (b) => b,
          orElse: () => null,
        );
    final symbol = branding?.currencySymbol ?? '₵';
    // A gift always ships to the receiver's address, so it pays by DELIVERY's rules —
    // the same type the server checks it against.
    //
    // This screen used to read canPayOnline and NOTHING ELSE: it rendered a "Pay on
    // delivery" option unconditionally, and defaulted to it. A store with cash switched
    // off therefore showed its gift customers a payment method it could not accept, and
    // the order died on the server's backstop with a hard 400.
    final canPayOnline = branding?.canPayOnlineFor(StoreOrderType.delivery) ?? false;
    final canPayCash = branding?.canPayCashFor(StoreOrderType.delivery) ?? true;
    final bothAvailable = canPayOnline && canPayCash;
    final noPaymentMethod = !canPayOnline && !canPayCash;
    // Clamp to what is actually on offer (no setState in build), exactly as the main
    // checkout does.
    final selectedMethod = bothAvailable
        ? _paymentMethod
        : (canPayOnline ? PayMethod.paystack : PayMethod.cash);

    final payLabel = selectedMethod == PayMethod.paystack
        ? 'Pay & place gift order'
        : 'Place gift order';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: GiftBackLink(label: 'Back to cart', onTap: widget.onBack),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              Text('Gift checkout', style: Sf.display(24)),
              const SizedBox(height: 4),
              Text(
                'Tell us who it is from and where it is going.',
                style: Sf.body(13.5, color: Sf.ink600, height: 1.4),
              ),
              const SizedBox(height: 16),

              if (_submitError != null) ...[
                _ErrorBanner(message: _submitError!),
                const SizedBox(height: 14),
              ],

              // 1. Sender
              SfCard(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const GiftSectionTitle('From you', icon: Icons.person_rounded),
                    const SizedBox(height: 14),
                    GiftField(
                      label: 'Your name',
                      controller: _senderName,
                      hint: 'Full name',
                      icon: Icons.person_outline_rounded,
                      textCapitalization: TextCapitalization.words,
                      error: _errors['senderName'],
                    ),
                    const SizedBox(height: 14),
                    GiftField(
                      label: 'Your phone',
                      controller: _senderPhone,
                      hint: 'Phone number',
                      icon: Icons.phone_outlined,
                      keyboardType: TextInputType.phone,
                      error: _errors['senderPhone'],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2. Receiver
              SfCard(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const GiftSectionTitle('To the lucky one',
                        icon: Icons.redeem_rounded),
                    const SizedBox(height: 14),
                    GiftField(
                      label: "Receiver's name",
                      controller: _receiverName,
                      hint: 'Full name',
                      icon: Icons.person_outline_rounded,
                      textCapitalization: TextCapitalization.words,
                      error: _errors['receiverName'],
                    ),
                    const SizedBox(height: 14),
                    GiftField(
                      label: "Receiver's phone",
                      controller: _receiverPhone,
                      hint: 'Phone number',
                      icon: Icons.phone_outlined,
                      keyboardType: TextInputType.phone,
                      error: _errors['receiverPhone'],
                    ),
                    const SizedBox(height: 14),
                    GiftField(
                      label: 'Delivery address',
                      controller: _receiverAddress,
                      hint: 'Where should we deliver the gift?',
                      icon: Icons.location_on_outlined,
                      maxLines: 3,
                      textCapitalization: TextCapitalization.sentences,
                      error: _errors['receiverAddress'],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 3. Gift message / occasion / date
              SfCard(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const GiftSectionTitle('Make it personal',
                        icon: Icons.auto_awesome_rounded),
                    const SizedBox(height: 14),
                    GiftField(
                      label: 'Card message (optional)',
                      controller: _cardMessage,
                      hint: 'Write a short note for the gift card…',
                      icon: Icons.edit_note_rounded,
                      maxLines: 3,
                      maxLength: 500,
                      textCapitalization: TextCapitalization.sentences,
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '${_cardMessage.text.characters.length}/500',
                        style: Sf.body(11.5, color: Sf.ink400),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text('OCCASION (OPTIONAL)', style: Sf.label(11.5)),
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final o in _occasionOptions)
                          GiftChoiceChip(
                            label: o,
                            selected: _occasion == o,
                            onTap: () => setState(
                                () => _occasion = _occasion == o ? null : o),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text('PREFERRED DELIVERY DATE (OPTIONAL)', style: Sf.label(11.5)),
                    const SizedBox(height: 9),
                    _dateRow(),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 4. Coupon
              _couponCard(symbol, brand),
              const SizedBox(height: 14),

              // 5. Summary
              _summaryCard(symbol, brand),
              const SizedBox(height: 14),

              // 6. Payment method — only offer a choice when both are actually open.
              // With one method it's forced (see selectedMethod) and no picker shows;
              // with none, ordering is disabled rather than sent to a certain 400.
              if (bothAvailable) ...[
                _paymentCard(),
                const SizedBox(height: 14),
              ] else if (canPayCash) ...[
                _cashOnlyNote(),
                const SizedBox(height: 14),
              ] else if (noPaymentMethod) ...[
                _noPaymentNote(),
                const SizedBox(height: 14),
              ],

              const SizedBox(height: 4),
              SfPrimaryButton(
                label: noPaymentMethod ? 'Ordering unavailable' : payLabel,
                loading: _placing,
                onPressed: (_placing || noPaymentMethod)
                    ? null
                    : () => _placeOrder(selectedMethod),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dateRow() {
    final hasDate = _deliveryDate != null;
    final parsed = hasDate ? DateTime.tryParse(_deliveryDate!) : null;
    final label = parsed != null ? Formatters.date(parsed) : 'Any time';
    return Row(
      children: [
        Expanded(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(Sf.radiusInput),
              onTap: _pickDeliveryDate,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                decoration: BoxDecoration(
                  color: Sf.cream50,
                  borderRadius: BorderRadius.circular(Sf.radiusInput),
                  border: Border.all(color: Sf.cream200, width: 1.5),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.calendar_today_rounded, size: 16, color: Sf.ink400),
                    const SizedBox(width: 10),
                    Text(
                      label,
                      style: Sf.body(
                        14.5,
                        color: hasDate ? Sf.ink900 : Sf.ink400,
                        weight: hasDate ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (hasDate) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => setState(() => _deliveryDate = null),
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(Icons.close_rounded, size: 18, color: Sf.ink400),
            ),
          ),
        ],
      ],
    );
  }

  Widget _couponCard(String symbol, BrandPalette brand) {
    final applied = _coupon?.valid ?? false;
    return SfCard(
      padding: const EdgeInsets.all(16),
      child: !_showCoupon && !applied
          ? Center(
              child: GestureDetector(
                onTap: () => setState(() => _showCoupon = true),
                behavior: HitTestBehavior.opaque,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.local_offer_outlined, size: 17, color: brand.brand600),
                    const SizedBox(width: 8),
                    Text(
                      'Have a coupon code?',
                      style: Sf.body(14, weight: FontWeight.w600, color: brand.brand600),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('COUPON CODE', style: Sf.label(11.5)),
                const SizedBox(height: 9),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _couponCode,
                        textCapitalization: TextCapitalization.characters,
                        inputFormatters: [UpperCaseTextFormatter()],
                        enabled: !applied,
                        onChanged: (_) => setState(() {}),
                        style: Sf.body(14.5, weight: FontWeight.w600, color: Sf.ink900),
                        cursorColor: brand.brand500,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Enter code',
                          hintStyle: Sf.body(14.5, color: Sf.ink400),
                          filled: true,
                          fillColor: Sf.cream50,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Sf.radiusInput),
                            borderSide: const BorderSide(color: Sf.cream200, width: 1.5),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Sf.radiusInput),
                            borderSide: BorderSide(color: brand.brand500, width: 2),
                          ),
                          disabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Sf.radiusInput),
                            borderSide: const BorderSide(color: Sf.cream200, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _couponActionButton(applied),
                  ],
                ),
                if (_couponError != null) ...[
                  const SizedBox(height: 8),
                  Text(_couponError!, style: Sf.body(12.5, color: Sf.danger)),
                ],
                if (applied) ...[
                  const SizedBox(height: 10),
                  _couponApplied(symbol),
                ],
              ],
            ),
    );
  }

  Widget _couponActionButton(bool applied) {
    if (applied) {
      return _SecondaryButton(
        label: 'Remove',
        onTap: () => setState(() {
          _coupon = null;
          _couponError = null;
          _couponCode.clear();
        }),
      );
    }
    return _SecondaryButton(
      label: 'Apply',
      loading: _validatingCoupon,
      onTap: _couponCode.text.trim().isEmpty || _validatingCoupon
          ? null
          : _applyCoupon,
    );
  }

  Widget _couponApplied(String symbol) {
    final c = _coupon!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Sf.sage50,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.verified_rounded, size: 18, color: Sf.sage600),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${c.code ?? 'Coupon'} applied',
              style: Sf.body(13.5, weight: FontWeight.w600, color: Sf.sage700),
            ),
          ),
          if (_discount > 0)
            Text(
              '-${Formatters.money(_discount, symbol: symbol)}',
              style: Sf.body(13.5, weight: FontWeight.w700, color: Sf.sage700),
            ),
        ],
      ),
    );
  }

  Widget _summaryCard(String symbol, BrandPalette brand) {
    return SfCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const GiftSectionTitle('Order summary', icon: Icons.receipt_long_rounded),
          const SizedBox(height: 14),
          for (final line in widget.lines) ...[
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
                    '${line.quantity}',
                    style: Sf.body(11.5, weight: FontWeight.w700, color: Sf.ink700),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    line.package.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.body(14, color: Sf.ink700),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  Formatters.money(line.lineTotal, symbol: symbol),
                  style: Sf.body(14, weight: FontWeight.w600, color: Sf.ink900),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          const Divider(color: Sf.cream200, height: 18),
          Row(
            children: [
              Text('Subtotal', style: Sf.body(14, color: Sf.ink600)),
              const Spacer(),
              Text(
                Formatters.money(widget.subtotal, symbol: symbol),
                style: Sf.body(14, weight: FontWeight.w600, color: Sf.ink900),
              ),
            ],
          ),
          if (_discount > 0) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Discount', style: Sf.body(14, color: Sf.sage700)),
                const Spacer(),
                Text(
                  '-${Formatters.money(_discount, symbol: symbol)}',
                  style: Sf.body(14, weight: FontWeight.w600, color: Sf.sage700),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('Total', style: Sf.display(17)),
              const Spacer(),
              SfPriceText(_total, symbol: symbol, size: 24, color: brand.brand600),
            ],
          ),
        ],
      ),
    );
  }

  Widget _paymentCard() {
    return SfCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const GiftSectionTitle('Payment', icon: Icons.account_balance_wallet_rounded),
          const SizedBox(height: 14),
          _PaymentOption(
            title: 'Pay on delivery',
            subtitle: 'Settle in cash when the gift arrives.',
            icon: Icons.payments_outlined,
            selected: _paymentMethod == PayMethod.cash,
            onTap: () => setState(() => _paymentMethod = PayMethod.cash),
          ),
          const SizedBox(height: 10),
          _PaymentOption(
            title: 'Pay now',
            subtitle: 'Mobile Money or card via Paystack.',
            icon: Icons.lock_rounded,
            selected: _paymentMethod == PayMethod.paystack,
            onTap: () => setState(() => _paymentMethod = PayMethod.paystack),
          ),
        ],
      ),
    );
  }

  /// Neither method is available — the store has cash off and its online payments are
  /// not usable. Say so, and disable ordering, rather than take an order that cannot
  /// be paid for.
  Widget _noPaymentNote() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Sf.danger.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: Sf.danger.withValues(alpha: 0.2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline_rounded, size: 18, color: Sf.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'This store cannot take gift payments right now. Please try again later '
              'or contact the store directly.',
              style: Sf.body(12.5, color: Sf.ink600, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cashOnlyNote() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Sf.plum50,
        borderRadius: BorderRadius.circular(Sf.radiusInput),
      ),
      child: Row(
        children: [
          const GiftGlyph(icon: Icons.payments_outlined, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Pay on delivery',
                    style: Sf.body(14.5, weight: FontWeight.w700, color: Sf.ink900)),
                const SizedBox(height: 2),
                Text(
                  'This store takes cash on delivery for gifts.',
                  style: Sf.body(12.5, color: Sf.ink600, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Local checkout widgets
// ---------------------------------------------------------------------------

/// Selectable payment row with a plum-accent radio.
class _PaymentOption extends StatelessWidget {
  const _PaymentOption({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            color: selected ? Sf.plum50 : Sf.cream50,
            borderRadius: BorderRadius.circular(Sf.radiusInput),
            border: Border.all(
              color: selected ? Sf.plum500 : Sf.cream200,
              width: selected ? 2 : 1.5,
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 20, color: selected ? Sf.plum500 : Sf.ink400),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: Sf.body(14.5, weight: FontWeight.w700, color: Sf.ink900)),
                    const SizedBox(height: 1),
                    Text(subtitle, style: Sf.body(12, color: Sf.ink600)),
                  ],
                ),
              ),
              _radio(selected),
            ],
          ),
        ),
      ),
    );
  }

  Widget _radio(bool on) => Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: on ? Sf.plum500 : Sf.cream300, width: 2),
        ),
        child: on
            ? Center(
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Sf.plum500,
                  ),
                ),
              )
            : null,
      );
}

/// A small cream-outline secondary button (coupon Apply / Remove).
class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({
    required this.label,
    this.onTap,
    this.loading = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final enabled = onTap != null && !loading;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          onTap: enabled ? onTap : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
            decoration: BoxDecoration(
              color: Sf.surface,
              borderRadius: BorderRadius.circular(Sf.radiusInput),
              border: Border.all(color: Sf.cream300, width: 1.5),
            ),
            child: loading
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(brand.brand500),
                    ),
                  )
                : Text(label,
                    style: Sf.body(14, weight: FontWeight.w700, color: brand.brand600)),
          ),
        ),
      ),
    );
  }
}

/// Inline submit-error banner.
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFBEBE7),
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: const Color(0xFFE8C3B9)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline_rounded, size: 20, color: Sf.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Couldn't place the gift order",
                    style: Sf.body(14, weight: FontWeight.w700, color: Sf.danger)),
                const SizedBox(height: 2),
                Text(message, style: Sf.body(13, color: Sf.danger, height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Forces the coupon field's text to upper-case as the user types.
class UpperCaseTextFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) =>
      newValue.copyWith(text: newValue.text.toUpperCase());
}
