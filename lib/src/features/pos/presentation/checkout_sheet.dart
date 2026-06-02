import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/enums.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../sales/data/sales_repository.dart';
import '../application/cart_controller.dart';
import '../data/pos_repository.dart';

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
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tendered.text = widget.total.toStringAsFixed(2);
  }

  @override
  void dispose() {
    _tendered.dispose();
    super.dispose();
  }

  double get _amountPaid =>
      double.tryParse(_tendered.text.trim()) ?? widget.total;
  double get _change =>
      _method == PaymentMethod.cash ? (_amountPaid - widget.total) : 0;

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
    );

    try {
      final sale = await ref.read(posRepositoryProvider).createSale(input);
      ref.read(cartControllerProvider.notifier).clear();
      ref.invalidate(currentSessionProvider);
      ref.invalidate(posProductsProvider);
      ref.invalidate(salesListProvider);
      ref.invalidate(dashboardStatsProvider);
      if (mounted) {
        Navigator.pop(context);
        showDialog<void>(
          context: context,
          builder: (_) => _SaleSuccessDialog(
            receiptNumber: sale.receiptNumber,
            change: sale.change,
          ),
        );
      }
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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

class _SaleSuccessDialog extends StatelessWidget {
  const _SaleSuccessDialog({required this.receiptNumber, required this.change});
  final String receiptNumber;
  final double change;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
                color: AppColors.sage100, shape: BoxShape.circle),
            child: const Icon(Icons.check_rounded, color: AppColors.sage600, size: 36),
          ),
          const SizedBox(height: 16),
          Text('Sale complete', style: AppTypography.display(size: 22)),
          const SizedBox(height: 4),
          Text(receiptNumber,
              style: AppTypography.mono(size: 13, color: AppColors.charcoal500)),
          if (change > 0) ...[
            const SizedBox(height: 16),
            const Text('Change due', style: TextStyle(color: AppColors.charcoal600)),
            MoneyText(change, size: 24, color: AppColors.sage600),
          ],
        ],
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
