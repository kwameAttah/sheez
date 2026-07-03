import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

String _monthLabel(DateTime month) => DateFormat('MMMM y').format(month);

/// Monthly spend-vs-plan budgets. The month selector drives
/// [budgetsMonthProvider], which keeps every query (and every budget created
/// here) on canonical calendar-month bounds — the server matches budget
/// periods by exact equality.
class BudgetsPage extends ConsumerWidget {
  const BudgetsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(budgetsMonthProvider);
    final budgets = ref.watch(budgetVsActualProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New budget'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Text('Budgets', style: AppTypography.display(size: 26)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                IconButton(
                  onPressed: () => ref
                      .read(budgetsMonthProvider.notifier)
                      .state = DateTime(month.year, month.month - 1, 1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  tooltip: 'Previous month',
                ),
                Expanded(
                  child: Center(
                    child: Text(_monthLabel(month),
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ),
                IconButton(
                  onPressed: () => ref
                      .read(budgetsMonthProvider.notifier)
                      .state = DateTime(month.year, month.month + 1, 1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  tooltip: 'Next month',
                ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<BudgetVsActualResult>(
              value: budgets,
              onRetry: () => ref.invalidate(budgetVsActualProvider),
              isEmpty: (d) => d.budgets.isEmpty,
              empty: EmptyState(
                title: 'No budgets for ${_monthLabel(month)}',
                message: 'Tap + to plan spend for a category.',
                icon: Icons.donut_small_outlined,
              ),
              data: (result) => ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
                children: [
                  _TotalsRow(result: result),
                  const SizedBox(height: 12),
                  for (final b in result.budgets) ...[
                    _BudgetCard(
                      budget: b,
                      onTap: () => _openEditor(context, initial: b),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openEditor(BuildContext context, {Budget? initial}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => BudgetEditorSheet(initial: initial),
    );
  }
}

class _TotalsRow extends StatelessWidget {
  const _TotalsRow({required this.result});
  final BudgetVsActualResult result;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _card('Budget', result.totalBudget, AppColors.brand600),
        const SizedBox(width: 10),
        _card('Actual', result.totalActual, AppColors.charcoal900),
        const SizedBox(width: 10),
        _card('Variance', result.totalVariance,
            result.totalVariance >= 0 ? AppColors.sage600 : AppColors.danger),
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

class _BudgetCard extends StatelessWidget {
  const _BudgetCard({required this.budget, this.onTap});
  final Budget budget;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final b = budget;
    final pct = b.budgetAmount == 0
        ? 0.0
        : (b.actualAmount / b.budgetAmount).clamp(0.0, 1.5);
    final over = b.isOver;
    return AppCard(
      onTap: onTap,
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
  }
}

/// Create/edit sheet for one category budget. Creation always uses the
/// selected month's canonical bounds; edit only patches amount + notes.
class BudgetEditorSheet extends ConsumerStatefulWidget {
  const BudgetEditorSheet({super.key, this.initial});
  final Budget? initial;

  @override
  ConsumerState<BudgetEditorSheet> createState() => _BudgetEditorSheetState();
}

class _BudgetEditorSheetState extends ConsumerState<BudgetEditorSheet> {
  String? _categoryId;
  late final TextEditingController _amount;
  late final TextEditingController _notes;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.initial != null;

  @override
  void initState() {
    super.initState();
    _categoryId = widget.initial?.categoryId;
    _amount = TextEditingController(
        text: widget.initial?.budgetAmount.toStringAsFixed(2) ?? '');
    _notes = TextEditingController(text: widget.initial?.notes ?? '');
  }

  @override
  void dispose() {
    _amount.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = Formatters.parseMoney(_amount.text);
    if (_categoryId == null || amount == null || amount <= 0) {
      setState(() => _error = 'Pick a category and enter an amount.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(financeRepositoryProvider);
      final notes = _notes.text.trim();
      if (_isEdit) {
        await repo.updateBudget(widget.initial!.id,
            budgetAmount: amount, notes: notes);
      } else {
        final month = ref.read(budgetsMonthProvider);
        await repo.createBudget(
          categoryId: _categoryId!,
          budgetAmount: amount,
          periodStart: month,
          periodEnd: DateTime(month.year, month.month + 1, 0),
          notes: notes.isEmpty ? null : notes,
        );
      }
      ref.invalidate(budgetVsActualProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      // Includes the 409 when the category already has this month's budget.
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final b = widget.initial!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete budget?'),
        content:
            Text("This removes the ${b.categoryName} budget for this month."),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(financeRepositoryProvider).deleteBudget(b.id);
      ref.invalidate(budgetVsActualProvider);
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
          Text(_isEdit ? 'Edit budget' : 'New budget',
              style: AppTypography.display(size: 22)),
          if (_isEdit) ...[
            const SizedBox(height: 4),
            Text(widget.initial!.categoryName,
                style: const TextStyle(color: AppColors.charcoal500)),
          ],
          const SizedBox(height: 16),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          if (!_isEdit) ...[
            categories.maybeWhen(
              data: (list) {
                // Active categories only, expenses first — budgets are
                // overwhelmingly expense plans.
                final active = list.where((c) => c.isActive).toList()
                  ..sort((a, b) {
                    if (a.type != b.type) {
                      return a.type == TransactionType.expense ? -1 : 1;
                    }
                    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
                  });
                return InputDecorator(
                  decoration: const InputDecoration(labelText: 'Category'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: _categoryId,
                      hint: const Text('Select category'),
                      items: [
                        for (final c in active)
                          DropdownMenuItem(
                            value: c.id,
                            child: Text(c.type == TransactionType.income
                                ? '${c.name} (income)'
                                : c.name),
                          ),
                      ],
                      onChanged: (v) => setState(() => _categoryId = v),
                    ),
                  ),
                );
              },
              orElse: () => const SkeletonField(),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration:
                const InputDecoration(labelText: 'Amount', prefixText: '₵ '),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _notes,
            decoration: const InputDecoration(labelText: 'Notes'),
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
          if (_isEdit) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: _saving ? null : _delete,
              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              child: const Text('Delete budget'),
            ),
          ],
        ],
      ),
    );
  }
}
