import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/feedback_repository.dart';
import 'feedback_icons.dart';
import 'option_editor_sheet.dart';
import 'question_editor_sheet.dart';

/// Build/edit a single feedback form: title, questions and their options, then
/// publish it (make it the active form). Drives the existing `/feedback/*`
/// endpoints incrementally so question/option ids — and therefore historical
/// submissions — stay intact.
class FeedbackFormEditorPage extends ConsumerWidget {
  const FeedbackFormEditorPage({super.key, required this.formId});
  final String formId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(feedbackFormDetailProvider(formId));
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/feedback'),
        ),
        title: const Text('Feedback form'),
      ),
      body: AsyncValueView<FeedbackFormDetail>(
        value: detail,
        onRetry: () => ref.invalidate(feedbackFormDetailProvider(formId)),
        data: (form) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
          children: [
            _MetaCard(form: form),
            const SizedBox(height: 12),
            _PublishCard(form: form),
            const SizedBox(height: 20),
            Row(
              children: [
                Text('Questions', style: AppTypography.display(size: 18)),
                const Spacer(),
                Text('${form.questions.length}',
                    style: const TextStyle(color: AppColors.charcoal500)),
              ],
            ),
            const SizedBox(height: 10),
            if (form.questions.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No questions yet. Add at least one to publish the form.',
                  style: TextStyle(color: AppColors.charcoal500),
                ),
              ),
            for (var i = 0; i < form.questions.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _QuestionCard(
                    formId: formId, index: i, question: form.questions[i]),
              ),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              onPressed: () => showQuestionEditor(context, formId: formId),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add question'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaCard extends ConsumerWidget {
  const _MetaCard({required this.form});
  final FeedbackFormDetail form;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(form.title, style: AppTypography.display(size: 18)),
                if ((form.description ?? '').isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(form.description!,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500)),
                ],
                const SizedBox(height: 4),
                Text('${form.submissionCount} responses',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal400)),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: () => _showMetaEditor(context, form),
          ),
        ],
      ),
    );
  }
}

class _PublishCard extends ConsumerWidget {
  const _PublishCard({required this.form});
  final FeedbackFormDetail form;

  Future<void> _setActive(
      BuildContext context, WidgetRef ref, bool active) async {
    try {
      final repo = ref.read(feedbackRepositoryProvider);
      if (active) {
        await repo.activate(form.id);
      } else {
        await repo.deactivate(form.id);
      }
      ref.invalidate(feedbackFormDetailProvider(form.id));
      ref.invalidate(feedbackFormsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = form.isActive;
    return AppCard(
      child: Row(
        children: [
          Icon(active ? Icons.check_circle_rounded : Icons.public_off_rounded,
              color: active ? AppColors.sage600 : AppColors.charcoal400),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(active ? 'Live on your storefront' : 'Not published',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  active
                      ? 'Customers can see this form.'
                      : 'Publishing replaces any other active form.',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          active
              ? OutlinedButton(
                  onPressed: () => _setActive(context, ref, false),
                  child: const Text('Unpublish'),
                )
              : FilledButton(
                  onPressed: () => _setActive(context, ref, true),
                  child: const Text('Publish'),
                ),
        ],
      ),
    );
  }
}

class _QuestionCard extends ConsumerWidget {
  const _QuestionCard(
      {required this.formId, required this.index, required this.question});
  final String formId;
  final int index;
  final FeedbackQuestion question;

  static const _typeLabels = {
    'ICON_CARDS': 'Choices',
    'TEXT_INPUT': 'Text',
    'RATING': 'Rating',
  };

  Future<void> _deleteQuestion(BuildContext context, WidgetRef ref) async {
    if (!await _confirmDelete(
        context, 'Delete question?', 'This question and its options are removed.')) {
      return;
    }
    try {
      await ref.read(feedbackRepositoryProvider).deleteQuestion(question.id);
      ref.invalidate(feedbackFormDetailProvider(formId));
      ref.invalidate(feedbackFormsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _deleteOption(
      BuildContext context, WidgetRef ref, FeedbackOption o) async {
    if (!await _confirmDelete(context, 'Delete option?', '"${o.label}" is removed.')) {
      return;
    }
    try {
      await ref.read(feedbackRepositoryProvider).deleteOption(o.id);
      ref.invalidate(feedbackFormDetailProvider(formId));
      ref.invalidate(feedbackFormsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isChoices = question.type == 'ICON_CARDS';
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: AppColors.brand50,
                child: Text('${index + 1}',
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.brand700)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(question.text,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Row(children: [
                      StatusChip(_typeLabels[question.type] ?? question.type,
                          tone: StatusTone.neutral),
                      if (!question.isRequired) ...[
                        const SizedBox(width: 8),
                        const Text('Optional',
                            style: TextStyle(
                                fontSize: 11, color: AppColors.charcoal400)),
                      ],
                    ]),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert_rounded, size: 20),
                onSelected: (v) {
                  if (v == 'edit') {
                    showQuestionEditor(context,
                        formId: formId, question: question);
                  } else if (v == 'delete') {
                    _deleteQuestion(context, ref);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
            ],
          ),
          if (isChoices) ...[
            const SizedBox(height: 8),
            for (final o in question.options)
              _OptionRow(
                option: o,
                onEdit: () => showOptionEditor(context,
                    formId: formId, questionId: question.id, option: o),
                onDelete: () => _deleteOption(context, ref, o),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => showOptionEditor(context,
                    formId: formId, questionId: question.id),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add option'),
              ),
            ),
          ] else if (question.type == 'TEXT_INPUT') ...[
            const SizedBox(height: 8),
            Text(
              'Open text answer'
              '${(question.placeholder ?? '').isNotEmpty ? ' · "${question.placeholder}"' : ''}',
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ] else ...[
            const SizedBox(height: 8),
            const Text('1–5 star rating',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
          ],
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow(
      {required this.option, required this.onEdit, required this.onDelete});
  final FeedbackOption option;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  Color get _sentimentColor => switch (option.sentiment) {
        'POSITIVE' => AppColors.sage600,
        'NEGATIVE' => AppColors.danger,
        _ => AppColors.warning,
      };

  String get _actionLabel => switch (option.action) {
        'THANK_YOU' => 'Submit',
        'FOLLOW_UP_TEXT' => 'Ask more',
        _ => 'Next',
      };

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onEdit,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(feedbackIconData(option.iconName),
                size: 18, color: _sentimentColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text(option.label,
                  style: const TextStyle(fontSize: 13.5)),
            ),
            Text(_actionLabel,
                style: const TextStyle(
                    fontSize: 11, color: AppColors.charcoal400)),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 16),
              color: AppColors.charcoal400,
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

// ---- form title/description editor ----

void _showMetaEditor(BuildContext context, FeedbackFormDetail form) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _MetaSheet(form: form),
  );
}

class _MetaSheet extends ConsumerStatefulWidget {
  const _MetaSheet({required this.form});
  final FeedbackFormDetail form;
  @override
  ConsumerState<_MetaSheet> createState() => _MetaSheetState();
}

class _MetaSheetState extends ConsumerState<_MetaSheet> {
  late final _title = TextEditingController(text: widget.form.title);
  late final _desc =
      TextEditingController(text: widget.form.description ?? '');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Title is required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(feedbackRepositoryProvider).updateForm(widget.form.id,
          title: title, description: _desc.text.trim());
      ref.invalidate(feedbackFormDetailProvider(widget.form.id));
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Form details', style: AppTypography.display(size: 20)),
          const SizedBox(height: 16),
          TextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Title'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _desc,
            maxLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration:
                const InputDecoration(labelText: 'Description (optional)'),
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
              child: Text(_saving ? 'Saving…' : 'Save'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared confirm dialog.
Future<bool> _confirmDelete(
    BuildContext context, String title, String message) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete')),
      ],
    ),
  );
  return ok ?? false;
}
