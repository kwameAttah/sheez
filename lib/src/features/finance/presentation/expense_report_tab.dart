import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

/// Expenses → Report: P&L and expense breakdown for a locally selected window
/// (deliberately NOT coupled to the Reports page's `reportPeriodProvider`).
class ExpenseReportTab extends ConsumerWidget {
  const ExpenseReportTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(expenseSummaryProvider);
    // POS revenue loads in parallel; the P&L renders immediately and fills the
    // "Sales revenue (POS)" line in when it arrives (null until then).
    final posRevenue = ref.watch(expensePosRevenueProvider).valueOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: _RangeSelector(),
        ),
        Expanded(
          child: AsyncValueView<TransactionSummary>(
            value: summary,
            onRetry: () {
              ref.invalidate(expenseSummaryProvider);
              ref.invalidate(expensePosRevenueProvider);
            },
            isEmpty: (s) =>
                s.byCategory.isEmpty &&
                s.totalIncome == 0 &&
                s.totalExpenses == 0 &&
                (posRevenue ?? 0) == 0,
            empty: const EmptyState(
              title: 'No activity in this range',
              message:
                  'POS sales, income and expenses in the selected window appear here.',
              icon: Icons.query_stats_rounded,
            ),
            data: (s) => ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: [
                _PnlCard(summary: s, posRevenue: posRevenue),
                const SizedBox(height: 12),
                _ExpenseBreakdownCard(summary: s),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// This month / Last month / YTD presets plus a custom range picker (adapted
/// from `ReportRangeSelector`, but writing to the expense-report providers).
class _RangeSelector extends ConsumerWidget {
  const _RangeSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(expenseReportPeriodProvider);
    final custom = ref.watch(expenseReportCustomRangeProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ExpenseReportPeriod>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                  value: ExpenseReportPeriod.thisMonth,
                  label: Text('This month')),
              ButtonSegment(
                  value: ExpenseReportPeriod.lastMonth,
                  label: Text('Last month')),
              ButtonSegment(
                  value: ExpenseReportPeriod.ytd, label: Text('YTD')),
              ButtonSegment(
                  value: ExpenseReportPeriod.custom, label: Text('Custom')),
            ],
            selected: {period},
            onSelectionChanged: (s) => _onSelect(context, ref, s.first),
          ),
        ),
        if (period == ExpenseReportPeriod.custom) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              avatar: const Icon(Icons.date_range_rounded, size: 18),
              label: Text(_rangeLabel(custom)),
              onPressed: () => _pickCustom(context, ref),
            ),
          ),
        ],
      ],
    );
  }

  /// Human label for the chip: a single day shows one date, a span shows both.
  static String _rangeLabel(({DateTime start, DateTime end})? r) {
    if (r == null) return 'Pick dates';
    final sameDay = r.start.year == r.end.year &&
        r.start.month == r.end.month &&
        r.start.day == r.end.day;
    return sameDay
        ? Formatters.date(r.start)
        : '${Formatters.date(r.start)} – ${Formatters.date(r.end)}';
  }

  Future<void> _onSelect(
      BuildContext context, WidgetRef ref, ExpenseReportPeriod p) async {
    if (p == ExpenseReportPeriod.custom) {
      await _pickCustom(context, ref);
      return;
    }
    ref.read(expenseReportPeriodProvider.notifier).state = p;
  }

  /// Opens the range picker; commits `custom` only if the user picks a window
  /// (cancel leaves the current period untouched).
  Future<void> _pickCustom(BuildContext context, WidgetRef ref) async {
    final now = DateTime.now();
    final existing = ref.read(expenseReportCustomRangeProvider);
    final initial = existing != null
        ? DateTimeRange(start: existing.start, end: existing.end)
        : DateTimeRange(start: DateTime(now.year, now.month, 1), end: now);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange: initial,
    );
    if (picked == null) return;
    ref.read(expenseReportCustomRangeProvider.notifier).state =
        (start: picked.start, end: picked.end);
    ref.read(expenseReportPeriodProvider.notifier).state =
        ExpenseReportPeriod.custom;
  }
}

class _PnlCard extends StatelessWidget {
  const _PnlCard({required this.summary, this.posRevenue});
  final TransactionSummary summary;

  /// POS takings for the window; null while still loading.
  final double? posRevenue;

  @override
  Widget build(BuildContext context) {
    final income = summary.byCategory
        .where((c) => c.type == TransactionType.income)
        .toList();
    final expenses = summary.byCategory
        .where((c) => c.type == TransactionType.expense)
        .toList();
    final pos = posRevenue ?? 0;
    // Total revenue = POS sales + any manually logged finance income.
    final totalRevenue = pos + summary.totalIncome;
    final net = totalRevenue - summary.totalExpenses;
    // Guard the margin against zero revenue (division by zero).
    final margin = totalRevenue > 0 ? (net / totalRevenue) * 100 : null;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Profit & loss', style: AppTypography.display(size: 18)),
          const SizedBox(height: 12),
          _row('Sales revenue (POS)', pos),
          if (income.isNotEmpty) ...[
            const SizedBox(height: 6),
            const Text('Other income',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
            for (final c in income) _row(c.categoryName, c.total),
          ],
          _totalRow('Total Revenue', totalRevenue, AppColors.sage600),
          const Divider(height: 24),
          for (final c in expenses) _row(c.categoryName, c.total),
          _totalRow('Total Expenses', summary.totalExpenses, AppColors.danger),
          const Divider(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Net profit',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              MoneyText(net,
                  size: 16,
                  weight: FontWeight.w700,
                  color: net >= 0 ? AppColors.brand600 : AppColors.danger),
            ],
          ),
          if (margin != null) ...[
            const SizedBox(height: 4),
            Text('Profit margin ${margin.toStringAsFixed(1)}%',
                style: const TextStyle(
                    fontSize: 12, color: AppColors.charcoal500)),
          ],
          const SizedBox(height: 8),
          const Text(
            'Sales come from the POS. Expenses include auto-logged ingredient '
            'purchases from the kitchen.',
            style: TextStyle(fontSize: 11, color: AppColors.charcoal400),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, double value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            MoneyText(value, size: 14),
          ],
        ),
      );

  Widget _totalRow(String label, double value, Color color) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            MoneyText(value, size: 15, weight: FontWeight.w700, color: color),
          ],
        ),
      );
}

class _ExpenseBreakdownCard extends StatelessWidget {
  const _ExpenseBreakdownCard({required this.summary});
  final TransactionSummary summary;

  @override
  Widget build(BuildContext context) {
    final expenses = [
      ...summary.byCategory.where((c) => c.type == TransactionType.expense),
    ]..sort((a, b) => b.total.compareTo(a.total));
    final total = summary.totalExpenses;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Expense breakdown', style: AppTypography.display(size: 18)),
          const SizedBox(height: 12),
          if (expenses.isEmpty)
            const Text('No expenses in this range.',
                style: TextStyle(color: AppColors.charcoal500)),
          for (final c in expenses) ...[
            Row(
              children: [
                Expanded(
                  child: Text(c.categoryName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                MoneyText(c.total, size: 14),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '${c.count} txn${c.count == 1 ? '' : 's'} · '
              '${total > 0 ? (c.total / total * 100).toStringAsFixed(1) : '0.0'}% of total',
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: total > 0 ? (c.total / total).clamp(0.0, 1.0) : 0,
                minHeight: 6,
                backgroundColor: AppColors.cream200,
                color: AppColors.brand500,
              ),
            ),
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}
