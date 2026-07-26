import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../data/lead_form_models.dart';

/// Renders one [LeadFormField] as its input control. Kept separate from the
/// page so the console's form builder can show a live preview of exactly what
/// the applicant will see.
///
/// Values are held by the parent (a plain `Map<String, dynamic>` keyed by field
/// id, which is also the wire shape), so this widget is fully controlled — the
/// one exception being text controllers, which the parent owns and passes in so
/// typing doesn't lose the cursor on rebuild.
class ApplicationFieldInput extends StatelessWidget {
  const ApplicationFieldInput({
    super.key,
    required this.field,
    required this.value,
    required this.onChanged,
    this.controller,
    this.enabled = true,
    this.errorText,
  });

  final LeadFormField field;
  final dynamic value;
  final ValueChanged<dynamic> onChanged;
  final TextEditingController? controller;
  final bool enabled;
  final String? errorText;

  bool get _isText =>
      field.type == 'TEXT' ||
      field.type == 'TEXTAREA' ||
      field.type == 'EMAIL' ||
      field.type == 'PHONE' ||
      field.type == 'NUMBER';

  @override
  Widget build(BuildContext context) {
    // A yes/no field reads better as a single tappable row with its label
    // inside, so it skips the standard label-above-control layout — but it
    // still needs its error, since a required tickbox must be ticked.
    if (field.type == 'CHECKBOX') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [_checkbox(), if (errorText != null) _error()],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(),
        if (field.helpText != null && field.helpText!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            field.helpText!,
            style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500, height: 1.35),
          ),
        ],
        const SizedBox(height: 8),
        if (_isText) _textInput(),
        if (field.type == 'SELECT') _select(),
        if (field.type == 'MULTISELECT') _multiSelect(),
        if (errorText != null) _error(),
      ],
    );
  }

  Widget _error() => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, size: 14, color: AppColors.danger),
            const SizedBox(width: 5),
            Expanded(
              child: Text(errorText!,
                  style: const TextStyle(fontSize: 12, color: AppColors.danger)),
            ),
          ],
        ),
      );

  Widget _label() => RichText(
        text: TextSpan(
          text: field.label,
          style: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: AppColors.charcoal900,
          ),
          children: [
            if (field.required)
              const TextSpan(
                text: ' *',
                style: TextStyle(color: AppColors.brand500, fontWeight: FontWeight.w700),
              )
            else
              const TextSpan(
                text: '  optional',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: AppColors.charcoal400,
                ),
              ),
          ],
        ),
      );

  Widget _textInput() {
    final multiline = field.type == 'TEXTAREA';
    return TextField(
      controller: controller,
      enabled: enabled,
      onChanged: onChanged,
      minLines: multiline ? 3 : 1,
      maxLines: multiline ? 5 : 1,
      textCapitalization: field.type == 'EMAIL'
          ? TextCapitalization.none
          : multiline
              ? TextCapitalization.sentences
              : TextCapitalization.words,
      keyboardType: switch (field.type) {
        'EMAIL' => TextInputType.emailAddress,
        'PHONE' => TextInputType.phone,
        'NUMBER' => TextInputType.number,
        'TEXTAREA' => TextInputType.multiline,
        _ => TextInputType.text,
      },
      inputFormatters:
          field.type == 'NUMBER' ? [FilteringTextInputFormatter.digitsOnly] : null,
      decoration: InputDecoration(
        hintText: field.placeholder,
        errorText: null, // shown below the control so help text stays readable
        filled: true,
        fillColor: enabled ? Colors.white : AppColors.charcoal50,
      ),
    );
  }

  Widget _select() {
    final current = field.options.contains(value) ? value as String : null;
    return DropdownButtonFormField<String>(
      initialValue: current,
      isExpanded: true,
      decoration: InputDecoration(
        hintText: field.placeholder ?? 'Choose one',
        filled: true,
        fillColor: enabled ? Colors.white : AppColors.charcoal50,
      ),
      items: [
        for (final o in field.options) DropdownMenuItem(value: o, child: Text(o)),
      ],
      onChanged: enabled ? (v) => onChanged(v) : null,
    );
  }

  Widget _multiSelect() {
    final picked = <String>{
      ...((value as List?) ?? const []).map((e) => e.toString()),
    };
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final o in field.options)
          FilterChip(
            label: Text(o),
            selected: picked.contains(o),
            showCheckmark: true,
            onSelected: enabled
                ? (sel) {
                    final next = {...picked};
                    if (sel) {
                      next.add(o);
                    } else {
                      next.remove(o);
                    }
                    onChanged(next.toList());
                  }
                : null,
          ),
      ],
    );
  }

  Widget _checkbox() {
    final on = value == true;
    return Material(
      color: on ? AppColors.brand50 : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? () => onChanged(!on) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: on ? AppColors.brand200 : AppColors.cream300),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: on,
                onChanged: enabled ? (v) => onChanged(v ?? false) : null,
                activeColor: AppColors.brand500,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 9),
                      child: Text(
                        field.label,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w600, height: 1.3),
                      ),
                    ),
                    if (field.helpText != null && field.helpText!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 6),
                        child: Text(
                          field.helpText!,
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.charcoal500, height: 1.35),
                        ),
                      )
                    else
                      const SizedBox(height: 9),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How an answer reads back on the read-only summary (and in the console's
/// lead detail). Empty answers come back as `null` so callers can skip them.
String? formatAnswer(LeadFormField field, dynamic value) {
  if (value == null) return null;
  if (field.type == 'CHECKBOX') return value == true ? 'Yes' : 'No';
  if (value is List) {
    final list = value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    return list.isEmpty ? null : list.join(', ');
  }
  final s = value.toString().trim();
  return s.isEmpty ? null : s;
}
