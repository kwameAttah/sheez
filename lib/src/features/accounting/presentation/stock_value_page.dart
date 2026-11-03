import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

/// Accounting → Stock value (PRD F13, owner report "Stock and wastage").
///
/// Off (the default): explains the switch and lets a Finance Manager turn it
/// on. On: what the stock on the shelf is worth at weighted average cost, item
/// by item, next to the till's own count — so a difference between the two is
/// visible rather than hidden in the Inventory balance.
class StockValuePage extends ConsumerStatefulWidget {
  const StockValuePage({super.key});

  @override
  ConsumerState<StockValuePage> createState() => _StockValuePageState();
}

class _StockValuePageState extends ConsumerState<StockValuePage> {
  bool _busy = false;

  Future<void> _enable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Track stock value in the books?'),
        content: const Text(
          'FoodBase will value the stock you have now at each item\'s cost price and post it as opening stock. '
          'From then on, every sale moves what the item cost out of stock and into Food cost, and damaged '
          'stock and count differences post to Wastage.\n\n'
          'Check your cost prices first: the opening value uses them. This cannot be switched off afterwards.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Start tracking'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final r = await ref.read(accountingRepositoryProvider).enableStockTracking();
      invalidateLedger(ref);
      if (mounted) {
        final value = (r['openingValueCents'] as num?)?.toInt() ?? 0;
        showAccountingMessage(
          context,
          'Stock is now tracked. Opening value ₵${formatCents(value)}.',
        );
      }
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManage = ref.watch(permissionsProvider).can('accounting.manage');
    return AccountingPage(
      title: 'Stock value',
      subtitle: 'What the stock on your shelves is worth, at what it cost.',
      child: AsyncValueView<StockValueReport>(
        value: ref.watch(stockValueProvider),
        onRetry: () => ref.invalidate(stockValueProvider),
        data: (r) => r.perpetual
            ? _Tracked(report: r)
            : _Off(canManage: canManage, busy: _busy, onEnable: _enable),
      ),
    );
  }
}

class _Off extends StatelessWidget {
  const _Off({required this.canManage, required this.busy, required this.onEnable});
  final bool canManage;
  final bool busy;
  final VoidCallback onEnable;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Stock is not tracked in your books yet',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Right now, what you buy counts as Food cost when you record it. That is simple, but your profit '
                'for a month moves with how much you bought, not how much you sold.\n\n'
                'Tracking stock in the books fixes that: stock you buy sits on the shelf as an asset, and only '
                'what you actually sell (or waste) becomes cost. Items whose stock is not tracked at the till '
                'carry on as they are.',
                style: TextStyle(color: AppColors.charcoal600, height: 1.4),
              ),
              const SizedBox(height: 16),
              if (canManage)
                FilledButton.icon(
                  onPressed: busy ? null : onEnable,
                  icon: const Icon(Icons.inventory_2_outlined, size: 18),
                  label: Text(busy ? 'Valuing your stock…' : 'Track stock value in the books'),
                )
              else
                const Text(
                  'A Finance Manager (accounting.manage) can switch this on.',
                  style: TextStyle(color: AppColors.charcoal500),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Tracked extends StatelessWidget {
  const _Tracked({required this.report});
  final StockValueReport report;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final agrees = r.totalValueCents == r.inventoryAccountCents;
    final drifted = r.rows.where((x) => x.drifted).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final w = c.maxWidth > 600 ? (c.maxWidth - 24) / 3 : (c.maxWidth - 12) / 2;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: w,
                  child: KpiTile(
                    label: 'Stock on hand at cost',
                    value: '₵${formatCents(r.totalValueCents)}',
                    icon: Icons.inventory_2_outlined,
                  ),
                ),
                SizedBox(
                  width: w,
                  child: KpiTile(
                    label: 'Counts that differ from the till',
                    value: '$drifted',
                    color: drifted > 0 ? const Color(0xFF9A6B14) : AppColors.charcoal900,
                    icon: Icons.compare_arrows_rounded,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Panel(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              StatusChip(
                agrees ? 'Agrees' : 'Check',
                tone: agrees ? StatusTone.success : StatusTone.warning,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  agrees
                      ? 'This list adds up to the Inventory account in your books.'
                      : 'This list is ₵${formatCents((r.totalValueCents - r.inventoryAccountCents).abs())} away from the Inventory account. A manual journal into Inventory explains the gap.',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        if (r.startedAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Tracked since ${Formatters.dateTime(r.startedAt!)}.',
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ),
        const SizedBox(height: 12),
        if (r.rows.isEmpty)
          const EmptyState(title: 'No stock-tracked items', icon: Icons.inventory_2_outlined)
        else
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < r.rows.length; i++)
                  Container(
                    color: i.isOdd ? AppColors.cream50 : Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r.rows[i].name,
                                style: const TextStyle(fontWeight: FontWeight.w500),
                              ),
                              Text(
                                '${_n(r.rows[i].qty)} in the books'
                                '${r.rows[i].tillQty != null ? ' · ${_n(r.rows[i].tillQty!)} at the till' : ''}'
                                '${r.rows[i].averageCostCents != null ? ' · ₵${formatCents(r.rows[i].averageCostCents!)} each' : ''}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: r.rows[i].drifted
                                      ? const Color(0xFF9A6B14)
                                      : AppColors.charcoal500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        CentsText(r.rows[i].valueCents, weight: FontWeight.w600),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        const Text(
          'At the till, record deliveries as "Purchase" adjustments (with what each cost), damaged stock as '
          '"Damaged", and stock counts as "Adjustment". The books follow within 15 minutes.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
      ],
    );
  }

  static String _n(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
}
