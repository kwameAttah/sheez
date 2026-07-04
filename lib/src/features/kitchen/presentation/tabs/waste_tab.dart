import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/network/api_response.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/widgets/async_value_view.dart';
import '../../../../core/widgets/money_text.dart';
import '../../../../core/widgets/skeletons.dart';
import '../../../../models/enums.dart';
import '../../../../models/kitchen.dart';
import '../../../../models/waste.dart';
import '../../../../core/widgets/searchable_picker.dart';
import '../../data/kitchen_repository.dart';

class WasteTab extends ConsumerWidget {
  const WasteTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waste = ref.watch(wasteProvider);
    final stats = ref.watch(wasteStatsProvider);

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _logWaste(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Log waste'),
      ),
      body: AsyncValueView<Paginated<WasteLog>>(
        value: waste,
        onRetry: () => ref.invalidate(wasteProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No waste logged',
          message: 'Track spoilage and over-prep to cut food cost.',
          icon: Icons.delete_sweep_outlined,
        ),
        data: (page) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          children: [
            stats.maybeWhen(
              data: (s) => Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8E3E3),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${s.totalLogs} waste entries',
                            style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: AppColors.danger)),
                        const Text('Total cost lost',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.charcoal600)),
                      ],
                    ),
                    MoneyText(s.totalCost, size: 20, color: AppColors.danger),
                  ],
                ),
              ),
              orElse: () => const SizedBox.shrink(),
            ),
            const SizedBox(height: 12),
            for (final w in page.items) ...[
              _WasteTile(log: w),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _logWaste(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _WasteEditor(),
    );
  }
}

class _WasteTile extends StatelessWidget {
  const _WasteTile({required this.log});
  final WasteLog log;

  @override
  Widget build(BuildContext context) {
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
                Text(log.ingredientName ?? 'Item',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(
                  '${log.reason.label} · ${log.quantity.toStringAsFixed(0)} '
                  '${log.unit.label} · ${Formatters.smartDate(log.loggedAt)}',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          MoneyText(log.estimatedCost, size: 14, color: AppColors.danger),
        ],
      ),
    );
  }
}

class _WasteEditor extends ConsumerStatefulWidget {
  const _WasteEditor();

  @override
  ConsumerState<_WasteEditor> createState() => _WasteEditorState();
}

class _WasteEditorState extends ConsumerState<_WasteEditor> {
  String? _kitchenId;
  String? _ingredientId;
  IngredientUnit _unit = IngredientUnit.kg;
  WasteReason _reason = WasteReason.spoilage;
  final _qty = TextEditingController();
  final _notes = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = double.tryParse(_qty.text.trim());
    if (_kitchenId == null || _ingredientId == null || qty == null || qty <= 0) {
      setState(() => _error = 'Pick a kitchen, ingredient and quantity.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(kitchenRepositoryProvider).logWaste(
            kitchenId: _kitchenId!,
            ingredientId: _ingredientId!,
            quantity: qty,
            unit: _unit,
            reason: _reason,
            notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
          );
      ref.invalidate(wasteProvider);
      ref.invalidate(wasteStatsProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final kitchens = ref.watch(kitchensProvider);
    final ingredients = ref.watch(ingredientsProvider);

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
            Text('Log waste', style: AppTypography.display(size: 22)),
            const SizedBox(height: 18),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            kitchens.maybeWhen(
              data: (list) => _idDropdown<Kitchen>('Kitchen', list, _kitchenId,
                  (k) => k.id, (k) => k.name, (id) => setState(() => _kitchenId = id)),
              orElse: () => const SkeletonField(),
            ),
            const SizedBox(height: 14),
            ingredients.maybeWhen(
              data: (page) {
                final selected = page.items
                    .where((i) => i.id == _ingredientId)
                    .toList();
                return SearchablePickerField(
                  label: 'Ingredient',
                  value: selected.isEmpty ? null : selected.first.name,
                  hint: 'Select Ingredient',
                  onTap: () async {
                    final picked = await showSearchablePicker<Ingredient>(
                      context: context,
                      title: 'Ingredient',
                      items: page.items,
                      labelOf: (i) => i.name,
                      detailOf: (i) => i.unit.label,
                      selected: selected.isEmpty ? null : selected.first,
                    );
                    if (picked != null) {
                      setState(() {
                        _ingredientId = picked.id;
                        _unit = picked.unit;
                      });
                    }
                  },
                );
              },
              orElse: () => const SkeletonField(),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _qty,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Quantity'),
                  ),
                ),
                const SizedBox(width: 12),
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
              ],
            ),
            const SizedBox(height: 14),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Reason'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<WasteReason>(
                  isExpanded: true,
                  value: _reason,
                  items: [
                    for (final r in WasteReason.values)
                      DropdownMenuItem(value: r, child: Text(r.label)),
                  ],
                  onChanged: (v) => setState(() => _reason = v ?? _reason),
                ),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _notes,
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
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
                    : const Text('Log waste'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _idDropdown<T>(String label, List<T> options, String? value,
      String Function(T) idOf, String Function(T) labelOf,
      ValueChanged<String> onChanged) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          value: value,
          hint: Text('Select $label'),
          items: [
            for (final o in options)
              DropdownMenuItem(value: idOf(o), child: Text(labelOf(o))),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}
