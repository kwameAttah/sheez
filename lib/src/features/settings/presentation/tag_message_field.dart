import 'package:flutter/material.dart';

/// A multiline SMS-message editor with tap-to-insert `{{merge_tag}}` chips, used
/// to customize customer-notification templates. Tapping a chip inserts its token
/// at the cursor (replacing any selection). The [controller] is owned by the
/// parent so it can read the edited text back.
class TagMessageField extends StatelessWidget {
  const TagMessageField({
    super.key,
    required this.controller,
    required this.tags,
    this.hint,
  });

  final TextEditingController controller;

  /// `(token, label)` pairs, e.g. `('{{first_name}}', 'First name')`.
  final List<(String, String)> tags;
  final String? hint;

  void _insert(String token) {
    final text = controller.text;
    final sel = controller.selection;
    final start = sel.start < 0 ? text.length : sel.start;
    final end = sel.end < 0 ? text.length : sel.end;
    final next = text.replaceRange(start, end, token);
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + token.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: controller,
          minLines: 3,
          maxLines: 8,
          maxLength: 1600,
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (token, label) in tags)
              ActionChip(
                label: Text(label, style: const TextStyle(fontSize: 12)),
                onPressed: () => _insert(token),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
          ],
        ),
      ],
    );
  }
}
