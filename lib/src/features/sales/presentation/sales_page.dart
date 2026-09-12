import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/customer_note_card.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/stat_card.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../pos/presentation/receipt_document.dart';
import '../../settings/data/settings_repository.dart';
import '../data/sales_repository.dart';

class SalesPage extends ConsumerStatefulWidget {
  const SalesPage({super.key});

  @override
  ConsumerState<SalesPage> createState() => _SalesPageState();
}

class _SalesPageState extends ConsumerState<SalesPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sales = ref.watch(salesListProvider);

    // Jump back to the top whenever the page number changes.
    ref.listen<int>(salesQueryProvider.select((q) => q.page), (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(salesStatsProvider);
        ref.invalidate(salesListProvider);
        await ref.read(salesListProvider.future);
      },
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Text('Sales', style: AppTypography.display(size: 26)),
            ),
          ),
          const SliverToBoxAdapter(child: _PeriodFilter()),
          const SliverToBoxAdapter(child: _StatsSection()),
          const SliverToBoxAdapter(child: SizedBox(height: 8)),
          _listSliver(sales),
          const SliverToBoxAdapter(child: _Pager()),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  Widget _listSliver(AsyncValue<Paginated<Sale>> sales) {
    return sales.when(
      loading: () => const SliverToBoxAdapter(
        child: SkeletonList(items: 5, padding: EdgeInsets.fromLTRB(20, 8, 20, 8)),
      ),
      error: (err, _) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: ErrorState(
            message: err is ApiException
                ? err.message
                : "We couldn't load this right now.",
            onRetry: () => ref.invalidate(salesListProvider),
          ),
        ),
      ),
      data: (page) {
        if (page.items.isEmpty) {
          return const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 56),
              child: EmptyState(
                title: 'No sales here',
                message: 'No sales for the selected period.',
                icon: Icons.receipt_long_rounded,
              ),
            ),
          );
        }
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          sliver: SliverList.separated(
            itemCount: page.items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) => _SaleTile(sale: page.items[i]),
          ),
        );
      },
    );
  }
}

/// Today / Week / Month / Custom selector. "Custom" opens a date-range picker;
/// the chosen range is shown as a tappable chip that re-opens the picker.
class _PeriodFilter extends ConsumerWidget {
  const _PeriodFilter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(salesQueryProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<SalesPeriod>(
              segments: const [
                ButtonSegment(value: SalesPeriod.today, label: Text('Today')),
                ButtonSegment(value: SalesPeriod.week, label: Text('Week')),
                ButtonSegment(value: SalesPeriod.month, label: Text('Month')),
                ButtonSegment(value: SalesPeriod.custom, label: Text('Custom')),
              ],
              selected: {q.period},
              showSelectedIcon: false,
              onSelectionChanged: (sel) => _onSelect(context, ref, sel.first, q),
            ),
          ),
          if (q.period == SalesPeriod.custom &&
              q.customStart != null &&
              q.customEnd != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: ActionChip(
                avatar: const Icon(Icons.date_range_rounded, size: 18),
                label: Text(
                    '${Formatters.date(q.customStart!)} – ${Formatters.date(q.customEnd!)}'),
                onPressed: () => _pickCustom(context, ref, q),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _onSelect(
      BuildContext context, WidgetRef ref, SalesPeriod p, SalesQuery q) async {
    if (p == SalesPeriod.custom) {
      await _pickCustom(context, ref, q);
      return;
    }
    ref.read(salesQueryProvider.notifier).state = q.copyWith(period: p, page: 1);
  }

  Future<void> _pickCustom(
      BuildContext context, WidgetRef ref, SalesQuery q) async {
    final now = DateTime.now();
    final initial = (q.customStart != null && q.customEnd != null)
        ? DateTimeRange(start: q.customStart!, end: q.customEnd!)
        : DateTimeRange(start: now.subtract(const Duration(days: 6)), end: now);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange: initial,
    );
    if (picked == null) return;
    ref.read(salesQueryProvider.notifier).state = q.copyWith(
      period: SalesPeriod.custom,
      customStart: picked.start,
      customEnd: picked.end,
      page: 1,
    );
  }
}

/// Stat cards for the selected window. Hidden silently if the stats call fails
/// (e.g. a transient error) so the list below always remains usable.
class _StatsSection extends ConsumerWidget {
  const _StatsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(salesStatsProvider);
    return stats.when(
      loading: () => const SkeletonStatGrid(items: 3),
      error: (_, __) => const SizedBox.shrink(),
      data: (s) => _StatsCards(stats: s),
    );
  }
}

class _StatsCards extends StatelessWidget {
  const _StatsCards({required this.stats});
  final SalesStats stats;

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      StatCard(
        label: 'Revenue',
        value: Formatters.money(stats.revenue),
        icon: Icons.payments_rounded,
        tone: AppColors.brand500,
      ),
      StatCard(
        label: 'Transactions',
        value: Formatters.number(stats.transactions),
        icon: Icons.receipt_long_rounded,
        tone: AppColors.sage500,
      ),
      StatCard(
        label: 'Avg sale',
        value: Formatters.money(stats.avgSale),
        icon: Icons.trending_up_rounded,
        tone: AppColors.info,
      ),
    ];
    return LayoutBuilder(
      builder: (context, c) {
        // Mobile: horizontal carousel of stat cards.
        if (c.maxWidth < 600) {
          return SizedBox(
            height: 120,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              physics: const BouncingScrollPhysics(),
              itemCount: cards.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) => SizedBox(width: 160, child: cards[i]),
            ),
          );
        }
        // Tablet / desktop: 3-column grid.
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            childAspectRatio: 1.7,
            children: cards,
          ),
        );
      },
    );
  }
}

/// Prev / "Page X of Y" / Next. Hidden when there's a single page. Mirrors the
/// Audit page pager.
class _Pager extends ConsumerWidget {
  const _Pager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pagination = ref.watch(salesListProvider).valueOrNull?.pagination;
    if (pagination == null || pagination.totalPages <= 1) {
      return const SizedBox.shrink();
    }
    void go(int page) =>
        ref.read(salesQueryProvider.notifier).update((q) => q.copyWith(page: page));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          TextButton.icon(
            onPressed: pagination.page > 1 ? () => go(pagination.page - 1) : null,
            icon: const Icon(Icons.chevron_left_rounded),
            label: const Text('Prev'),
          ),
          Text('Page ${pagination.page} of ${pagination.totalPages}',
              style: const TextStyle(color: AppColors.charcoal500)),
          TextButton(
            onPressed: pagination.hasMore ? () => go(pagination.page + 1) : null,
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Next'),
              Icon(Icons.chevron_right_rounded),
            ]),
          ),
        ],
      ),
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
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(sale.receiptNumber,
                          style: AppTypography.mono(
                              size: 13, weight: FontWeight.w700)),
                      if (sale.isVoided)
                        const StatusChip('Voided', tone: StatusTone.danger)
                      else
                        StatusChip(sale.paymentMethod.label,
                            tone: StatusTone.neutral),
                      if (sale.pendingSync)
                        const StatusChip('Pending sync', tone: StatusTone.warning),
                    ],
                  ),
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
    // Carried across from the online order this sale settled — the only place a
    // storefront customer's own words survive once the order has been closed.
    final note = sale.customerNotes?.trim() ?? '';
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
              if (sale.pendingSync) ...[
                const SizedBox(width: 6),
                const StatusChip('Pending sync', tone: StatusTone.warning),
              ],
            ],
          ),
          Text(Formatters.dateTime(sale.createdAt),
              style: const TextStyle(color: AppColors.charcoal500)),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 14),
            CustomerNoteCard(note: note),
          ],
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
              printEnabledReceipts(sale, settings);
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
      ref.invalidate(salesStatsProvider);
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
