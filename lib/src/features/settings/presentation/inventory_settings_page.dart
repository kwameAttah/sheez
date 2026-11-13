import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/store_settings.dart';
import 'settings_shell.dart';

/// Settings → Inventory & kitchen: stock tracking and how the menu is built.
class InventorySettingsPage extends StatelessWidget {
  const InventorySettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'Inventory & kitchen',
      builder: (s, discard) => _InventoryForm(settings: s, onDiscard: discard),
    );
  }
}

class _InventoryForm extends ConsumerStatefulWidget {
  const _InventoryForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_InventoryForm> createState() => _InventoryFormState();
}

class _InventoryFormState extends ConsumerState<_InventoryForm>
    with SettingsAreaFormState {
  late bool _trackStock = widget.settings.stockTrackingEnabled;
  late bool _modifiers = widget.settings.modifiersEnabled;
  late bool _recipes = widget.settings.kitchenRecipesEnabled;

  // Wire enum 'OFF' | 'PREPARATION' | 'FRACTIONAL'; a legacy or unknown value
  // reads as OFF.
  late String _deductionMode =
      (widget.settings.ingredientDeductionMode == 'PREPARATION' ||
          widget.settings.ingredientDeductionMode == 'FRACTIONAL')
      ? widget.settings.ingredientDeductionMode
      : 'OFF';

  @override
  void initState() {
    super.initState();
    captureBaseline();
  }

  @override
  Map<String, Object?> buildPatch() => {
    'stockTrackingEnabled': _trackStock,
    'ingredientDeductionMode': _deductionMode,
    'modifiersEnabled': _modifiers,
    'kitchenRecipesEnabled': _recipes,
  };

  static const _modes = [
    ('OFF', 'Off'),
    ('FRACTIONAL', 'Deduct on sale'),
    ('PREPARATION', 'Cooked batches'),
  ];

  String get _modeExplanation => switch (_deductionMode) {
    'FRACTIONAL' =>
      'Selling a meal subtracts its recipe ingredients straight from stock, '
          'with no cook-a-batch step. Best for made-to-order.',
    'PREPARATION' =>
      'Sales draw from batches you cook in Kitchen → Preparations. The batch '
          'deducted its raw ingredients (e.g. a bag of rice) when it was '
          'cooked.',
    _ =>
      "Sales don't change kitchen ingredient stock; inventory stays a manual "
          'tool.',
  };

  @override
  Widget build(BuildContext context) {
    return SettingsAreaBody(
      intro:
          'Whether sales reduce stock, how they use kitchen ingredients, and '
          'the menu tools your kitchen works with.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        SettingsSection(
          title: 'Stock',
          description:
              "Reduce stock automatically on sales and show low-stock alerts. "
              "Turn this off if you don't monitor inventory: the POS will never "
              'block a sale for being out of stock. You can also turn tracking '
              'off for single products on the product form.',
          children: [
            SettingsSwitch(
              title: 'Track stock',
              value: _trackStock,
              onChanged: (v) {
                _trackStock = v;
                changed();
              },
            ),
          ],
        ),
        SettingsSection(
          title: 'Kitchen ingredients',
          description: 'How selling a plate affects kitchen ingredient stock.',
          children: [
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final m in _modes)
                  ChoiceChip(
                    label: Text(m.$2),
                    selected: _deductionMode == m.$1,
                    selectedColor: AppColors.brand500.withValues(alpha: .15),
                    onSelected: (_) {
                      _deductionMode = m.$1;
                      changed();
                    },
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Text(
                _modeExplanation,
                style: const TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: AppColors.charcoal600,
                ),
              ),
            ),
          ],
        ),
        SettingsSection(
          title: 'Menu tools',
          children: [
            SettingsSwitch(
              title: 'Enable product modifiers',
              subtitle: 'Options like sizes, extras and sides on a product.',
              value: _modifiers,
              onChanged: (v) {
                _modifiers = v;
                changed();
              },
            ),
            SettingsSwitch(
              title: 'Enable kitchen recipes',
              subtitle: 'The ingredients that go into each dish.',
              value: _recipes,
              onChanged: (v) {
                _recipes = v;
                changed();
              },
            ),
          ],
        ),
      ],
    );
  }
}
