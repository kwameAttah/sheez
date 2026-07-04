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
import '../../../../core/widgets/status_chip.dart';
import '../../../../models/enums.dart';
import '../../../../models/kitchen.dart';
import '../../../../models/preparation.dart';
import '../../../../models/recipe.dart';
import '../../../../core/widgets/searchable_picker.dart';
import '../../data/kitchen_repository.dart';

class PreparationsTab extends ConsumerWidget {
  const PreparationsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preps = ref.watch(preparationsProvider);
    final stats = ref.watch(preparationStatsProvider);

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _logPrep(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Batch'),
      ),
      body: AsyncValueView<Paginated<Preparation>>(
        value: preps,
        onRetry: () => ref.invalidate(preparationsProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No preparations',
          message: 'Record kitchen batches to track cost and yield.',
          icon: Icons.soup_kitchen_outlined,
        ),
        data: (page) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          children: [
            stats.maybeWhen(
              data: (s) => _StatsRow(stats: s),
              orElse: () => const SizedBox.shrink(),
            ),
            const SizedBox(height: 12),
            for (final p in page.items) ...[
              _PrepTile(prep: p),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _logPrep(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _PrepEditor(),
    );
  }
}

class _StatsRow extends StatelessWidget {
  const _StatsRow({required this.stats});
  final PreparationStats stats;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _chip('Active', stats.activeCount.toString(), AppColors.sage500),
        const SizedBox(width: 8),
        _chip('Expired', stats.expiredCount.toString(), AppColors.danger),
        const SizedBox(width: 8),
        _chip('Variance', Formatters.money(stats.costVariance), AppColors.warning),
      ],
    );
  }

  Widget _chip(String label, String value, Color color) => Expanded(
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cream100),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value,
                  style: AppTypography.display(size: 18, color: color)),
              Text(label,
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );
}

class _PrepTile extends StatelessWidget {
  const _PrepTile({required this.prep});
  final Preparation prep;

  @override
  Widget build(BuildContext context) {
    final tone = switch (prep.status) {
      PrepItemStatus.active => StatusTone.success,
      PrepItemStatus.expired => StatusTone.danger,
      PrepItemStatus.depleted => StatusTone.neutral,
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
                  Flexible(
                      child: Text(prep.itemName,
                          style:
                              const TextStyle(fontWeight: FontWeight.w600))),
                  const SizedBox(width: 8),
                  StatusChip(prep.status.label, tone: tone),
                ]),
                const SizedBox(height: 3),
                Text(
                  '${prep.batchNumber} · ${prep.quantityLeft.toStringAsFixed(0)}/'
                  '${prep.quantityMade.toStringAsFixed(0)} left · '
                  '${Formatters.smartDate(prep.preparedAt)}',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          MoneyText(prep.actualCost ?? prep.theoreticalCost, size: 14),
          if (prep.recipeId != null) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Cook again',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.replay_rounded,
                  size: 20, color: AppColors.brand600),
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.white,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => _PrepEditor(prefill: prep),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PrepEditor extends ConsumerStatefulWidget {
  const _PrepEditor({this.prefill});

  /// "Cook again": pre-select the kitchen/recipe/quantity of a past batch —
  /// the everyday flow is re-cooking the same recipe, not re-creating it.
  final Preparation? prefill;

  @override
  ConsumerState<_PrepEditor> createState() => _PrepEditorState();
}

class _PrepEditorState extends ConsumerState<_PrepEditor> {
  String? _kitchenId;
  String? _recipeId;
  final _qty = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final p = widget.prefill;
    if (p != null) {
      _kitchenId = p.kitchenId;
      _recipeId = p.recipeId;
      _qty.text = p.quantityMade.toStringAsFixed(0);
    }
  }

  @override
  void dispose() {
    _qty.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = double.tryParse(_qty.text.trim());
    if (_kitchenId == null || _recipeId == null || qty == null || qty <= 0) {
      setState(() => _error = 'Pick a kitchen, recipe and quantity.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(kitchenRepositoryProvider).createPreparation(
            kitchenId: _kitchenId!,
            recipeId: _recipeId!,
            quantityMade: qty,
          );
      ref.invalidate(preparationsProvider);
      ref.invalidate(preparationStatsProvider);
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
    final recipes = ref.watch(recipesProvider);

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
          Text('Record a batch', style: AppTypography.display(size: 22)),
          const SizedBox(height: 18),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          kitchens.maybeWhen(
            data: (list) => _dropdown<Kitchen>(
              'Kitchen',
              list,
              // Guard stale prefill ids — a value missing from the options
              // list trips DropdownButton's assertion.
              list.any((k) => k.id == _kitchenId) ? _kitchenId : null,
              (k) => k.id,
              (k) => k.name,
              (id) => setState(() => _kitchenId = id),
            ),
            orElse: () => const SkeletonField(),
          ),
          const SizedBox(height: 14),
          recipes.maybeWhen(
            data: (page) {
              final selected = page.items
                  .where((r) => r.id == _recipeId)
                  .toList();
              return SearchablePickerField(
                label: 'Recipe',
                value: selected.isEmpty ? null : selected.first.name,
                hint: 'Select Recipe',
                onTap: () async {
                  final picked = await showSearchablePicker<Recipe>(
                    context: context,
                    title: 'Recipe',
                    items: page.items,
                    labelOf: (r) => r.name,
                    selected: selected.isEmpty ? null : selected.first,
                  );
                  if (picked != null) {
                    setState(() => _recipeId = picked.id);
                  }
                },
              );
            },
            orElse: () => const SkeletonField(),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Quantity made'),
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
                  : const Text('Save batch'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dropdown<T>(String label, List<T> options, String? value,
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
