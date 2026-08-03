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
  // Which category sections are expanded. Empty = all collapsed (the default),
  // so a long inventory opens as a short list of category headers you tap open.
  final Set<IngredientCategory?> _expanded = <IngredientCategory?>{};

  @override
  Widget build(BuildContext context) {
    final ingredients = ref.watch(ingredientsProvider);
    // Current stock per ingredient (best-effort — the list still renders while
    // this loads or if it errors).
    final stockMap = ref.watch(ingredientStockMapProvider).valueOrNull ??
        const <String, double>{};
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Item'),
      ),
      body: AsyncValueView<Paginated<Ingredient>>(
        value: ingredients,
        onRetry: _refresh,
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No inventory yet',
          message: 'Add the items you buy and their unit cost.',
          icon: Icons.egg_alt_outlined,
        ),
        data: (page) {
          // Group by category — enum order, uncategorized ("Others") last.
          final byCat = <IngredientCategory?, List<Ingredient>>{};
          for (final i in page.items) {
            (byCat[i.category] ??= <Ingredient>[]).add(i);
          }
          final orderedCats = <IngredientCategory?>[
            for (final c in IngredientCategory.values)
              if (byCat.containsKey(c)) c,
            if (byCat.containsKey(null)) null,
          ];
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
              children: [
                _shortfallBanner(),
                for (final cat in orderedCats) ...[
                  _sectionHeader(cat, byCat[cat]!.length),
                  if (_expanded.contains(cat))
                    for (final ing in byCat[cat]!)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _ingredientTile(context, ing, stockMap[ing.id]),
                      ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _refresh() async {
    ref.invalidate(ingredientsProvider);
    ref.invalidate(ingredientStockMapProvider);
    ref.invalidate(ingredientShortfallsProvider);
  }

  /// "Sales ran out of these" warning. A sale whose ingredients aren't in stock
  /// still goes through (the money path never blocks) and records a shortfall,
  /// which is otherwise invisible — this is the only surface for it. Renders
  /// nothing when there's nothing wrong, and stays silent while loading or on
  /// error so a failed side-call never disturbs the inventory list.
  ///
  /// The server only returns ingredients that ran short AND are STILL empty, so
  /// this banner clears the moment stock is received — which is what it tells
  /// the reader to do. It is an alert, not a log; the 7-day history of what ran
  /// short lives in the Movements tab.
  Widget _shortfallBanner() {
    final rows = ref.watch(ingredientShortfallsProvider).valueOrNull ??
        const <IngredientShortfall>[];
    if (rows.isEmpty) return const SizedBox.shrink();
    final shown = rows.take(4).toList();
    final more = rows.length - shown.length;
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withValues(alpha: .35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.error_outline_rounded,
                size: 18, color: AppColors.warning),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rows.length == 1
                      ? '1 item ran out during sales and is still empty'
                      : '${rows.length} items ran out during sales and are still empty',
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.charcoal800),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    for (final r in shown)
                      '${r.ingredientName} — ${r.occurrences} '
                          '${r.occurrences == 1 ? 'sale' : 'sales'}',
                    if (more > 0) '+$more more',
                  ].join(' · '),
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal600),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Sales still went through. Receiving stock clears this — '
                  'past shortfalls stay in Movements.',
                  style: TextStyle(
                      fontSize: 11, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A tappable, collapsible category header. Collapsed by default (see
  /// [_expanded]); tapping toggles the section's items open/closed.
  Widget _sectionHeader(IngredientCategory? cat, int count) {
    final label = cat?.label ?? 'Others';
    final expanded = _expanded.contains(cat);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() {
            if (expanded) {
              _expanded.remove(cat);
            } else {
              _expanded.add(cat);
            }
          }),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cream100),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Icon(
                  expanded
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.chevron_right_rounded,
                  size: 22,
                  color: AppColors.brand600,
                ),
                const SizedBox(width: 6),
                Text(
                  label.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .8,
                    color: AppColors.brand600,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.cream100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$count',
                      style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.charcoal500)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _ingredientTile(BuildContext context, Ingredient ing, double? stock) {
    return ListTile(
      tileColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.cream100),
      ),
      onTap: () => _detail(context, ing),
      title:
          Text(ing.name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(_subtitle(ing, stock)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MoneyText(ing.costPerUnit, size: 14),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: () =>
                _edit(context, ref, existing: ing, initialStock: stock),
          ),
        ],
      ),
    );
  }

  String _subtitle(Ingredient ing, double? stock) {
    final parts = <String>[
      stock == null
          ? 'Not stocked yet'
          : '${_fmtQty(stock)} ${ing.unit.label} in stock',
    ];
    parts.add(ing.hasConversion
        ? 'by ${ing.purchaseUnit} (×${_fmtQty(ing.unitsPerPurchase!)})'
        : 'per ${ing.unit.label}');
    return parts.join('  ·  ');
  }

  static String _fmtQty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  Future<void> _edit(BuildContext context, WidgetRef ref,
      {Ingredient? existing, double? initialStock}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) =>
          _IngredientEditor(existing: existing, initialStock: initialStock),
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
  // Default to purchase-unit entry when the ingredient buys in boxes/bags/etc.
  late bool _byPurchase = widget.ingredient.hasConversion;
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
    final ing = widget.ingredient;
    final byPurchase = ing.hasConversion && _byPurchase;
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
      final cost = double.tryParse(_cost.text.trim());
      await ref.read(kitchenRepositoryProvider).receiveStock(
            kitchenId: _kitchenId!,
            ingredientId: ing.id,
            quantity: byPurchase ? null : qty,
            purchaseQuantity: byPurchase ? qty : null,
            unitCost: byPurchase ? null : cost,
            // In purchase mode the cost field is the price of ONE purchase unit;
            // the whole-delivery total is price × quantity.
            totalCost: byPurchase && cost != null ? cost * qty : null,
            note: _note.text.trim(),
          );
      ref.invalidate(ingredientDetailProvider(ing.id));
      ref.invalidate(ingredientPurchasesProvider(ing.id));
      ref.invalidate(ingredientsProvider);
      ref.invalidate(ingredientStockMapProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ing = widget.ingredient;
    final kitchens = ref.watch(kitchensProvider).valueOrNull ?? const [];
    final active = kitchens.where((k) => k.isActive).toList();
    // Single-kitchen tenants shouldn't have to pick.
    if (_kitchenId == null && active.length == 1) _kitchenId = active.first.id;
    final unit = ing.unit.label;
    final byPurchase = ing.hasConversion && _byPurchase;
    final qtyUnit = byPurchase ? (ing.purchaseUnit ?? 'unit') : unit;

    // Live preview: converted stock + derived cost per stock unit.
    final enteredQty = double.tryParse(_quantity.text.trim());
    final enteredCost = double.tryParse(_cost.text.trim());
    String? preview;
    if (byPurchase && enteredQty != null && enteredQty > 0) {
      preview = '= ${_fmt(enteredQty * ing.unitsPerPurchase!)} $unit';
      if (enteredCost != null && enteredCost > 0) {
        preview =
            '$preview  ·  ≈ ₵${(enteredCost / ing.unitsPerPurchase!).toStringAsFixed(2)}/$unit';
      }
    }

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
          Text('Receive ${ing.name}', style: AppTypography.display(size: 22)),
          const SizedBox(height: 4),
          Text(
            byPurchase
                ? 'Enter how many ${ing.purchaseUnit}(s) arrived — converted to $unit automatically.'
                : 'Adds to current stock and records the purchase.',
            style:
                const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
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
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                      labelText:
                          byPurchase ? 'Quantity ($qtyUnit)' : 'Quantity',
                      suffixText: byPurchase ? null : qtyUnit),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _cost,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                      labelText: 'Cost / $qtyUnit (optional)',
                      prefixText: '₵ '),
                ),
              ),
            ],
          ),
          if (preview != null) ...[
            const SizedBox(height: 8),
            Text(preview,
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.brand600)),
          ],
          if (ing.hasConversion) ...[
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                onPressed: () => setState(() => _byPurchase = !_byPurchase),
                child: Text(byPurchase
                    ? 'Enter in $unit instead'
                    : 'Enter in ${ing.purchaseUnit} instead'),
              ),
            ),
          ],
          const SizedBox(height: 14),
          TextField(
            controller: _note,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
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

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
}

class _IngredientEditor extends ConsumerStatefulWidget {
  const _IngredientEditor({this.existing, this.initialStock});
  final Ingredient? existing;

  /// Current stock (single-kitchen tenants) so the editor can prefill / adjust
  /// the opening count. Null when unknown or multi-kitchen.
  final double? initialStock;

  @override
  ConsumerState<_IngredientEditor> createState() => _IngredientEditorState();
}

class _IngredientEditorState extends ConsumerState<_IngredientEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _cost = TextEditingController(
      text: widget.existing == null ? '' : _num(widget.existing!.costPerUnit));
  late IngredientUnit _unit = widget.existing?.unit ?? IngredientUnit.kg;
  late IngredientCategory? _category = widget.existing?.category;

  // Purchase→stock conversion.
  late final _purchaseUnit =
      TextEditingController(text: widget.existing?.purchaseUnit ?? '');
  late final _upp = TextEditingController(
      text: widget.existing?.unitsPerPurchase == null
          ? ''
          : _num(widget.existing!.unitsPerPurchase!));
  late IngredientUnit? _intermediateUnit = widget.existing?.intermediateUnit;
  late final _intermediateQty = TextEditingController(
      text: widget.existing?.intermediateQtyPerPurchase == null
          ? ''
          : _num(widget.existing!.intermediateQtyPerPurchase!));

  // Opening / corrected stock (single-kitchen tenants only).
  late final _openingStock = TextEditingController(
      text: widget.initialStock == null ? '' : _num(widget.initialStock!));

  bool _saving = false;
  String? _error;

  static String _num(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  static String _fmtQty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  @override
  void dispose() {
    _name.dispose();
    _cost.dispose();
    _purchaseUnit.dispose();
    _upp.dispose();
    _intermediateQty.dispose();
    _openingStock.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cost = double.tryParse(_cost.text.trim()) ?? 0;
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    final purchaseUnit = _purchaseUnit.text.trim();
    final upp = double.tryParse(_upp.text.trim());
    if (purchaseUnit.isNotEmpty && (upp == null || upp <= 0)) {
      setState(() =>
          _error = 'Enter how many ${_unit.label} are in one $purchaseUnit.');
      return;
    }
    final hasConv = purchaseUnit.isNotEmpty && upp != null && upp > 0;
    final interQty = double.tryParse(_intermediateQty.text.trim());

    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(kitchenRepositoryProvider);
    try {
      final Ingredient saved;
      if (widget.existing == null) {
        saved = await repo.createIngredient(
          name: _name.text.trim(),
          unit: _unit,
          costPerUnit: cost,
          category: _category,
          purchaseUnit: hasConv ? purchaseUnit : null,
          unitsPerPurchase: hasConv ? upp : null,
          intermediateUnit: hasConv ? _intermediateUnit : null,
          intermediateQtyPerPurchase: hasConv ? interQty : null,
        );
      } else {
        saved = await repo.updateIngredient(
          widget.existing!.id,
          name: _name.text.trim(),
          unit: _unit,
          costPerUnit: cost,
          category: _category,
          purchaseUnit: hasConv ? purchaseUnit : null,
          unitsPerPurchase: hasConv ? upp : null,
          intermediateUnit: hasConv ? _intermediateUnit : null,
          intermediateQtyPerPurchase: hasConv ? interQty : null,
        );
      }

      // Opening / corrected stock — single-kitchen tenants only, absolute set.
      final opening = double.tryParse(_openingStock.text.trim());
      final active = (ref.read(kitchensProvider).valueOrNull ?? const [])
          .where((k) => k.isActive)
          .toList();
      if (opening != null &&
          active.length == 1 &&
          opening != (widget.initialStock ?? -1)) {
        await repo.setStock(
          kitchenId: active.first.id,
          ingredientId: saved.id,
          currentStock: opening,
        );
      }

      ref.invalidate(ingredientsProvider);
      ref.invalidate(ingredientStockMapProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _convHint() {
    final pu = _purchaseUnit.text.trim();
    final upp = double.tryParse(_upp.text.trim());
    if (pu.isEmpty || upp == null || upp <= 0) return null;
    final iq = double.tryParse(_intermediateQty.text.trim());
    var s = (_intermediateUnit != null && iq != null && iq > 0)
        ? '1 $pu = ${_fmtQty(iq)} ${_intermediateUnit!.label} = ${_fmtQty(upp)} ${_unit.label}'
        : '1 $pu = ${_fmtQty(upp)} ${_unit.label}';
    final cost = double.tryParse(_cost.text.trim());
    if (cost != null && cost > 0) {
      s = '$s  ·  ≈ ₵${(cost * upp).toStringAsFixed(2)}/$pu';
    }
    return s;
  }

  @override
  Widget build(BuildContext context) {
    final active = (ref.watch(kitchensProvider).valueOrNull ?? const [])
        .where((k) => k.isActive)
        .toList();
    final singleKitchen = active.length == 1;
    final hint = _convHint();

    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                widget.existing == null ? 'New item' : 'Edit item',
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
                        value: null, child: Text('Others (uncategorized)')),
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
                    decoration: const InputDecoration(labelText: 'Stock unit'),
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
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText: 'Cost / ${_unit.label}', prefixText: '₵ '),
                  ),
                ),
              ],
            ),
            if (singleKitchen) ...[
              const SizedBox(height: 14),
              TextField(
                controller: _openingStock,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                    labelText: 'Current stock (optional)',
                    suffixText: _unit.label,
                    helperText: 'Sets the count in ${active.first.name}.'),
              ),
            ],
            const SizedBox(height: 20),
            const Divider(height: 1, color: AppColors.cream100),
            const SizedBox(height: 12),
            Text('Purchasing & conversion (optional)',
                style: AppTypography.display(size: 15)),
            const SizedBox(height: 4),
            Text(
              'If you buy in a bigger pack than you cook with — e.g. a box of '
              'beef that gives 50 pieces — set it here so receiving 1 box adds '
              '50 ${_unit.label}.',
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _purchaseUnit,
                    textCapitalization: TextCapitalization.words,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                        labelText: 'Purchase unit', hintText: 'e.g. Box'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _upp,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText: '${_unit.label} per unit',
                        hintText: 'e.g. 50'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(
                        labelText: 'Weight/measure (optional)'),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<IngredientUnit?>(
                        isExpanded: true,
                        value: _intermediateUnit,
                        items: [
                          const DropdownMenuItem<IngredientUnit?>(
                              value: null, child: Text('None')),
                          for (final u in IngredientUnit.values)
                            DropdownMenuItem(value: u, child: Text(u.label)),
                        ],
                        onChanged: (v) =>
                            setState(() => _intermediateUnit = v),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _intermediateQty,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText: _intermediateUnit == null
                            ? 'Amount'
                            : '${_intermediateUnit!.label} per unit',
                        hintText: 'e.g. 10'),
                  ),
                ),
              ],
            ),
            if (hint != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.brand500.withValues(alpha: .08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(hint,
                    style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.brand600)),
              ),
            ],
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
      ),
    );
  }
}
