import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../data/pre_orders_models.dart';

/// Wire value → human label for the custom-field type dropdown.
const _kFieldTypeLabels = <String, String>{
  'TEXT': 'Text',
  'NUMBER': 'Number',
  'SELECT': 'Dropdown',
  'CHECKBOX': 'Checkbox',
};

/// The checkout-form builder, shared by the module settings page (the tenant
/// default form) and — later — the per-link form override. A controlled widget:
/// [value] is the single source of truth and every edit is reported through
/// [onChanged]. Ported from
/// `client/src/features/private-orders/CheckoutFormEditor.tsx`.
///
/// The custom-field rows are keyed by field id so their text keeps its cursor
/// across the parent rebuilds each keystroke triggers, and follows the field
/// when the list is reordered.
class CheckoutFormEditor extends StatelessWidget {
  const CheckoutFormEditor({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final CheckoutFormConfig value;
  final ValueChanged<CheckoutFormConfig> onChanged;

  CheckoutFormConfig _withFields(List<CheckoutCustomField> fields) =>
      value.copyWith(customFields: fields);

  void _setEmail({bool? enabled, bool? required}) => onChanged(
        value.copyWith(
          email: value.email.copyWith(enabled: enabled, required: required),
        ),
      );

  void _setNotes({bool? enabled, bool? required}) => onChanged(
        value.copyWith(
          notes: value.notes.copyWith(enabled: enabled, required: required),
        ),
      );

  void _setDeliveryZone({bool? enabled, bool? required}) => onChanged(
        value.copyWith(
          deliveryZone:
              value.deliveryZone.copyWith(enabled: enabled, required: required),
        ),
      );

  void _addField() {
    final id = 'cf_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    onChanged(_withFields([
      ...value.customFields,
      CheckoutCustomField(
        id: id,
        label: '',
        type: 'TEXT',
        required: false,
        enabled: true,
        sortOrder: value.customFields.length,
        options: const [],
      ),
    ]));
  }

  void _patchAt(
    int index, {
    String? label,
    String? type,
    bool? required,
    bool? enabled,
    List<String>? options,
  }) {
    final next = [...value.customFields];
    next[index] = next[index].copyWith(
      label: label,
      type: type,
      required: required,
      enabled: enabled,
      options: options,
    );
    onChanged(_withFields(next));
  }

  void _moveField(int index, int delta) {
    final j = index + delta;
    if (j < 0 || j >= value.customFields.length) return;
    final next = [...value.customFields];
    next.insert(j, next.removeAt(index));
    onChanged(_withFields(_renumber(next)));
  }

  void _deleteField(int index) {
    final next = [...value.customFields]..removeAt(index);
    onChanged(_withFields(_renumber(next)));
  }

  /// Re-pack `sortOrder` to match the list positions after a move/delete.
  static List<CheckoutCustomField> _renumber(List<CheckoutCustomField> fields) =>
      [for (var i = 0; i < fields.length; i++) fields[i].copyWith(sortOrder: i)];

  @override
  Widget build(BuildContext context) {
    final fields = value.customFields;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ToggleRow(label: 'Email', value: value.email, onChanged: _setEmail),
        const SizedBox(height: 6),
        _ToggleRow(label: 'Order notes', value: value.notes, onChanged: _setNotes),
        const SizedBox(height: 6),
        _ToggleRow(
          label: 'Delivery zone',
          value: value.deliveryZone,
          onChanged: _setDeliveryZone,
        ),
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: Text(
            'Only shown for delivery orders. Off = no zone picker (flat/free '
            'delivery); the delivery fee comes from the chosen zone.',
            style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
          ),
        ),
        const Divider(height: 26, color: AppColors.cream200),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Custom fields',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal700,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _addField,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add field'),
            ),
          ],
        ),
        if (fields.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 4),
            child: Text(
              'No custom fields yet. Add one to ask customers anything extra — '
              'e.g. Department, Allergies, Staff ID.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
            ),
          )
        else
          for (var i = 0; i < fields.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _FieldCard(
                key: ValueKey('cf_card_${fields[i].id}'),
                field: fields[i],
                isFirst: i == 0,
                isLast: i == fields.length - 1,
                onLabel: (v) => _patchAt(i, label: v),
                onType: (v) => _patchAt(i, type: v),
                onRequired: (v) => _patchAt(i, required: v),
                onEnabled: (v) => _patchAt(i, enabled: v),
                onOptions: (v) => _patchAt(i, options: v),
                onMoveUp: () => _moveField(i, -1),
                onMoveDown: () => _moveField(i, 1),
                onDelete: () => _deleteField(i),
              ),
            ),
      ],
    );
  }
}

/// A built-in field (Email / Order notes) shown as a `{Show, Required}` pair of
/// switches. Required greys out when the field isn't shown.
class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final FieldToggle value;
  final void Function({bool? enabled, bool? required}) onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
        ),
        _MiniToggle(
          label: 'Show',
          value: value.enabled,
          onChanged: (v) => onChanged(enabled: v),
        ),
        const SizedBox(width: 16),
        _MiniToggle(
          label: 'Required',
          value: value.required,
          onChanged: value.enabled ? (v) => onChanged(required: v) : null,
        ),
      ],
    );
  }
}

/// A compact labelled switch. A null [onChanged] renders it disabled (greyed).
class _MiniToggle extends StatelessWidget {
  const _MiniToggle({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: onChanged == null
                ? AppColors.charcoal300
                : AppColors.charcoal500,
          ),
        ),
        Switch(
          value: value,
          activeThumbColor: AppColors.brand500,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

/// One custom field: label + type, a Show/Required pair, reorder + delete
/// controls, and (for a dropdown) a comma-separated options editor.
class _FieldCard extends StatelessWidget {
  const _FieldCard({
    super.key,
    required this.field,
    required this.isFirst,
    required this.isLast,
    required this.onLabel,
    required this.onType,
    required this.onRequired,
    required this.onEnabled,
    required this.onOptions,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onDelete,
  });

  final CheckoutCustomField field;
  final bool isFirst;
  final bool isLast;
  final ValueChanged<String> onLabel;
  final ValueChanged<String> onType;
  final ValueChanged<bool> onRequired;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<List<String>> onOptions;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.cream50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: field.label,
                  onChanged: onLabel,
                  style: const TextStyle(fontSize: 14),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Field label (e.g. Department)',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _TypeDropdown(value: field.type, onChanged: onType),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _MiniToggle(
                label: 'Show',
                value: field.enabled,
                onChanged: onEnabled,
              ),
              const SizedBox(width: 14),
              _MiniToggle(
                label: 'Required',
                value: field.required,
                onChanged: onRequired,
              ),
              const Spacer(),
              _iconBtn(
                Icons.arrow_upward_rounded,
                isFirst ? null : onMoveUp,
                'Move up',
              ),
              _iconBtn(
                Icons.arrow_downward_rounded,
                isLast ? null : onMoveDown,
                'Move down',
              ),
              _iconBtn(
                Icons.delete_outline_rounded,
                onDelete,
                'Delete field',
                danger: true,
              ),
            ],
          ),
          if (field.type == 'SELECT') ...[
            const SizedBox(height: 8),
            TextFormField(
              initialValue: (field.options ?? const <String>[]).join(', '),
              onChanged: (v) => onOptions(
                v
                    .split(',')
                    .map((o) => o.trim())
                    .where((o) => o.isNotEmpty)
                    .toList(),
              ),
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                isDense: true,
                hintText:
                    'Dropdown options, comma-separated (e.g. Accounts, HR, IT)',
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _iconBtn(
    IconData icon,
    VoidCallback? onTap,
    String tooltip, {
    bool danger = false,
  }) {
    return IconButton(
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(),
      color: danger ? AppColors.danger : AppColors.charcoal500,
    );
  }
}

/// Compact bordered dropdown for the field type. Falls back to `TEXT` if the
/// stored value isn't one of the four known types (keeps the button valid).
class _TypeDropdown extends StatelessWidget {
  const _TypeDropdown({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final current = _kFieldTypeLabels.containsKey(value) ? value : 'TEXT';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.cream300),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: current,
          isDense: true,
          borderRadius: BorderRadius.circular(12),
          style: const TextStyle(fontSize: 13, color: AppColors.charcoal900),
          items: [
            for (final e in _kFieldTypeLabels.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

/// The first problem with [form], or null when it can be saved. Every custom
/// field needs a non-empty label; a SELECT (dropdown) field needs at least one
/// option. Reused by the settings page (and later the per-link override) to gate
/// the Save button.
String? checkoutFormProblem(CheckoutFormConfig form) {
  for (final f in form.customFields) {
    if (f.label.trim().isEmpty) return 'Every custom field needs a label';
    if (f.type == 'SELECT' && (f.options == null || f.options!.isEmpty)) {
      return 'Dropdown "${f.label}" needs at least one option';
    }
  }
  return null;
}
