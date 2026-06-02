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

class IngredientsTab extends ConsumerWidget {
  const IngredientsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
        data: (page) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: page.items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final ing = page.items[i];
            return ListTile(
              tileColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.cream100),
              ),
              title: Text(ing.name,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('per ${ing.unit.label}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  MoneyText(ing.costPerUnit, size: 14),
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 20),
                    onPressed: () => _edit(context, ref, existing: ing),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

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
            name: _name.text.trim(), unit: _unit, costPerUnit: cost);
      } else {
        await repo.updateIngredient(widget.existing!.id,
            name: _name.text.trim(), unit: _unit, costPerUnit: cost);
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
