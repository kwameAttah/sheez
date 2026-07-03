import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

/// Bottom-sheet editor for a finance transaction — create (no [initial]) and
/// edit modes. On edit the type control is locked (the server forbids changing
/// a transaction's type) and only the changed keys are sent.
class TransactionEditorSheet extends ConsumerStatefulWidget {
  const TransactionEditorSheet({super.key, this.initial});

  final FinanceTransaction? initial;

  /// Opens the editor with the app's standard bottom-sheet chrome.
  static Future<void> show(BuildContext context,
          {FinanceTransaction? initial}) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => TransactionEditorSheet(initial: initial),
      );

  @override
  ConsumerState<TransactionEditorSheet> createState() =>
      _TransactionEditorSheetState();
}

class _TransactionEditorSheetState
    extends ConsumerState<TransactionEditorSheet> {
  late TransactionType _type;
  String? _categoryId;
  late final TextEditingController _amount;
  late final TextEditingController _description;
  late final TextEditingController _notes;
  late final TextEditingController _vendor;
  late DateTime _date;
  late PaymentMethod _paymentMethod;
  late bool _isPaid;
  bool _saving = false;
  String? _error;

  FinanceTransaction? get _initial => widget.initial;
  bool get _isEdit => _initial != null;

  @override
  void initState() {
    super.initState();
    final t = _initial;
    _type = t?.type ?? TransactionType.expense;
    _categoryId = t?.categoryId;
    _amount =
        TextEditingController(text: t == null ? '' : t.amount.toStringAsFixed(2));
    _description = TextEditingController(text: t?.description ?? '');
    _notes = TextEditingController(text: t?.notes ?? '');
    _vendor = TextEditingController(text: t?.vendor ?? '');
    _date = t?.transactionDate ?? DateTime.now();
    _paymentMethod = t?.paymentMethod ?? PaymentMethod.cash;
    _isPaid = t?.isPaid ?? true;
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    _notes.dispose();
    _vendor.dispose();
    super.dispose();
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    setState(() => _date = picked);
  }

  /// Only the keys the user actually changed — and never `type`, which the
  /// server forbids changing on update.
  Map<String, dynamic> _diff(FinanceTransaction initial, double amount) {
    final patch = <String, dynamic>{};
    if (_categoryId != initial.categoryId) patch['categoryId'] = _categoryId;
    if (amount != initial.amount) patch['amount'] = amount;
    final description = _description.text.trim();
    if (description != initial.description) patch['description'] = description;
    if (!_sameDay(_date, initial.transactionDate)) {
      patch['transactionDate'] = _date.toIso8601String();
    }
    final notes = _notes.text.trim();
    if (notes != (initial.notes ?? '')) {
      patch['notes'] = notes.isEmpty ? null : notes;
    }
    final vendor = _vendor.text.trim();
    if (vendor != (initial.vendor ?? '')) {
      patch['vendor'] = vendor.isEmpty ? null : vendor;
    }
    if (_paymentMethod != initial.paymentMethod) {
      patch['paymentMethod'] = _paymentMethod.wire;
    }
    if (_isPaid != initial.isPaid) patch['isPaid'] = _isPaid;
    return patch;
  }

  Future<void> _save() async {
    final amount = Formatters.parseMoney(_amount.text);
    if (_categoryId == null ||
        amount == null ||
        amount <= 0 ||
        _description.text.trim().isEmpty) {
      setState(() => _error = 'Pick a category, amount and description.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(financeRepositoryProvider);
      final initial = _initial;
      if (initial == null) {
        await repo.createTransaction(
          type: _type,
          categoryId: _categoryId!,
          amount: amount,
          description: _description.text.trim(),
          date: _date,
          notes: _notes.text.trim(),
          vendor: _vendor.text.trim(),
          paymentMethod: _paymentMethod,
          isPaid: _isPaid,
        );
      } else {
        final patch = _diff(initial, amount);
        if (patch.isNotEmpty) await repo.updateTransaction(initial.id, patch);
      }
      ref.invalidate(financeTransactionsProvider);
      ref.invalidate(financeSummaryProvider);
      ref.invalidate(expenseSummaryProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final initial = _initial!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete transaction'),
        content: Text(
            'Delete ${initial.transactionNumber}? This cannot be undone.'),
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
    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(financeRepositoryProvider).deleteTransaction(initial.id);
      ref.invalidate(financeTransactionsProvider);
      ref.invalidate(financeSummaryProvider);
      ref.invalidate(expenseSummaryProvider);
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
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_isEdit ? 'Edit transaction' : 'Record transaction',
                style: AppTypography.display(size: 22)),
            if (_isEdit) ...[
              const SizedBox(height: 4),
              Text(_initial!.transactionNumber,
                  style: AppTypography.mono(
                      size: 12, color: AppColors.charcoal500)),
            ],
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            SegmentedButton<TransactionType>(
              segments: const [
                ButtonSegment(
                    value: TransactionType.expense, label: Text('Expense')),
                ButtonSegment(
                    value: TransactionType.income, label: Text('Income')),
              ],
              selected: {_type},
              // The server forbids changing a transaction's type on update.
              onSelectionChanged: _isEdit
                  ? null
                  : (s) => setState(() {
                        _type = s.first;
                        _categoryId = null;
                      }),
            ),
            const SizedBox(height: 14),
            categories.maybeWhen(
              data: (list) {
                // Active categories of the current type — but keep the
                // transaction's own category selectable even if it has been
                // deactivated since, so the prefill stays valid.
                final filtered = list
                    .where((c) =>
                        c.type == _type &&
                        (c.isActive || c.id == _categoryId))
                    .toList();
                final ids = filtered.map((c) => c.id).toSet();
                return InputDecorator(
                  decoration: const InputDecoration(labelText: 'Category'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: ids.contains(_categoryId) ? _categoryId : null,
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
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration:
                  const InputDecoration(labelText: 'Amount', prefixText: '₵ '),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _description,
              decoration: const InputDecoration(labelText: 'Description'),
            ),
            const SizedBox(height: 14),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Date'),
              child: InkWell(
                onTap: _pickDate,
                child: Row(
                  children: [
                    Expanded(child: Text(Formatters.date(_date))),
                    const Icon(Icons.event_rounded,
                        size: 18, color: AppColors.charcoal500),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _notes,
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _vendor,
              decoration:
                  const InputDecoration(labelText: 'Vendor (optional)'),
            ),
            const SizedBox(height: 14),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Payment method'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<PaymentMethod>(
                  isExpanded: true,
                  value: _paymentMethod,
                  items: [
                    for (final m in PaymentMethod.values)
                      DropdownMenuItem(value: m, child: Text(m.label)),
                  ],
                  onChanged: (v) =>
                      setState(() => _paymentMethod = v ?? _paymentMethod),
                ),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Paid'),
              value: _isPaid,
              onChanged: (v) => setState(() => _isPaid = v),
            ),
            const SizedBox(height: 8),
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
              const SizedBox(height: 10),
              SizedBox(
                height: 46,
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : _delete,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    side: const BorderSide(color: AppColors.danger),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Delete'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
