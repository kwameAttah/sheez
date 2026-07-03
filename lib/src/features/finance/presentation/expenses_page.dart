import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';
import 'categories_tab.dart';
import 'expense_report_tab.dart';
import 'transaction_editor.dart';

/// Expenses — transactions, category management and the P&L / breakdown
/// report. (Daily Cash, Budgets and Vendors live on their own pages.)
class ExpensesPage extends ConsumerWidget {
  const ExpensesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Expenses', style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Transactions'),
                  Tab(text: 'Categories'),
                  Tab(text: 'Report'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _TransactionsTab(),
              CategoriesTab(),
              ExpenseReportTab(),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- Transactions ----------------

class _TransactionsTab extends ConsumerWidget {
  const _TransactionsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final txns = ref.watch(financeTransactionsProvider);
    final summary = ref.watch(financeSummaryProvider);
    final filters = ref.watch(financeTransactionFiltersProvider);
    final hasFilters = filters.type != null || filters.categoryId != null;

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => TransactionEditorSheet.show(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Record'),
      ),
      body: AsyncValueView<Paginated<FinanceTransaction>>(
        value: txns,
        onRetry: () => ref.invalidate(financeTransactionsProvider),
        // A filtered-empty list still shows the filter row (so the filters
        // can be cleared) — only an unfiltered empty book gets the EmptyState.
        isEmpty: (d) => d.items.isEmpty && !hasFilters,
        empty: const EmptyState(
          title: 'No transactions',
          message: 'Record income and expenses to track your books.',
          icon: Icons.account_balance_wallet_outlined,
        ),
        data: (page) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          children: [
            summary.maybeWhen(
              data: (s) => _SummaryRow(summary: s),
              orElse: () => const SizedBox.shrink(),
            ),
            const SizedBox(height: 12),
            const _FilterRow(),
            const SizedBox(height: 12),
            if (page.items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Text('No transactions match these filters.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.charcoal500)),
              ),
            for (final t in page.items) ...[
              _TxnTile(
                txn: t,
                onTap: () => TransactionEditorSheet.show(context, initial: t),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

/// Type chips + category dropdown feeding [financeTransactionFiltersProvider]
/// (equality filters only — covered by the composite indexes).
class _FilterRow extends ConsumerWidget {
  const _FilterRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filters = ref.watch(financeTransactionFiltersProvider);
    final categories =
        ref.watch(financeCategoriesProvider).valueOrNull ?? const [];
    // Category options track the selected type chip.
    final options = filters.type == null
        ? categories
        : categories.where((c) => c.type == filters.type).toList();
    final ids = options.map((c) => c.id).toSet();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ChoiceChip(
          label: const Text('All'),
          selected: filters.type == null,
          onSelected: (_) => _setType(ref, null),
        ),
        for (final t in TransactionType.values)
          ChoiceChip(
            label: Text(t.label),
            selected: filters.type == t,
            onSelected: (_) => _setType(ref, t),
          ),
        if (categories.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.cream200),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String?>(
                value: ids.contains(filters.categoryId)
                    ? filters.categoryId
                    : null,
                items: [
                  const DropdownMenuItem<String?>(
                      value: null, child: Text('All categories')),
                  for (final c in options)
                    DropdownMenuItem<String?>(value: c.id, child: Text(c.name)),
                ],
                onChanged: (v) => ref
                    .read(financeTransactionFiltersProvider.notifier)
                    .state = (type: filters.type, categoryId: v),
              ),
            ),
          ),
      ],
    );
  }

  void _setType(WidgetRef ref, TransactionType? type) {
    // Reset the category filter on a type change (mirrors the editor).
    ref.read(financeTransactionFiltersProvider.notifier).state =
        (type: type, categoryId: null);
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.summary});
  final TransactionSummary summary;

  @override
  Widget build(BuildContext context) {
    // The summary provider is month-to-date, so label it as such.
    final month = DateFormat('MMMM yyyy').format(DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('This month · $month',
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal500)),
        const SizedBox(height: 8),
        Row(
          children: [
            _card('Income', summary.totalIncome, AppColors.sage600),
            const SizedBox(width: 10),
            _card('Expense', summary.totalExpenses, AppColors.danger),
            const SizedBox(width: 10),
            _card('Net', summary.netAmount,
                summary.netAmount >= 0 ? AppColors.brand600 : AppColors.danger),
          ],
        ),
      ],
    );
  }

  Widget _card(String label, double value, Color color) => Expanded(
        child: AppCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MoneyText(value, size: 17, color: color),
              const SizedBox(height: 2),
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );
}

class _TxnTile extends StatelessWidget {
  const _TxnTile({required this.txn, required this.onTap});

  final FinanceTransaction txn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final income = txn.type == TransactionType.income;
    final subtitle = [
      txn.categoryName ?? txn.type.label,
      if (txn.vendor != null && txn.vendor!.isNotEmpty) txn.vendor!,
      Formatters.smartDate(txn.transactionDate),
    ].join(' · ');
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cream100),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: (income ? AppColors.sage100 : const Color(0xFFF8E3E3)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                    income
                        ? Icons.south_west_rounded
                        : Icons.north_east_rounded,
                    size: 18,
                    color: income ? AppColors.sage600 : AppColors.danger),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(txn.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500)),
                  ],
                ),
              ),
              Text(
                '${income ? '+' : '-'}${Formatters.money(txn.amount)}',
                style: AppTypography.mono(
                    size: 15,
                    weight: FontWeight.w700,
                    color: income ? AppColors.sage600 : AppColors.danger),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
