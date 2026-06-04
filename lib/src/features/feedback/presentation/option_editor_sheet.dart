import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../data/feedback_repository.dart';
import 'feedback_icons.dart';

/// Opens the add/edit option sheet. Pass [option] to edit, omit to add.
void showOptionEditor(
  BuildContext context, {
  required String formId,
  required String questionId,
  FeedbackOption? option,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _OptionEditorSheet(
        formId: formId, questionId: questionId, option: option),
  );
}

const _sentiments = {
  'POSITIVE': 'Positive',
  'NEUTRAL': 'Neutral',
  'NEGATIVE': 'Negative',
};
const _actions = {
  'NEXT_QUESTION': 'Go to next question',
  'THANK_YOU': 'Thank you & submit',
  'FOLLOW_UP_TEXT': 'Ask for more detail',
};

class _OptionEditorSheet extends ConsumerStatefulWidget {
  const _OptionEditorSheet({
    required this.formId,
    required this.questionId,
    this.option,
  });
  final String formId;
  final String questionId;
  final FeedbackOption? option;

  @override
  ConsumerState<_OptionEditorSheet> createState() => _OptionEditorSheetState();
}

class _OptionEditorSheetState extends ConsumerState<_OptionEditorSheet> {
  late final _label = TextEditingController(text: widget.option?.label ?? '');
  late final _prompt =
      TextEditingController(text: widget.option?.followUpPrompt ?? '');
  late String? _icon = widget.option?.iconName;
  late String _sentiment = widget.option?.sentiment ?? 'NEUTRAL';
  late String _action = widget.option?.action ?? 'NEXT_QUESTION';
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.option != null;

  @override
  void dispose() {
    _label.dispose();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final label = _label.text.trim();
    if (label.isEmpty) {
      setState(() => _error = 'Label is required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(feedbackRepositoryProvider);
    final prompt = _action == 'FOLLOW_UP_TEXT' ? _prompt.text.trim() : null;
    try {
      if (_isEdit) {
        await repo.updateOption(widget.option!.id,
            label: label,
            iconName: _icon,
            sentiment: _sentiment,
            action: _action,
            followUpPrompt: prompt);
      } else {
        await repo.addOption(widget.questionId,
            label: label,
            iconName: _icon,
            sentiment: _sentiment,
            action: _action,
            followUpPrompt: prompt);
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
            Text(_isEdit ? 'Edit option' : 'Add option',
                style: AppTypography.display(size: 20)),
            const SizedBox(height: 16),
            TextField(
              controller: _label,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  labelText: 'Label', hintText: 'e.g. Loved it'),
            ),
            const SizedBox(height: 12),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Icon'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String?>(
                  isExpanded: true,
                  value: _icon,
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('None')),
                    for (final name in feedbackIconNames)
                      DropdownMenuItem<String?>(
                        value: name,
                        child: Row(children: [
                          Icon(feedbackIconData(name),
                              size: 18, color: AppColors.charcoal600),
                          const SizedBox(width: 10),
                          Text(name),
                        ]),
                      ),
                  ],
                  onChanged: (v) => setState(() => _icon = v),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _dropdown('Sentiment', _sentiments, _sentiment,
                (v) => setState(() => _sentiment = v)),
            const SizedBox(height: 12),
            _dropdown('When chosen', _actions, _action,
                (v) => setState(() => _action = v)),
            if (_action == 'FOLLOW_UP_TEXT') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _prompt,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Follow-up prompt',
                    hintText: 'e.g. What could we do better?'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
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
                    : (_isEdit ? 'Save changes' : 'Add option')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dropdown(String label, Map<String, String> opts, String value,
      ValueChanged<String> onChanged) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          value: value,
          items: [
            for (final e in opts.entries)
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
