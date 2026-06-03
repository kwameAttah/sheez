import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

class FinancePage extends ConsumerWidget {
  const FinancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Finance', style: AppTypography.display(size: 26)),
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
                  Tab(text: 'Daily Cash'),
                  Tab(text: 'Budgets'),
                  Tab(text: 'Vendors'),
                  Tab(text: 'Invoices'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _TransactionsTab(),
              _DailyCashTab(),
              _BudgetsTab(),
              _VendorsTab(),
              _InvoicesTab(),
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

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Record'),
      ),
      body: AsyncValueView<Paginated<FinanceTransaction>>(
        value: txns,
        onRetry: () => ref.invalidate(financeTransactionsProvider),
        isEmpty: (d) => d.items.isEmpty,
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
            for (final t in page.items) ...[
              _TxnTile(txn: t),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _TxnEditor(),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.summary});
  final TransactionSummary summary;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _card('Income', summary.totalIncome, AppColors.sage600),
        const SizedBox(width: 10),
        _card('Expense', summary.totalExpense, AppColors.danger),
        const SizedBox(width: 10),
        _card('Net', summary.netAmount,
            summary.netAmount >= 0 ? AppColors.brand600 : AppColors.danger),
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
  const _TxnTile({required this.txn});
  final FinanceTransaction txn;

  @override
  Widget build(BuildContext context) {
    final income = txn.type == TransactionType.income;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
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
                income ? Icons.south_west_rounded : Icons.north_east_rounded,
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
                Text(
                  '${txn.categoryName ?? txn.type.label} · '
                  '${Formatters.smartDate(txn.transactionDate)}',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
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
    );
  }
}

class _TxnEditor extends ConsumerStatefulWidget {
  const _TxnEditor();

  @override
  ConsumerState<_TxnEditor> createState() => _TxnEditorState();
}

class _TxnEditorState extends ConsumerState<_TxnEditor> {
  TransactionType _type = TransactionType.expense;
  String? _categoryId;
  final _amount = TextEditingController();
  final _description = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amount.text.trim());
    if (_categoryId == null || amount == null || amount <= 0 ||
        _description.text.trim().isEmpty) {
      setState(() => _error = 'Pick a category, amount and description.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(financeRepositoryProvider).createTransaction(
            type: _type,
            categoryId: _categoryId!,
            amount: amount,
            description: _description.text.trim(),
          );
      ref.invalidate(financeTransactionsProvider);
      ref.invalidate(financeSummaryProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(financeCategoriesProvider);
    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Record transaction', style: AppTypography.display(size: 22)),
          const SizedBox(height: 16),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          SegmentedButton<TransactionType>(
            segments: const [
              ButtonSegment(value: TransactionType.expense, label: Text('Expense')),
              ButtonSegment(value: TransactionType.income, label: Text('Income')),
            ],
            selected: {_type},
            onSelectionChanged: (s) => setState(() {
              _type = s.first;
              _categoryId = null;
            }),
          ),
          const SizedBox(height: 14),
          categories.maybeWhen(
            data: (list) {
              final filtered = list.where((c) => c.type == _type).toList();
              return InputDecorator(
                decoration: const InputDecoration(labelText: 'Category'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _categoryId,
                    hint: const Text('Select category'),
                    items: [
                      for (final c in filtered)
                        DropdownMenuItem(value: c.id, child: Text(c.name)),
                    ],
                    onChanged: (v) => setState(() => _categoryId = v),
                  ),
                ),
              );
            },
            orElse: () => const SkeletonField(),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration:
                const InputDecoration(labelText: 'Amount', prefixText: '₵ '),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _description,
            decoration: const InputDecoration(labelText: 'Description'),
          ),
          const SizedBox(height: 22),
          SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: Colors.white))
                  : const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------- Daily Cash ----------------

class _DailyCashTab extends ConsumerWidget {
  const _DailyCashTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cash = ref.watch(dailyCashProvider);
    return AsyncValueView<DailyCashRecord?>(
      value: cash,
      onRetry: () => ref.invalidate(dailyCashProvider),
      isEmpty: (d) => d == null,
      empty: const EmptyState(
        title: 'No cash record yet',
        message: "Today's cash reconciliation will appear here once sales begin.",
        icon: Icons.savings_outlined,
      ),
      data: (record) {
        final r = record!;
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(Formatters.date(r.recordDate),
                            style: AppTypography.display(size: 18)),
                      ),
                      StatusChip(r.status.label,
                          tone: switch (r.status) {
                            ReconciliationStatus.balanced => StatusTone.success,
                            ReconciliationStatus.variance => StatusTone.danger,
                            ReconciliationStatus.pending => StatusTone.warning,
                          }),
                    ],
                  ),
                  const Divider(height: 24),
                  _line('Opening cash', r.openingCash),
                  _line('Cash sales', r.totalCashSales),
                  _line('Expected in drawer', r.expectedCash, bold: true),
                  if (r.actualCash != null) _line('Counted', r.actualCash!),
                  if (r.variance != null)
                    _line('Variance', r.variance!,
                        color: r.variance! == 0
                            ? AppColors.sage600
                            : AppColors.danger),
                ],
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => _reconcile(context, ref, r),
              icon: const Icon(Icons.fact_check_rounded),
              label: const Text('Reconcile drawer'),
            ),
          ],
        );
      },
    );
  }

  Widget _line(String label, double amount, {bool bold = false, Color? color}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
            MoneyText(amount, size: bold ? 16 : 14, color: color ?? AppColors.charcoal900),
          ],
        ),
      );

  Future<void> _reconcile(
      BuildContext context, WidgetRef ref, DailyCashRecord r) async {
    final controller = TextEditingController(
        text: (r.actualCash ?? r.expectedCash).toStringAsFixed(2));
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reconcile drawer'),
        content: TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration:
              const InputDecoration(labelText: 'Counted cash', prefixText: '₵ '),
          autofocus: true,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, double.tryParse(controller.text.trim())),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null) return;
    final dateKey = r.recordDate.toIso8601String().split('T').first;
    try {
      await ref.read(financeRepositoryProvider).reconcile(dateKey, value);
      ref.invalidate(dailyCashProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

// ---------------- Budgets ----------------

class _BudgetsTab extends ConsumerWidget {
  const _BudgetsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final budgets = ref.watch(budgetVsActualProvider);
    return AsyncValueView<List<BudgetVsActual>>(
      value: budgets,
      onRetry: () => ref.invalidate(budgetVsActualProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'No budgets set',
        message: 'Create budgets in the web admin to track spend vs plan.',
        icon: Icons.donut_small_outlined,
      ),
      data: (items) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          final b = items[i];
          final pct = b.budgetAmount == 0
              ? 0.0
              : (b.actualAmount / b.budgetAmount).clamp(0.0, 1.5);
          final over = b.status == 'OVER';
          return AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(b.categoryName,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Text('${Formatters.money(b.actualAmount)} / '
                        '${Formatters.money(b.budgetAmount)}'),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: pct.clamp(0.0, 1.0).toDouble(),
                    minHeight: 8,
                    backgroundColor: AppColors.cream200,
                    color: over ? AppColors.danger : AppColors.sage500,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  over
                      ? 'Over by ${Formatters.money(b.variance.abs())}'
                      : '${Formatters.money(b.variance.abs())} remaining',
                  style: TextStyle(
                      fontSize: 12,
                      color: over ? AppColors.danger : AppColors.charcoal500),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ---------------- Vendors ----------------

class _VendorsTab extends ConsumerWidget {
  const _VendorsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vendors = ref.watch(vendorsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Vendor'),
      ),
      body: AsyncValueView<Paginated<Vendor>>(
        value: vendors,
        onRetry: () => ref.invalidate(vendorsProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No vendors',
          message: 'Add suppliers to track bills and payables.',
          icon: Icons.store_outlined,
        ),
        data: (page) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: page.items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final v = page.items[i];
            return ListTile(
              tileColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.cream100),
              ),
              title: Text(v.name,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(v.contactPerson ?? v.phone ?? '—'),
              trailing: v.outstandingBalance > 0
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        MoneyText(v.outstandingBalance,
                            size: 14, color: AppColors.danger),
                        const Text('outstanding',
                            style: TextStyle(
                                fontSize: 11, color: AppColors.charcoal400)),
                      ],
                    )
                  : const StatusChip('Settled', tone: StatusTone.success),
            );
          },
        ),
      ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final contact = TextEditingController();
    final phone = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New vendor'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 10),
            TextField(
                controller: contact,
                decoration:
                    const InputDecoration(labelText: 'Contact person')),
            const SizedBox(height: 10),
            TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      await ref.read(financeRepositoryProvider).createVendor(
            name: name.text.trim(),
            contactPerson: contact.text.trim(),
            phone: phone.text.trim(),
          );
      ref.invalidate(vendorsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

// ---------------- Invoices ----------------

class _InvoicesTab extends ConsumerWidget {
  const _InvoicesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invoices = ref.watch(vendorInvoicesProvider);
    return AsyncValueView<Paginated<VendorInvoice>>(
      value: invoices,
      onRetry: () => ref.invalidate(vendorInvoicesProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No invoices',
        message: 'Vendor bills and their balances appear here.',
        icon: Icons.request_quote_outlined,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final inv = page.items[i];
          final tone = switch (inv.status) {
            InvoiceStatus.paid => StatusTone.success,
            InvoiceStatus.overdue => StatusTone.danger,
            InvoiceStatus.partiallyPaid => StatusTone.warning,
            InvoiceStatus.cancelled => StatusTone.neutral,
            _ => StatusTone.info,
          };
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cream100),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Text(inv.invoiceNumber,
                            style: AppTypography.mono(
                                size: 13, weight: FontWeight.w700)),
                        const SizedBox(width: 8),
                        StatusChip(inv.status.label, tone: tone),
                      ]),
                      const SizedBox(height: 3),
                      Text(
                        '${inv.vendorName ?? 'Vendor'} · due ${Formatters.date(inv.dueDate)}',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    MoneyText(inv.total, size: 14),
                    if (inv.balance > 0)
                      Text('${Formatters.money(inv.balance)} due',
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.danger)),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
