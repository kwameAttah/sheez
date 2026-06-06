import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/enums.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../coupons/data/coupons_repository.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../offline/application/sync_controller.dart';
import '../../sales/data/sales_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/cart_controller.dart';
import '../data/pos_repository.dart';
import 'receipt_document.dart';

/// Payment capture: choose a method, (for cash) enter tender to compute change,
/// then create the sale via `/pos/sales`.
class CheckoutSheet extends ConsumerStatefulWidget {
  const CheckoutSheet({super.key, required this.total});
  final double total;

  @override
  ConsumerState<CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends ConsumerState<CheckoutSheet> {
  PaymentMethod _method = PaymentMethod.cash;
  final _tendered = TextEditingController();
  final _custName = TextEditingController();
  final _custPhone = TextEditingController();
  final _couponCode = TextEditingController();
  bool _submitting = false;
  bool _validatingCoupon = false;
  String? _error;
  Map<String, dynamic>? _appliedCoupon;
  String? _couponError;

  @override
  void initState() {
    super.initState();
    _tendered.text = widget.total.toStringAsFixed(2);
  }

  @override
  void dispose() {
    _tendered.dispose();
    _custName.dispose();
    _custPhone.dispose();
    _couponCode.dispose();
    super.dispose();
  }

  double get _amountPaid =>
      Formatters.parseMoney(_tendered.text) ?? widget.total;
  double get _change =>
      _method == PaymentMethod.cash ? (_amountPaid - widget.total) : 0;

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
            cartSubtotal: widget.total,
            cartItemCount: cart.lines.length,
            cartProductIds: cart.lines.map((l) => l.product.id).toList(),
            cartCategoryIds: cart.lines
                .map((l) => l.product.categoryId)
                .where((id) => id != null)
                .cast<String>()
                .toList(),
            customerId: _custName.text.trim().isNotEmpty ? 'customer' : null,
          );

      if (coupon['valid'] == true) {
        setState(() {
          _appliedCoupon = coupon;
          _couponError = null;
        });
      } else {
        setState(() {
          _couponError = coupon['message'] as String? ?? 'Invalid coupon';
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
    if (_method == PaymentMethod.cash && _amountPaid < widget.total) {
      setState(() => _error = 'Amount tendered is less than the total.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    final cart = ref.read(cartControllerProvider);
    final input = CreateSaleInput(
      items: [
        for (final l in cart.lines)
          CreateSaleLine(productId: l.product.id, quantity: l.quantity),
      ],
      paymentMethod: _method,
      amountPaid: _method == PaymentMethod.cash ? _amountPaid : widget.total,
      customerName: _custName.text.trim(),
      customerPhone: _custPhone.text.trim(),
      couponCode: _appliedCoupon != null ? _couponCode.text.trim() : null,
    );

    final online = ref.read(syncControllerProvider).isOnline;

    try {
      if (online) {
        // Try live; if the network drops mid-request, fall back to offline.
        try {
          final sale = await ref.read(posRepositoryProvider).createSale(input);
          _onComplete(sale, offline: false);
          return;
        } on ApiException catch (e) {
          if (!e.isNetworkError) rethrow;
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
    final cartNotifier = ref.read(cartControllerProvider.notifier);
    final cart = ref.read(cartControllerProvider);
    if (cart.tabs.length > 1) {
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

  @override
  Widget build(BuildContext context) {
    final showCustomer =
        ref.watch(storeSettingsProvider).valueOrNull?.posShowCustomer ?? false;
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
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Amount due', style: AppTypography.display(size: 20)),
              MoneyText(widget.total, size: 24),
            ],
          ),
          const SizedBox(height: 20),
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
          if (_method == PaymentMethod.cash) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _tendered,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
                const Text('Change', style: TextStyle(color: AppColors.charcoal600)),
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
          if (ref.watch(storeSettingsProvider).valueOrNull?.posShowCoupon ?? false) ...[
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
                          _appliedCoupon!['couponName'] as String? ?? 'Coupon',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Discount: -${Formatters.money(((_appliedCoupon!['discountAmount'] as num?) ?? 0) / 100)}',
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
                  : Text('Complete sale · ${Formatters.money(widget.total)}'),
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
