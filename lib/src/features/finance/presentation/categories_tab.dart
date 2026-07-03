import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

/// The server's `ExpenseCategory` enum (`server/src/constants/enums.ts`) with
/// human labels. Hardcoded because the server exposes no endpoint for it —
/// keep in sync when the server enum changes.
const kExpenseParentCategories = <({String wire, String label})>[
  (wire: 'FOOD_PURCHASES', label: 'Food purchases'),
  (wire: 'BEVERAGE_PURCHASES', label: 'Beverage purchases'),
  (wire: 'PACKAGING', label: 'Packaging'),
  (wire: 'SALARIES', label: 'Salaries'),
  (wire: 'WAGES', label: 'Wages'),
  (wire: 'PAYROLL_TAX', label: 'Payroll tax'),
  (wire: 'STAFF_BENEFITS', label: 'Staff benefits'),
  (wire: 'RENT', label: 'Rent'),
  (wire: 'UTILITIES_ELECTRIC', label: 'Utilities — electricity'),
  (wire: 'UTILITIES_WATER', label: 'Utilities — water'),
  (wire: 'UTILITIES_GAS', label: 'Utilities — gas'),
  (wire: 'UTILITIES_INTERNET', label: 'Utilities — internet'),
  (wire: 'EQUIPMENT_MAINTENANCE', label: 'Equipment maintenance'),
  (wire: 'EQUIPMENT_PURCHASE', label: 'Equipment purchase'),
  (wire: 'CLEANING_SUPPLIES', label: 'Cleaning supplies'),
  (wire: 'KITCHEN_SUPPLIES', label: 'Kitchen supplies'),
  (wire: 'OFFICE_SUPPLIES', label: 'Office supplies'),
  (wire: 'ADVERTISING', label: 'Advertising'),
  (wire: 'PROMOTIONS', label: 'Promotions'),
  (wire: 'INSURANCE', label: 'Insurance'),
  (wire: 'LICENSES_PERMITS', label: 'Licenses & permits'),
  (wire: 'PROFESSIONAL_FEES', label: 'Professional fees'),
  (wire: 'BANK_CHARGES', label: 'Bank charges'),
  (wire: 'SOFTWARE_SUBSCRIPTIONS', label: 'Software subscriptions'),
  (wire: 'DELIVERY_COSTS', label: 'Delivery costs'),
  (wire: 'PETTY_CASH', label: 'Petty cash'),
  (wire: 'MISCELLANEOUS', label: 'Miscellaneous'),
];

/// Human label for a `parentCategory` wire value, falling back to a prettified
/// form of the raw key for values the const list doesn't know yet.
String parentCategoryLabel(String wire) {
  for (final p in kExpenseParentCategories) {
    if (p.wire == wire) return p.label;
  }
  final pretty = wire.toLowerCase().replaceAll('_', ' ');
  return pretty.isEmpty
      ? wire
      : pretty[0].toUpperCase() + pretty.substring(1);
}

/// Expenses → Categories: manage the income/expense category list.
class CategoriesTab extends ConsumerStatefulWidget {
  const CategoriesTab({super.key});

  @override
  ConsumerState<CategoriesTab> createState() => _CategoriesTabState();
}

class _CategoriesTabState extends ConsumerState<CategoriesTab> {
  TransactionType? _filter;

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(financeCategoriesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => CategoryEditorSheet.show(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Category'),
      ),
      body: AsyncValueView<List<FinanceCategory>>(
        value: categories,
        onRetry: () => ref.invalidate(financeCategoriesProvider),
        isEmpty: (d) => d.isEmpty,
        empty: const EmptyState(
          title: 'No categories yet',
          message: 'Tap + to add income and expense categories.',
          icon: Icons.category_outlined,
        ),
        data: (list) {
          final visible = _filter == null
              ? list
              : list.where((c) => c.type == _filter).toList();
          final income = visible
              .where((c) => c.type == TransactionType.income)
              .toList();
          final expense = visible
              .where((c) => c.type == TransactionType.expense)
              .toList();
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('All'),
                    selected: _filter == null,
                    onSelected: (_) => setState(() => _filter = null),
                  ),
                  for (final t in TransactionType.values)
                    ChoiceChip(
                      label: Text(t.label),
                      selected: _filter == t,
                      onSelected: (_) => setState(() => _filter = t),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (visible.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Text('No categories match this filter.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.charcoal500)),
                ),
              if (income.isNotEmpty) ...[
                const _SectionHeader('Income'),
                for (final c in income) ...[
                  _CategoryTile(
                    category: c,
                    onTap: () => CategoryEditorSheet.show(context, initial: c),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
              if (expense.isNotEmpty) ...[
                const _SectionHeader('Expense'),
                for (final c in expense) ...[
                  _CategoryTile(
                    category: c,
                    onTap: () => CategoryEditorSheet.show(context, initial: c),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ],
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
      child: Text(
        label.toUpperCase(),
        style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal400,
            letterSpacing: 0.6),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.category, required this.onTap});

  final FinanceCategory category;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final income = category.type == TransactionType.income;
    final subtitle = [
      if (category.parentCategory != null)
        parentCategoryLabel(category.parentCategory!),
      '${category.transactionCount} '
          'transaction${category.transactionCount == 1 ? '' : 's'}',
    ].join(' · ');
    return ListTile(
      onTap: onTap,
      tileColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.cream100),
      ),
      leading: Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: income ? AppColors.sage100 : const Color(0xFFF8E3E3),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
            income ? Icons.south_west_rounded : Icons.north_east_rounded,
            size: 18,
            color: income ? AppColors.sage600 : AppColors.danger),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(category.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (!category.isActive) ...[
            const SizedBox(width: 8),
            const StatusChip('Inactive'),
          ],
        ],
      ),
      subtitle: Text(subtitle,
          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
    );
  }
}

/// Bottom-sheet editor for a finance category — create (no [initial]) and
/// edit modes. Type is create-only; `parentCategory` applies to expense
/// categories only. Duplicate names 409 (case-insensitive) — shown inline.
class CategoryEditorSheet extends ConsumerStatefulWidget {
  const CategoryEditorSheet({super.key, this.initial});

  final FinanceCategory? initial;

  /// Opens the editor with the app's standard bottom-sheet chrome.
  static Future<void> show(BuildContext context, {FinanceCategory? initial}) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => CategoryEditorSheet(initial: initial),
      );

  @override
  ConsumerState<CategoryEditorSheet> createState() =>
      _CategoryEditorSheetState();
}

class _CategoryEditorSheetState extends ConsumerState<CategoryEditorSheet> {
  late TransactionType _type;
  late final TextEditingController _name;
  late final TextEditingController _description;
  String? _parentCategory;
  late bool _isActive;
  bool _saving = false;
  String? _error;

  FinanceCategory? get _initial => widget.initial;
  bool get _isEdit => _initial != null;

  @override
  void initState() {
    super.initState();
    final c = _initial;
    _type = c?.type ?? TransactionType.expense;
    _name = TextEditingController(text: c?.name ?? '');
    _description = TextEditingController(text: c?.description ?? '');
    _parentCategory = c?.parentCategory;
    _isActive = c?.isActive ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name.');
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
        await repo.createCategory(
          name: name,
          type: _type,
          parentCategory:
              _type == TransactionType.expense ? _parentCategory : null,
          description: _description.text.trim(),
        );
      } else {
        final patch = <String, dynamic>{};
        if (name != initial.name) patch['name'] = name;
        if (_type == TransactionType.expense &&
            _parentCategory != initial.parentCategory) {
          patch['parentCategory'] = _parentCategory; // null clears it
        }
        final description = _description.text.trim();
        if (description != (initial.description ?? '')) {
          patch['description'] = description.isEmpty ? null : description;
        }
        if (_isActive != initial.isActive) patch['isActive'] = _isActive;
        if (patch.isNotEmpty) await repo.updateCategory(initial.id, patch);
      }
      ref.invalidate(financeCategoriesProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final initial = _initial!;
    final inUse = initial.transactionCount > 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(inUse ? 'Deactivate category' : 'Delete category'),
        content: Text(inUse
            ? '"${initial.name}" has ${initial.transactionCount} '
                'transaction${initial.transactionCount == 1 ? '' : 's'}, so '
                'it will be deactivated instead of deleted.'
            : 'Delete "${initial.name}"? This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(inUse ? 'Deactivate' : 'Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // The server soft-deactivates in-use categories and says which
      // happened ("Category deleted" vs "Category deactivated").
      final message =
          await ref.read(financeRepositoryProvider).deleteCategory(initial.id);
      ref.invalidate(financeCategoriesProvider);
      if (mounted) Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep an unknown (newer-than-this-build) parent value selectable so the
    // prefill never breaks the dropdown.
    final knownParent =
        kExpenseParentCategories.any((p) => p.wire == _parentCategory);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_isEdit ? 'Edit category' : 'New category',
                style: AppTypography.display(size: 22)),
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
              // Type is create-only.
              onSelectionChanged: _isEdit
                  ? null
                  : (s) => setState(() {
                        _type = s.first;
                        if (_type == TransactionType.income) {
                          _parentCategory = null;
                        }
                      }),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            if (_type == TransactionType.expense) ...[
              const SizedBox(height: 14),
              InputDecorator(
                decoration:
                    const InputDecoration(labelText: 'Group (optional)'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String?>(
                    isExpanded: true,
                    value: _parentCategory,
                    items: [
                      const DropdownMenuItem<String?>(
                          value: null, child: Text('None')),
                      if (_parentCategory != null && !knownParent)
                        DropdownMenuItem<String?>(
                            value: _parentCategory,
                            child: Text(parentCategoryLabel(_parentCategory!))),
                      for (final p in kExpenseParentCategories)
                        DropdownMenuItem<String?>(
                            value: p.wire, child: Text(p.label)),
                    ],
                    onChanged: (v) => setState(() => _parentCategory = v),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _description,
              decoration:
                  const InputDecoration(labelText: 'Description (optional)'),
            ),
            if (_isEdit)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                value: _isActive,
                onChanged: (v) => setState(() => _isActive = v),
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
