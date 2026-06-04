import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../data/feedback_repository.dart';

/// Opens the add/edit question sheet. Pass [question] to edit, omit to add.
void showQuestionEditor(
  BuildContext context, {
  required String formId,
  FeedbackQuestion? question,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _QuestionEditorSheet(formId: formId, question: question),
  );
}

const _questionTypes = {
  'ICON_CARDS': 'Icon cards (tap to choose)',
  'TEXT_INPUT': 'Text answer',
  'RATING': 'Star rating',
};

class _QuestionEditorSheet extends ConsumerStatefulWidget {
  const _QuestionEditorSheet({required this.formId, this.question});
  final String formId;
  final FeedbackQuestion? question;

  @override
  ConsumerState<_QuestionEditorSheet> createState() =>
      _QuestionEditorSheetState();
}

class _QuestionEditorSheetState extends ConsumerState<_QuestionEditorSheet> {
  late final _text = TextEditingController(text: widget.question?.text ?? '');
  late final _placeholder =
      TextEditingController(text: widget.question?.placeholder ?? '');
  late String _type = widget.question?.type ?? 'ICON_CARDS';
  late bool _required = widget.question?.isRequired ?? true;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.question != null;

  @override
  void dispose() {
    _text.dispose();
    _placeholder.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _text.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Question text is required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(feedbackRepositoryProvider);
    final placeholder = _type == 'TEXT_INPUT' ? _placeholder.text.trim() : null;
    try {
      if (_isEdit) {
        await repo.updateQuestion(widget.question!.id,
            text: text,
            type: _type,
            isRequired: _required,
            placeholder: placeholder);
      } else {
        await repo.addQuestion(widget.formId,
            text: text,
            type: _type,
            isRequired: _required,
            placeholder: placeholder);
      }
      ref.invalidate(feedbackFormDetailProvider(widget.formId));
      ref.invalidate(feedbackFormsProvider);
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
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_isEdit ? 'Edit question' : 'Add question',
                style: AppTypography.display(size: 20)),
            const SizedBox(height: 16),
            TextField(
              controller: _text,
              maxLines: null,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  labelText: 'Question', hintText: 'e.g. How was your experience?'),
            ),
            const SizedBox(height: 12),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Answer type'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: _type,
                  items: [
                    for (final e in _questionTypes.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => setState(() => _type = v ?? _type),
                ),
              ),
            ),
            if (_type == 'TEXT_INPUT') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _placeholder,
                decoration: const InputDecoration(
                    labelText: 'Placeholder (optional)',
                    hintText: 'e.g. Tell us more...'),
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Required'),
              value: _required,
              activeThumbColor: AppColors.brand500,
              onChanged: (v) => setState(() => _required = v),
            ),
            if (_type == 'ICON_CARDS')
              const Text(
                'Add the tappable answer options after saving the question.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving
                    ? 'Saving…'
                    : (_isEdit ? 'Save changes' : 'Add question')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
