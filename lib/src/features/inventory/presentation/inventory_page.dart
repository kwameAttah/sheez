import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../../models/stock_adjustment.dart';
import '../../branches/data/branches_repository.dart';
import '../../branches/presentation/stock_transfer_sheet.dart';
import '../../products/data/products_repository.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../data/inventory_repository.dart';

class InventoryPage extends ConsumerWidget {
  const InventoryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Stock transfer is only meaningful with per-branch stock + 2+ branches.
    final cfg = ref.watch(branchingConfigProvider).valueOrNull;
    final canTransfer = ref.watch(isMultiBranchActiveProvider) && cfg?.stockMode == 'PER_BRANCH';
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Row(
                  children: [
                    Expanded(child: Text('Inventory', style: AppTypography.display(size: 26))),
                    if (canTransfer)
                      OutlinedButton.icon(
                        onPressed: () => showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.white,
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                          ),
                          builder: (_) => const StockTransferSheet(),
                        ),
                        icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                        label: const Text('Transfer'),
                      ),
                  ],
                ),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Stock levels'),
                  Tab(text: 'Adjustments'),
                ],
              ),
            ),
          ],
          body: const TabBarView(children: [_StockLevelsTab(), _AdjustmentsTab()]),
        ),
      ),
    );
  }
}

class _StockLevelsTab extends ConsumerWidget {
  const _StockLevelsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final levels = ref.watch(stockLevelsProvider);
    return AsyncValueView<StockLevels>(
      value: levels,
      onRetry: () => ref.invalidate(stockLevelsProvider),
      data: (data) => RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(stockLevelsProvider);
          await ref.read(stockLevelsProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Expanded(
                  child: _SummaryCard(
                    label: 'Products',
                    value: Formatters.number(data.summary.totalProducts),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _SummaryCard(
                    label: 'Stock value',
                    value: Formatters.money(data.summary.totalValue),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _SummaryCard(
                    label: 'Low stock',
                    value: Formatters.number(data.summary.lowStockCount),
                    warn: data.summary.lowStockCount > 0,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            for (final p in data.products) ...[_StockRow(product: p), const SizedBox(height: 8)],
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.label, required this.value, this.warn = false});
  final String label;
  final String value;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: AppTypography.display(
              size: 20,
              color: warn ? AppColors.warning : AppColors.charcoal900,
            ),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        ],
      ),
    );
  }
}

class _StockRow extends ConsumerWidget {
  const _StockRow({required this.product});
  final Product product;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tracked = product.tracksStock(ref.watch(stockTrackingEnabledProvider));
    return Container(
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
                Text(product.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    if (!tracked)
                      const StatusChip('Not tracked', tone: StatusTone.neutral)
                    else ...[
                      Text(
                        '${product.quantity.toStringAsFixed(0)} in stock',
                        style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                      ),
                      const SizedBox(width: 8),
                      if (product.isOutOfStock)
                        const StatusChip('Out', tone: StatusTone.danger)
                      else if (product.isLowStock)
                        const StatusChip('Low', tone: StatusTone.warning),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (tracked) MoneyText(product.sellingPrice * product.quantity, size: 14),
          if (tracked && ref.watch(permissionsProvider).can('inventory.adjust')) ...[
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => _openAdjust(context, ref, product),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              child: const Text('Adjust'),
            ),
          ],
        ],
      ),
    );
  }

  void _openAdjust(BuildContext context, WidgetRef ref, Product product) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _AdjustSheet(product: product),
    );
  }
}

class _AdjustSheet extends ConsumerStatefulWidget {
  const _AdjustSheet({required this.product});
  final Product product;

  @override
  ConsumerState<_AdjustSheet> createState() => _AdjustSheetState();
}

class _AdjustSheetState extends ConsumerState<_AdjustSheet> {
  StockAdjustmentType _type = StockAdjustmentType.purchase;
  final _qty = TextEditingController();
  final _reason = TextEditingController();
  final _unitCost = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    _unitCost.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = double.tryParse(_qty.text.trim());
    if (qty == null || qty == 0) {
      setState(() => _error = 'Enter a non-zero quantity.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref
          .read(inventoryRepositoryProvider)
          .createAdjustment(
            productId: widget.product.id,
            type: _type,
            quantity: qty,
            reason: _reason.text.trim().isEmpty ? null : _reason.text.trim(),
            unitCostCents: _showUnitCost ? _unitCostCents() : null,
          );
      ref.invalidate(stockLevelsProvider);
      ref.invalidate(stockAdjustmentsProvider);
      ref.invalidate(productListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Cost per unit is asked only on a purchase, and only for a store that keeps
  /// its stock in the books — everyone else sees the sheet exactly as before.
  bool get _showUnitCost =>
      _type == StockAdjustmentType.purchase && ref.read(financeAccountingEntitledProvider);

  int? _unitCostCents() {
    final cleaned = _unitCost.text.replaceAll(RegExp(r'[^0-9.]'), '');
    if (cleaned.isEmpty) return null;
    final parts = cleaned.split('.');
    if (parts.length > 2 || (parts.length == 2 && parts[1].length > 2)) return null;
    final whole = int.tryParse(parts[0].isEmpty ? '0' : parts[0]);
    if (whole == null) return null;
    return whole * 100 + (parts.length == 2 ? int.parse(parts[1].padRight(2, '0')) : 0);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(financeAccountingEntitledProvider);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Adjust stock', style: AppTypography.display(size: 22)),
          Text(widget.product.name, style: const TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 20),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          const Text('Type', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final t in StockAdjustmentType.values)
                if (t != StockAdjustmentType.sale)
                  ChoiceChip(
                    label: Text(t.label),
                    selected: _type == t,
                    onSelected: (_) => setState(() => _type = t),
                  ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Quantity',
              helperText: _type.addsStock
                  ? 'Added to stock'
                  : (_type == StockAdjustmentType.adjustment
                        ? 'Use a negative value to subtract'
                        : 'Subtracted from stock'),
            ),
          ),
          if (_showUnitCost) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _unitCost,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Cost per unit (optional)',
                prefixText: '₵ ',
                helperText: 'What you paid for each. Leave blank to use the product\'s cost price.',
              ),
            ),
          ],
          const SizedBox(height: 14),
          TextField(
            controller: _reason,
            decoration: const InputDecoration(labelText: 'Reason (optional)'),
          ),
          const SizedBox(height: 22),
          SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _submitting ? null : _save,
              child: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white),
                    )
                  : const Text('Save adjustment'),
            ),
          ),
        ],
      ),
    );
  }
}

class _AdjustmentsTab extends ConsumerWidget {
  const _AdjustmentsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final adjustments = ref.watch(stockAdjustmentsProvider);
    return AsyncValueView<Paginated<StockAdjustment>>(
      value: adjustments,
      onRetry: () => ref.invalidate(stockAdjustmentsProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No adjustments',
        message: 'Stock movements appear here as you record them.',
        icon: Icons.swap_vert_rounded,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _AdjustmentTile(adj: page.items[i]),
      ),
    );
  }
}

class _AdjustmentTile extends StatelessWidget {
  const _AdjustmentTile({required this.adj});
  final StockAdjustment adj;

  @override
  Widget build(BuildContext context) {
    final adds = adj.newQty >= adj.previousQty;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: (adds ? AppColors.sage100 : const Color(0xFFF8E3E3)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              adds ? Icons.add_rounded : Icons.remove_rounded,
              size: 18,
              color: adds ? AppColors.sage600 : AppColors.danger,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  adj.product?.name ?? 'Product',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${adj.type.label} · ${Formatters.smartDate(adj.createdAt)}',
                  style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${adds ? '+' : '-'}${adj.quantity.abs().toStringAsFixed(0)}',
                style: AppTypography.mono(
                  size: 15,
                  weight: FontWeight.w700,
                  color: adds ? AppColors.sage600 : AppColors.danger,
                ),
              ),
              Text(
                '${adj.previousQty.toStringAsFixed(0)} → ${adj.newQty.toStringAsFixed(0)}',
                style: const TextStyle(fontSize: 11, color: AppColors.charcoal400),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
