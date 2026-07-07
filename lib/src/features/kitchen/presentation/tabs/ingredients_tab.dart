import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/network/api_response.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/async_value_view.dart';
import '../../../../core/widgets/money_text.dart';
import '../../../../models/enums.dart';
import '../../../../models/kitchen.dart';
import '../../data/kitchen_repository.dart';

class IngredientsTab extends ConsumerStatefulWidget {
  const IngredientsTab({super.key});

  @override
  ConsumerState<IngredientsTab> createState() => _IngredientsTabState();
}

class _IngredientsTabState extends ConsumerState<IngredientsTab> {
  // null = show all categories.
  IngredientCategory? _filter;

  @override
  Widget build(BuildContext context) {
    final ingredients = ref.watch(ingredientsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Ingredient'),
      ),
      body: AsyncValueView<Paginated<Ingredient>>(
        value: ingredients,
        onRetry: () => ref.invalidate(ingredientsProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No ingredients',
          message: 'Add the raw ingredients you buy and their unit cost.',
          icon: Icons.egg_alt_outlined,
        ),
        data: (page) {
          // Categories actually present, in enum order, for the filter chips.
          final present = <IngredientCategory>{
            for (final i in page.items)
              if (i.category != null) i.category!,
          };
          final chips = IngredientCategory.values
              .where(present.contains)
              .toList(growable: false);
          // Reset a filter that no longer matches anything (e.g. after edits).
          if (_filter != null && !present.contains(_filter)) _filter = null;

          final items = _filter == null
              ? page.items
              : page.items.where((i) => i.category == _filter).toList();

          return Column(
            children: [
              if (chips.isNotEmpty)
                SizedBox(
                  height: 52,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                    children: [
                      _catChip('All', _filter == null,
                          () => setState(() => _filter = null)),
                      for (final c in chips)
                        _catChip(c.label, _filter == c,
                            () => setState(() => _filter = c)),
                    ],
                  ),
                ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 96),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final ing = items[i];
                    final cat = ing.category?.label;
                    return ListTile(
                      tileColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: AppColors.cream100),
                      ),
                      onTap: () => _detail(context, ing),
                      title: Text(ing.name,
                          style:
                              const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(cat == null
                          ? 'per ${ing.unit.label} · tap for stock & purchases'
                          : '$cat · per ${ing.unit.label} · tap for stock'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          MoneyText(ing.costPerUnit, size: 14),
                          IconButton(
                            icon: const Icon(Icons.edit_outlined, size: 20),
                            onPressed: () =>
                                _edit(context, ref, existing: ing),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _catChip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) => onTap(),
        ),
      );

  Future<void> _edit(BuildContext context, WidgetRef ref,
      {Ingredient? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _IngredientEditor(existing: existing),
    );
  }

  Future<void> _detail(BuildContext context, Ingredient ing) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _IngredientDetailSheet(ingredient: ing),
    );
  }
}

/// Stock overview for one ingredient: per-kitchen current / purchased /
/// consumed, recent deliveries, and a "Receive stock" action.
class _IngredientDetailSheet extends ConsumerWidget {
  const _IngredientDetailSheet({required this.ingredient});
  final Ingredient ingredient;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(ingredientDetailProvider(ingredient.id));
    final purchases = ref.watch(ingredientPurchasesProvider(ingredient.id));
    final unit = ingredient.unit.label;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(ingredient.name,
                    style: AppTypography.display(size: 22)),
              ),
              FilledButton.icon(
                onPressed: () => _receive(context),
                icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                label: const Text('Receive stock'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          detail.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (_, __) => const Text('Could not load stock.',
                style: TextStyle(color: AppColors.danger)),
            data: (d) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _stat('Purchased', d.totalReceived, unit),
                    const SizedBox(width: 10),
                    _stat('Consumed', d.totalConsumed, unit),
                    const SizedBox(width: 10),
                    _stat('Left', d.currentStock, unit, highlight: true),
                  ],
                ),
                if (d.kitchenStock.length > 1) ...[
                  const SizedBox(height: 16),
                  Text('By kitchen', style: AppTypography.display(size: 15)),
                  const SizedBox(height: 6),
                  for (final k in d.kitchenStock)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                              child: Text(k.kitchenName ?? k.kitchenId,
                                  style: const TextStyle(fontSize: 13))),
                          Text(
                            '${_fmt(k.currentStock)} $unit left',
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text('Recent deliveries', style: AppTypography.display(size: 15)),
          const SizedBox(height: 6),
          purchases.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(12),
              child: Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))),
            ),
            error: (_, __) => const SizedBox.shrink(),
            data: (rows) => rows.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No deliveries recorded yet. Use "Receive stock" when a '
                      'purchase arrives so totals stay accurate.',
                      style: TextStyle(
                          fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  )
                : Column(
                    children: [
                      for (final p in rows)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.local_shipping_outlined,
                              size: 20, color: AppColors.charcoal500),
                          title: Text('+${_fmt(p.quantity)} $unit',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 14)),
                          subtitle: Text(
                            [
                              if (p.createdAt != null)
                                '${p.createdAt!.day}/${p.createdAt!.month}/${p.createdAt!.year}',
                              if (p.note != null && p.note!.isNotEmpty) p.note!,
                            ].join(' · '),
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: p.totalCost != null
                              ? MoneyText(p.totalCost!, size: 13)
                              : null,
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, double value, String unit,
      {bool highlight = false}) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: highlight ? AppColors.brand500.withValues(alpha: .08) : AppColors.cream100,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 11, color: AppColors.charcoal500)),
            const SizedBox(height: 3),
            Text('${_fmt(value)} $unit',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: highlight
                        ? AppColors.brand600
                        : AppColors.charcoal900)),
          ],
        ),
      ),
    );
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  Future<void> _receive(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ReceiveStockSheet(ingredient: ingredient),
    );
  }
}

/// Records a delivery: adds the quantity to the chosen kitchen's stock and logs
/// the purchase.
class _ReceiveStockSheet extends ConsumerStatefulWidget {
  const _ReceiveStockSheet({required this.ingredient});
  final Ingredient ingredient;

  @override
  ConsumerState<_ReceiveStockSheet> createState() => _ReceiveStockSheetState();
}

class _ReceiveStockSheetState extends ConsumerState<_ReceiveStockSheet> {
  final _quantity = TextEditingController();
  final _cost = TextEditingController();
  final _note = TextEditingController();
  String? _kitchenId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _quantity.dispose();
    _cost.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = double.tryParse(_quantity.text.trim()) ?? 0;
    if (qty <= 0) {
      setState(() => _error = 'Enter the quantity received.');
      return;
    }
    if (_kitchenId == null) {
      setState(() => _error = 'Choose a kitchen.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(kitchenRepositoryProvider).receiveStock(
            kitchenId: _kitchenId!,
            ingredientId: widget.ingredient.id,
            quantity: qty,
            unitCost: double.tryParse(_cost.text.trim()),
            note: _note.text.trim(),
          );
      ref.invalidate(ingredientDetailProvider(widget.ingredient.id));
      ref.invalidate(ingredientPurchasesProvider(widget.ingredient.id));
      ref.invalidate(ingredientsProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final kitchens = ref.watch(kitchensProvider).valueOrNull ?? const [];
    final active = kitchens.where((k) => k.isActive).toList();
    // Single-kitchen tenants shouldn't have to pick.
    if (_kitchenId == null && active.length == 1) _kitchenId = active.first.id;
    final unit = widget.ingredient.unit.label;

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
          Text('Receive ${widget.ingredient.name}',
              style: AppTypography.display(size: 22)),
          const SizedBox(height: 4),
          const Text(
            'Adds to current stock and records the purchase.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 18),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          if (active.length > 1) ...[
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Kitchen'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: _kitchenId,
                  hint: const Text('Choose kitchen'),
                  items: [
                    for (final k in active)
                      DropdownMenuItem(value: k.id, child: Text(k.name)),
                  ],
                  onChanged: (v) => setState(() => _kitchenId = v),
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _quantity,
                  autofocus: true,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                      labelText: 'Quantity', suffixText: unit),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _cost,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                      labelText: 'Cost / $unit (optional)', prefixText: '₵ '),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _note,
            decoration:
                const InputDecoration(labelText: 'Note (optional)'),
            textCapitalization: TextCapitalization.sentences,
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
                  : const Text('Add to stock'),
            ),
          ),
        ],
      ),
    );
  }
}

class _IngredientEditor extends ConsumerStatefulWidget {
  const _IngredientEditor({this.existing});
  final Ingredient? existing;

  @override
  ConsumerState<_IngredientEditor> createState() => _IngredientEditorState();
}

class _IngredientEditorState extends ConsumerState<_IngredientEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _cost = TextEditingController(
      text: widget.existing?.costPerUnit.toString() ?? '');
  late IngredientUnit _unit = widget.existing?.unit ?? IngredientUnit.kg;
  late IngredientCategory? _category = widget.existing?.category;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _cost.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cost = double.tryParse(_cost.text.trim()) ?? 0;
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(kitchenRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.createIngredient(
            name: _name.text.trim(),
            unit: _unit,
            costPerUnit: cost,
            category: _category);
      } else {
        await repo.updateIngredient(widget.existing!.id,
            name: _name.text.trim(),
            unit: _unit,
            costPerUnit: cost,
            category: _category);
      }
      ref.invalidate(ingredientsProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
          Text(widget.existing == null ? 'New ingredient' : 'Edit ingredient',
              style: AppTypography.display(size: 22)),
          const SizedBox(height: 18),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
            textCapitalization: TextCapitalization.words,
          ),
          const SizedBox(height: 14),
          InputDecorator(
            decoration: const InputDecoration(labelText: 'Category'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<IngredientCategory?>(
                isExpanded: true,
                value: _category,
                items: [
                  const DropdownMenuItem<IngredientCategory?>(
                      value: null, child: Text('Uncategorized')),
                  for (final c in IngredientCategory.values)
                    DropdownMenuItem(value: c, child: Text(c.label)),
                ],
                onChanged: (v) => setState(() => _category = v),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Unit'),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<IngredientUnit>(
                      isExpanded: true,
                      value: _unit,
                      items: [
                        for (final u in IngredientUnit.values)
                          DropdownMenuItem(value: u, child: Text(u.label)),
                      ],
                      onChanged: (v) => setState(() => _unit = v ?? _unit),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _cost,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'Cost / unit', prefixText: '₵ '),
                ),
              ),
            ],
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
