import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInputFormatter, FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/utils/formatters.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../../storefront/presentation/paystack_pay.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../application/pre_order_cart_controller.dart';
import '../application/pre_order_providers.dart';
import '../data/pre_order_models.dart';
import '../data/pre_order_repository.dart';

/// The review + checkout screen for a link-only pre-order — a faithful port of
/// the React `PrivateOrderPage.tsx` `view === 'checkout'` block, forked from the
/// storefront `checkout_view.dart` (coupons + dine-in dropped; the customer form
/// is driven by [PreOrderConfig.checkoutForm]).
class PreOrderCheckoutView extends ConsumerStatefulWidget {
  const PreOrderCheckoutView({
    super.key,
    required this.creds,
    required this.config,
    required this.onBack,
    required this.onAddDay,
    required this.onConfirmed,
  });

  final PreOrderCreds creds;
  final PreOrderConfig config;
  final VoidCallback onBack;

  /// "Add another day" — back to the calendar without losing the basket.
  final VoidCallback onAddDay;

  /// Called once the order(s) are created — exactly one of [order] (single day)
  /// or [batch] (multi-day) is non-null. [paymentPending] is true when an online
  /// payment is still awaiting completion (Paystack closed / web tab flow).
  final void Function(
    PreOrderResponse? order,
    PreOrderBatchResponse? batch, {
    required bool paymentPending,
  }) onConfirmed;

  @override
  ConsumerState<PreOrderCheckoutView> createState() =>
      _PreOrderCheckoutViewState();
}

class _PreOrderCheckoutViewState extends ConsumerState<PreOrderCheckoutView> {
  String _orderType = PreOrderType.delivery;
  late String _payMethod;

  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _email = TextEditingController();
  final _notes = TextEditingController();

  /// Text/number custom-field controllers, keyed by field id.
  final _customControllers = <String, TextEditingController>{};

  /// Answers to the admin-built custom checkout fields (`String | bool`).
  final _customAnswers = <String, Object>{};

  String _selectedZoneId = '';

  bool _submitting = false;
  String? _formError;

  PreOrderConfig get _config => widget.config;
  CheckoutFormConfig get _form => _config.checkoutForm;

  @override
  void initState() {
    super.initState();
    // Default the payment selector to whatever is actually available.
    _payMethod = (!_config.payLaterEnabled && _config.onlinePayEnabled)
        ? PreOrderPayMethod.paystack
        : PreOrderPayMethod.payLater;
    for (final f in _form.customFields) {
      if (f.type == 'TEXT' || f.type == 'NUMBER') {
        _customControllers[f.id] = TextEditingController();
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _address.dispose();
    _email.dispose();
    _notes.dispose();
    for (final c in _customControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ---- derived ----

  List<DeliveryZone> get _zones => _config.deliveryZones;
  bool get _isDelivery => _orderType == PreOrderType.delivery;
  bool get _showZones =>
      _isDelivery && _zones.isNotEmpty && _form.deliveryZone.enabled;

  DeliveryZone? get _selectedZone {
    for (final z in _zones) {
      if (z.id == _selectedZoneId) return z;
    }
    return null;
  }

  double get _deliveryFee =>
      _isDelivery ? (_selectedZone?.deliveryFee ?? 0) : 0;

  String get _symbol => _config.store.currencySymbol;

  bool get _showEmail => _form.email.enabled;
  bool get _showNotes => _form.notes.enabled;

  /// '2026-07-06' → 'Sun 6 Jul' (Ghana runs UTC+0, so the plain date is fine).
  String _shortDate(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? iso : DateFormat('EEE d MMM').format(d);
  }

  // ---- validation (mirrors handleSubmitOrder) ----

  String? _validate(PreOrderCartState cart) {
    final name = _name.text.trim();
    final phone = _phone.text.trim();
    if (name.isEmpty) return 'Please enter your name';
    if (phone.isEmpty) {
      return 'Please enter your phone number (for the tracking SMS)';
    }
    if (_isDelivery && _address.text.trim().isEmpty) {
      return 'Please enter a delivery address';
    }
    if (_showZones) {
      if (_form.deliveryZone.required && _selectedZoneId.isEmpty) {
        return 'Please choose a delivery zone';
      }
      final zone = _selectedZone;
      if (zone != null && zone.minOrderAmount > 0) {
        // Each delivery day is its own delivery — the minimum applies per day.
        for (final d in cart.orderedDates) {
          if (cart.subtotalFor(d) < zone.minOrderAmount) {
            return 'Minimum order for ${zone.name} is ${_money(zone.minOrderAmount)}'
                ' (${_shortDate(d)} is below it)';
          }
        }
      }
    }
    if (_showEmail && _form.email.required && _email.text.trim().isEmpty) {
      return 'Please enter your email address';
    }
    if (_showNotes && _form.notes.required && _notes.text.trim().isEmpty) {
      return 'Please fill in the notes field';
    }
    for (final field in _form.customFields) {
      if (!field.required) continue;
      final value = _customAnswers[field.id];
      final missing = field.type == 'CHECKBOX'
          ? value != true
          : value == null || (value is String && value.isEmpty);
      if (missing) return 'Please fill in "${field.label}"';
    }
    if (cart.isEmpty) return 'Your cart is empty';
    return null;
  }

  // ---- input building ----

  List<({String id, Object value})> _answeredCustomFields() {
    final answered = <({String id, Object value})>[];
    for (final f in _form.customFields) {
      final v = _customAnswers[f.id];
      if (v == null) continue;
      if (v is String && v.isEmpty) continue;
      answered.add((id: f.id, value: v));
    }
    return answered;
  }

  String? get _emailOrNull {
    final email = _email.text.trim();
    return _showEmail && email.isNotEmpty ? email : null;
  }

  String? get _notesOrNull {
    final notes = _notes.text.trim();
    return _showNotes && notes.isNotEmpty ? notes : null;
  }

  String? get _zoneOrNull =>
      _isDelivery && _selectedZoneId.isNotEmpty ? _selectedZoneId : null;

  /// Single-day create input for [date] (its lines from the per-date cart).
  PreOrderInput _buildSingleInput(PreOrderCartState cart, String date, String method) =>
      PreOrderInput(
        date: date,
        orderType: _orderType,
        name: _name.text.trim(),
        phone: _phone.text.trim(),
        address: _isDelivery ? _address.text.trim() : null,
        email: _emailOrNull,
        items: cart.orderLinesFor(date),
        notes: _notesOrNull,
        customFields: _answeredCustomFields(),
        paymentMethod: method,
        deliveryZoneId: _zoneOrNull,
      );

  /// Multi-day batch input covering every ordered day.
  PreOrderBatchInput _buildBatchInput(PreOrderCartState cart, String method) =>
      PreOrderBatchInput(
        days: cart.orderedDates
            .map((d) => PreOrderBatchDayInput(date: d, items: cart.orderLinesFor(d)))
            .toList(),
        orderType: _orderType,
        name: _name.text.trim(),
        phone: _phone.text.trim(),
        address: _isDelivery ? _address.text.trim() : null,
        email: _emailOrNull,
        notes: _notesOrNull,
        customFields: _answeredCustomFields(),
        paymentMethod: method,
        deliveryZoneId: _zoneOrNull,
      );

  // ---- submit ----

  Future<void> _submit(PreOrderCartState cart) async {
    final err = _validate(cart);
    if (err != null) {
      setState(() => _formError = err);
      return;
    }
    setState(() {
      _submitting = true;
      _formError = null;
    });
    final repo = ref.read(preOrderRepositoryProvider(widget.creds));
    final usePaystack =
        _payMethod == PreOrderPayMethod.paystack && _config.canPayOnline;
    final method =
        usePaystack ? PreOrderPayMethod.paystack : PreOrderPayMethod.payLater;
    final dates = cart.orderedDates;
    // Route to the batch endpoints only for >1 day — a single day stays on the
    // proven single-order create/pay path with an identical request body.
    final isBatch = dates.length > 1;
    try {
      if (isBatch) {
        final batch = await repo.createBatch(_buildBatchInput(cart, method));
        if (!mounted) return;
        var pending = false;
        if (usePaystack) {
          final result = await _runPaystack(repo,
              () => repo.initializeBatchPayment(batch.batchId, email: _emailOrNull));
          if (!mounted) return;
          pending = result.status != PaystackStatus.paid;
        }
        ref.read(preOrderCartProvider.notifier).clearAll();
        widget.onConfirmed(null, batch, paymentPending: pending);
      } else {
        final date = dates.first;
        final created = await repo.createOrder(_buildSingleInput(cart, date, method));
        if (!mounted) return;
        var pending = false;
        if (usePaystack) {
          final result = await _runPaystack(
              repo, () => repo.initializePayment(created.orderId, created.total));
          if (!mounted) return;
          pending = result.status != PaystackStatus.paid;
        }
        ref.read(preOrderCartProvider.notifier).clearAll();
        widget.onConfirmed(created, null, paymentPending: pending);
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _formError = e.message.isNotEmpty
              ? e.message
              : 'Could not place the order. Please try again.';
        });
      }
    }
  }

  /// Runs Paystack for an already-created order/batch. Never throws — a failure
  /// (including init failure) is returned as a non-paid [PaystackResult] so the
  /// caller lands on the pending confirmation with the order(s) intact.
  Future<PaystackResult> _runPaystack(
      PreOrderRepository repo, Future<PaymentInitResult> Function() initFn) async {
    try {
      final init = await initFn();
      if (!mounted) return const PaystackResult(PaystackStatus.cancelled);

      if (kIsWeb) {
        final ok = await launchUrl(
          Uri.parse(init.authorizationUrl),
          webOnlyWindowName: '_blank',
        );
        return ok
            ? PaystackResult(PaystackStatus.pendingWeb, reference: init.reference)
            : const PaystackResult(PaystackStatus.failed,
                error: 'Could not open the Paystack checkout.');
      }

      if (!mounted) return const PaystackResult(PaystackStatus.cancelled);
      final paid = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => PaystackCheckoutPage(
            authorizationUrl: init.authorizationUrl,
            callbackUrl:
                AppConfig.preOrderUrl(widget.creds.slug, widget.creds.token),
          ),
        ),
      );
      if (paid != true) return const PaystackResult(PaystackStatus.cancelled);

      // Best-effort verify; the server webhook reconciles regardless.
      try {
        final verify = await repo.verifyPayment(init.reference);
        return verify.verified
            ? PaystackResult(PaystackStatus.paid, reference: init.reference)
            : PaystackResult(PaystackStatus.pendingWeb, reference: init.reference);
      } on ApiException {
        return PaystackResult(PaystackStatus.pendingWeb, reference: init.reference);
      }
    } on ApiException catch (e) {
      return PaystackResult(PaystackStatus.failed, error: e.message);
    }
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(preOrderCartProvider);
    // Each delivery day is its own delivery, so the fee is charged per day.
    final feeDays = _isDelivery ? cart.orderedDates.length : 0;
    final goodsTotal = cart.grandSubtotal + _deliveryFee * feeDays;
    // Online processing fee — added only when paying online.
    final payingOnline =
        _payMethod == PreOrderPayMethod.paystack && _config.canPayOnline;
    final feePercent = _config.onlineProcessingFeePercent;
    final processingFee =
        (payingOnline && feePercent > 0) ? goodsTotal * feePercent / 100 : 0.0;
    final total = goodsTotal + processingFee;

    if (cart.isEmpty) {
      return _EmptyCheckout(onBack: widget.onBack);
    }

    return ColoredBox(
      color: Sf.cream50,
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                  children: [
                    _PreOrderForBanner(
                      dates: cart.orderedDates,
                      onAddDay: widget.onAddDay,
                    ),
                    const SizedBox(height: 14),
                    _linesCard(cart),
                    const SizedBox(height: 14),
                    _OrderTypeSelector(
                      value: _orderType,
                      onChanged: (t) => setState(() {
                        _orderType = t;
                      }),
                    ),
                    const SizedBox(height: 14),
                    _contactCard(),
                    if (_showZones) ...[
                      const SizedBox(height: 14),
                      _zoneCard(),
                    ],
                    if (_form.customFields.isNotEmpty ||
                        _showEmail ||
                        _showNotes) ...[
                      const SizedBox(height: 14),
                      _extraFieldsCard(),
                    ],
                    if (_config.payLaterEnabled || _config.onlinePayEnabled) ...[
                      const SizedBox(height: 14),
                      _paymentCard(),
                    ],
                    if (!_config.payLaterEnabled && !_config.canPayOnline) ...[
                      const SizedBox(height: 14),
                      _noPaymentNotice(),
                    ],
                    const SizedBox(height: 14),
                    _summaryCard(cart, total, processingFee, feePercent),
                    if (_formError != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              size: 16, color: Sf.danger),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(_formError!,
                                style: Sf.body(13.5, color: Sf.danger)),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          _ctaBar(cart, total),
        ],
      ),
    );
  }

  // ---- sections ----

  Widget _linesCard(PreOrderCartState cart) {
    final dates = cart.orderedDates;
    final multi = dates.length > 1;
    return Column(
      children: [
        for (final date in dates) ...[
          _dayCard(cart, date, multi),
          if (date != dates.last) const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _dayCard(PreOrderCartState cart, String date, bool multi) {
    return SfCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.event_rounded, size: 15, color: Sf.ink400),
              const SizedBox(width: 6),
              Expanded(
                child: Text(_shortDate(date),
                    style: Sf.body(13, weight: FontWeight.w700)),
              ),
              if (multi)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () =>
                      ref.read(preOrderCartProvider.notifier).removeDay(date),
                  child: Text('Remove day',
                      style: Sf.body(12,
                          weight: FontWeight.w600, color: const Color(0xFFC23B3B))),
                ),
            ],
          ),
          const Divider(height: 10),
          for (final line in cart.linesFor(date))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(line.product.name,
                            style: Sf.body(14.5, weight: FontWeight.w600)),
                        if (line.modifierLabel != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(line.modifierLabel!,
                                style: Sf.body(11.5, color: Sf.ink400)),
                          ),
                      ],
                    ),
                  ),
                  _Stepper(
                    quantity: line.quantity,
                    onMinus: () => ref
                        .read(preOrderCartProvider.notifier)
                        .decrementSig(date, line.signature),
                    onPlus: () => ref
                        .read(preOrderCartProvider.notifier)
                        .incrementSig(date, line.signature),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 62,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child:
                          SfPriceText(line.lineTotal, symbol: _symbol, size: 15),
                    ),
                  ),
                ],
              ),
            ),
          if (multi)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text('Day total  ', style: Sf.body(12, color: Sf.ink400)),
                  SfPriceText(cart.subtotalFor(date), symbol: _symbol, size: 13.5),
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
          _field('Name *', _name, hint: 'e.g. Ama Mensah'),
          const SizedBox(height: 12),
          _field('Phone * · tracking SMS', _phone,
              hint: '0XX XXX XXXX', keyboard: TextInputType.phone),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: _isDelivery
                ? Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _field('Delivery address *', _address,
                        hint: 'House · area · landmark', maxLines: 2),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _zoneCard() {
    final zone = _selectedZone;
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_shipping_outlined, size: 18, color: Sf.ink600),
              const SizedBox(width: 8),
              Text('DELIVERY ZONE', style: Sf.label(11.5)),
            ],
          ),
          const SizedBox(height: 10),
          _zoneDropdown(),
          if (zone != null && zone.areas.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Covers: ${zone.areas.join(', ')}',
                  style: Sf.body(11.5, color: Sf.ink400)),
            ),
        ],
      ),
    );
  }

  Widget _zoneDropdown() {
    return DropdownButtonFormField<String>(
      initialValue: _selectedZoneId.isEmpty ? null : _selectedZoneId,
      isExpanded: true,
      icon: const Icon(Icons.expand_more_rounded, color: Sf.ink400),
      hint: Text('Select a delivery zone…', style: Sf.body(14.5, color: Sf.ink400)),
      style: Sf.body(14.5, color: Sf.ink900),
      dropdownColor: Sf.surface,
      decoration: _inputDecoration(null),
      items: [
        for (final z in _zones)
          DropdownMenuItem(
            value: z.id,
            child: Text(
              _zoneLabel(z),
              overflow: TextOverflow.ellipsis,
              style: Sf.body(14, color: Sf.ink900),
            ),
          ),
      ],
      onChanged: (v) => setState(() => _selectedZoneId = v ?? ''),
      selectedItemBuilder: (_) => [
        for (final z in _zones)
          Text(_zoneLabel(z),
              overflow: TextOverflow.ellipsis,
              style: Sf.body(14.5, color: Sf.ink900)),
      ],
    );
  }

  String _zoneLabel(DeliveryZone z) {
    final fee = _money(z.deliveryFee);
    final min = z.minOrderAmount > 0
        ? ' (min order ${_money(z.minOrderAmount)})'
        : '';
    return '${z.name} — $fee$min';
  }

  /// Email (when enabled), notes (unless disabled), and the admin-built custom
  /// fields, in one card.
  Widget _extraFieldsCard() {
    final children = <Widget>[];
    if (_showEmail) {
      children.add(_field(
        'Email${_form.email.required ? ' *' : ' (optional)'}',
        _email,
        hint: 'you@example.com',
        keyboard: TextInputType.emailAddress,
      ));
    }
    if (_showNotes) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 12));
      children.add(_field(
        'Notes${_form.notes.required ? ' *' : ' (optional)'}',
        _notes,
        hint: 'Anything we should know?',
        maxLines: 2,
      ));
    }
    for (final f in _form.customFields) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 12));
      children.add(_customField(f));
    }
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _customField(CheckoutCustomField f) {
    final label = '${f.label}${f.required ? ' *' : ' (optional)'}';
    switch (f.type) {
      case 'CHECKBOX':
        final checked = _customAnswers[f.id] == true;
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _customAnswers[f.id] = !checked),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                _CheckboxBox(checked: checked),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('${f.label}${f.required ? ' *' : ''}',
                      style: Sf.body(14, color: Sf.ink900)),
                ),
              ],
            ),
          ),
        );
      case 'SELECT':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(), style: Sf.label(11.5)),
            const SizedBox(height: 6),
            _selectField(f),
          ],
        );
      default: // TEXT / NUMBER
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(), style: Sf.label(11.5)),
            const SizedBox(height: 6),
            TextField(
              controller: _customControllers[f.id],
              keyboardType:
                  f.type == 'NUMBER' ? TextInputType.number : TextInputType.text,
              inputFormatters: f.type == 'NUMBER'
                  ? <TextInputFormatter>[
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                    ]
                  : null,
              style: Sf.body(15),
              onChanged: (v) => _customAnswers[f.id] = v,
              decoration: _inputDecoration(null),
            ),
          ],
        );
    }
  }

  Widget _selectField(CheckoutCustomField f) {
    final options = f.options ?? const <String>[];
    final current = _customAnswers[f.id];
    return DropdownButtonFormField<String>(
      initialValue: current is String && current.isNotEmpty ? current : null,
      isExpanded: true,
      icon: const Icon(Icons.expand_more_rounded, color: Sf.ink400),
      hint: Text('Select…', style: Sf.body(14.5, color: Sf.ink400)),
      style: Sf.body(15, color: Sf.ink900),
      dropdownColor: Sf.surface,
      decoration: _inputDecoration(null),
      items: [
        for (final o in options)
          DropdownMenuItem(value: o, child: Text(o, style: Sf.body(14.5))),
      ],
      onChanged: (v) => setState(() {
        if (v == null) {
          _customAnswers.remove(f.id);
        } else {
          _customAnswers[f.id] = v;
        }
      }),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String? hint,
    TextInputType? keyboard,
    int maxLines = 1,
  }) {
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
          decoration: _inputDecoration(hint),
        ),
      ],
    );
  }

  InputDecoration _inputDecoration(String? hint) {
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

  Widget _paymentCard() {
    return SfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('PAYMENT', style: Sf.label(11.5)),
          const SizedBox(height: 12),
          if (_config.onlinePayEnabled) ...[
            _payOption(
              selected: _payMethod == PreOrderPayMethod.paystack,
              icon: Icons.bolt_rounded,
              title: 'Pay now',
              subtitle: 'Card / mobile money',
              onTap: () =>
                  setState(() => _payMethod = PreOrderPayMethod.paystack),
            ),
            if (_config.payLaterEnabled) const SizedBox(height: 10),
          ],
          if (_config.payLaterEnabled)
            _payOption(
              selected: _payMethod == PreOrderPayMethod.payLater,
              icon: Icons.schedule_rounded,
              title: 'Pay later',
              subtitle: 'Settle when you collect',
              onTap: () =>
                  setState(() => _payMethod = PreOrderPayMethod.payLater),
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
              width: selected ? 1.5 : 1),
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
                    color: selected ? brand.brand500 : Sf.cream300, width: 2),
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
      PreOrderCartState cart, double total, double processingFee, double feePercent) {
    final feeDays = _isDelivery ? cart.orderedDates.length : 0;
    final fee = _deliveryFee * feeDays;
    final multi = cart.orderedDates.length > 1;
    final pctLabel = feePercent == feePercent.roundToDouble()
        ? feePercent.toStringAsFixed(0)
        : feePercent.toString();
    return SfCard(
      child: Column(
        children: [
          _summaryRow('Subtotal', _money(cart.grandSubtotal)),
          if (fee > 0)
            _summaryRow(
                (_selectedZone != null ? 'Delivery · ${_selectedZone!.name}' : 'Delivery') +
                    (multi ? ' (× $feeDays days)' : ''),
                _money(fee)),
          if (processingFee > 0)
            _summaryRow('Online processing fee ($pctLabel%)', _money(processingFee)),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, color: Sf.cream100),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(multi ? 'Total · ${cart.orderedDates.length} days' : 'Total',
                  style: Sf.body(15, weight: FontWeight.w600)),
              SfPriceText(total, symbol: _symbol, size: 22),
            ],
          ),
          if (processingFee > 0) ...[
            const SizedBox(height: 8),
            Text(
              'A $pctLabel% online processing fee is added when paying online.',
              style: Sf.body(11.5, color: Sf.ink600),
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: Sf.body(14, color: Sf.ink600)),
            Text(value, style: Sf.body(14, weight: FontWeight.w600)),
          ],
        ),
      );

  Widget _ctaBar(PreOrderCartState cart, double total) {
    final canOrder = _config.payLaterEnabled || _config.canPayOnline;
    final paying = _payMethod == PreOrderPayMethod.paystack && _config.canPayOnline;
    return Container(
      padding: EdgeInsets.fromLTRB(
          18, 12, 18, 12 + MediaQuery.of(context).padding.bottom),
      decoration: const BoxDecoration(
        color: Sf.cream50,
        border: Border(top: BorderSide(color: Sf.cream200)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SfPrimaryButton(
            label: !canOrder
                ? 'Ordering unavailable'
                : paying
                    ? 'Pay ${_money(total)} & place pre-order'
                    : 'Place pre-order · ${_money(total)}',
            loading: _submitting,
            onPressed:
                (_submitting || !canOrder) ? null : () => _submit(cart),
          ),
        ),
      ),
    );
  }

  /// Shown when no payment method is usable (pay later off and online not ready).
  /// The place-order button is disabled so the customer can't dead-end.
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
              'soon to place your pre-order.',
              style: Sf.body(13, color: Sf.ink600),
            ),
          ),
        ],
      ),
    );
  }

  String _money(num v) => Formatters.money(v, symbol: _symbol);
}

// ---------------------------------------------------------------------------
// Small private widgets
// ---------------------------------------------------------------------------

/// "Pre-order for {date}" (single day) or "Pre-order for {N} days" (multi), with
/// an "Add day" action back to the calendar.
class _PreOrderForBanner extends StatelessWidget {
  const _PreOrderForBanner({required this.dates, required this.onAddDay});

  final List<String> dates;
  final VoidCallback onAddDay;

  @override
  Widget build(BuildContext context) {
    final multi = dates.length > 1;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: Sf.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Sf.cream200),
        boxShadow: Sf.warmShadow,
      ),
      child: Row(
        children: [
          const Icon(Icons.event_available_rounded, size: 18, color: Sf.ink400),
          const SizedBox(width: 9),
          Expanded(
            child: multi
                ? Text('Pre-order for ${dates.length} days',
                    style:
                        Sf.body(13.5, weight: FontWeight.w700, color: Sf.ink900),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis)
                : Text.rich(
                    TextSpan(
                      text: 'Pre-order for ',
                      style: Sf.body(13.5, color: Sf.ink600),
                      children: [
                        TextSpan(
                          text: dates.isEmpty
                              ? ''
                              : _formatDeliveryDate(dates.first),
                          style: Sf.body(13.5,
                              weight: FontWeight.w700, color: Sf.ink900),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onAddDay,
            icon: const Icon(Icons.add_rounded, size: 16),
            label: Text('Add day', style: Sf.body(12.5, weight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _OrderTypeSelector extends StatelessWidget {
  const _OrderTypeSelector({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  static const _options = <(String, String, IconData)>[
    (PreOrderType.delivery, 'Delivery', Icons.local_shipping_outlined),
    (PreOrderType.pickup, 'Pickup', Icons.storefront_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Sf.cream100,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Sf.cream200),
      ),
      child: Row(
        children: [
          for (final (wire, label, icon) in _options)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(wire),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(
                    color: value == wire ? Sf.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: value == wire ? Sf.warmShadow : null,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon,
                          size: 17,
                          color: value == wire ? brand.brand600 : Sf.ink600),
                      const SizedBox(width: 7),
                      Text(
                        label,
                        style: Sf.body(14,
                            weight: FontWeight.w600,
                            color: value == wire ? Sf.ink900 : Sf.ink600),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CheckboxBox extends StatelessWidget {
  const _CheckboxBox({required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: checked ? brand.brand500 : Sf.surface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
            color: checked ? brand.brand500 : Sf.cream300, width: 2),
      ),
      child: checked
          ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
          : null,
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper(
      {required this.quantity, required this.onMinus, required this.onPlus});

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
            child: Text('$quantity',
                textAlign: TextAlign.center,
                style:
                    Sf.body(14, weight: FontWeight.w700, color: brand.brand700)),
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
            child: Icon(icon, size: 18, color: brand.brand700)),
      );
}

class _EmptyCheckout extends StatelessWidget {
  const _EmptyCheckout({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Sf.cream50,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.shopping_basket_outlined,
                    size: 48, color: Sf.ink400),
                const SizedBox(height: 14),
                Text('Your cart is empty', style: Sf.display(20)),
                const SizedBox(height: 6),
                Text('Add a few items to get started.',
                    style: Sf.body(14, color: Sf.ink600)),
                const SizedBox(height: 20),
                SfPrimaryButton(label: 'Browse the menu', onPressed: onBack),
              ],
            ),
          ),
        ),
      );
}

/// "Monday, 7 July" from a UTC `YYYY-MM-DD`.
String _formatDeliveryDate(String ymd) {
  final parts = ymd.split('-');
  if (parts.length < 3) return ymd;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return ymd;
  return DateFormat('EEEE, d MMMM').format(DateTime.utc(y, m, d));
}
