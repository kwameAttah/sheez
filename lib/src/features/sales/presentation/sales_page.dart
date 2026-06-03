import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/receipt_config.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../pos/presentation/receipt_document.dart';
import '../../settings/data/settings_repository.dart';
import '../data/sales_repository.dart';

class SalesPage extends ConsumerWidget {
  const SalesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sales = ref.watch(salesListProvider);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Row(
            children: [
              Expanded(child: Text('Sales', style: AppTypography.display(size: 26))),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView<Paginated<Sale>>(
            value: sales,
            onRetry: () => ref.invalidate(salesListProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: const EmptyState(
              title: 'No sales yet',
              message: 'Completed sales will show up here.',
              icon: Icons.receipt_long_rounded,
            ),
            data: (page) => RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(salesListProvider);
                await ref.read(salesListProvider.future);
              },
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) => _SaleTile(sale: page.items[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SaleTile extends ConsumerWidget {
  const _SaleTile({required this.sale});
  final Sale sale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => _showDetail(context, ref),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cream100),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Text(sale.receiptNumber,
                        style: AppTypography.mono(size: 13, weight: FontWeight.w700)),
                    const SizedBox(width: 8),
                    if (sale.isVoided)
                      const StatusChip('Voided', tone: StatusTone.danger)
                    else
                      StatusChip(sale.paymentMethod.label, tone: StatusTone.neutral),
                  ]),
                  const SizedBox(height: 4),
                  Text(
                    '${Formatters.smartDate(sale.createdAt)} · ${sale.itemCount} items',
                    style: const TextStyle(color: AppColors.charcoal500, fontSize: 13),
                  ),
                ],
              ),
            ),
            MoneyText(
              sale.total,
              size: 16,
              color: sale.isVoided ? AppColors.charcoal400 : AppColors.charcoal900,
            ),
          ],
        ),
      ),
    );
  }

  void _showDetail(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _SaleDetailSheet(sale: sale),
    );
  }
}

class _SaleDetailSheet extends ConsumerWidget {
  const _SaleDetailSheet({required this.sale});
  final Sale sale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(20),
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
            children: [
              Expanded(
                child: Text(sale.receiptNumber,
                    style: AppTypography.display(size: 22)),
              ),
              if (sale.isVoided)
                const StatusChip('Voided', tone: StatusTone.danger),
            ],
          ),
          Text(Formatters.dateTime(sale.createdAt),
              style: const TextStyle(color: AppColors.charcoal500)),
          const Divider(height: 28),
          for (final item in sale.items) _itemRow(item),
          const Divider(height: 28),
          _totalRow('Subtotal', sale.subtotal),
          if (sale.discount > 0) _totalRow('Discount', -sale.discount),
          if (sale.tax > 0) _totalRow('Tax', sale.tax),
          const SizedBox(height: 4),
          _totalRow('Total', sale.total, bold: true),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: () {
              final settings = ref.read(storeSettingsProvider).valueOrNull ??
                  StoreSettings.fromJson(const {});
              printReceipt(sale, settings, ReceiptCopy.customer);
            },
            icon: const Icon(Icons.print_rounded, size: 18),
            label: const Text('Print receipt'),
          ),
          const SizedBox(height: 12),
          if (!sale.isVoided)
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.danger,
                side: const BorderSide(color: AppColors.danger),
              ),
              onPressed: () => _confirmVoid(context, ref),
              icon: const Icon(Icons.block_rounded, size: 18),
              label: const Text('Void this sale'),
            ),
        ],
      ),
    );
  }

  Widget _itemRow(SaleItem item) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Text('${item.quantity.toStringAsFixed(0)}×',
                style: AppTypography.mono(size: 14, color: AppColors.charcoal500)),
            const SizedBox(width: 10),
            Expanded(child: Text(item.productName)),
            MoneyText(item.total, size: 14, weight: FontWeight.w500),
          ],
        ),
      );

  Widget _totalRow(String label, double amount, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                    fontSize: bold ? 16 : 14)),
            MoneyText(amount, size: bold ? 18 : 14),
          ],
        ),
      );

  Future<void> _confirmVoid(BuildContext context, WidgetRef ref) async {
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Void sale'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('This restores stock and marks the sale as voided.'),
            const SizedBox(height: 16),
            TextField(
              controller: reasonController,
              decoration: const InputDecoration(labelText: 'Reason'),
              autofocus: true,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, reasonController.text.trim()),
            child: const Text('Void'),
          ),
        ],
      ),
    );
    if (reason == null || reason.isEmpty) return;
    try {
      await ref.read(salesRepositoryProvider).voidSale(sale.id, reason);
      ref.invalidate(salesListProvider);
      if (context.mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sale voided.')),
        );
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
