import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../data/feedback_repository.dart';
import '../data/feedback_templates.dart';

/// Opens the "New feedback form" picker: start from scratch or a template.
void showTemplatePicker(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _TemplatePickerSheet(),
  );
}

class _TemplatePickerSheet extends ConsumerStatefulWidget {
  const _TemplatePickerSheet();
  @override
  ConsumerState<_TemplatePickerSheet> createState() =>
      _TemplatePickerSheetState();
}

class _TemplatePickerSheetState extends ConsumerState<_TemplatePickerSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _create(Future<String> Function() create) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await create();
      if (!mounted) return;
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      router.go('/feedback/forms/$id');
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.read(feedbackRepositoryProvider);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: _busy
          ? const SizedBox(
              height: 180,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.6),
                    SizedBox(height: 14),
                    Text('Creating form…'),
                  ],
                ),
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('New feedback form',
                    style: AppTypography.display(size: 20)),
                const SizedBox(height: 4),
                const Text('Start from a template or build your own.',
                    style: TextStyle(
                        fontSize: 13, color: AppColors.charcoal500)),
                const SizedBox(height: 16),
                _PickTile(
                  icon: Icons.edit_note_rounded,
                  title: 'Start from scratch',
                  subtitle: 'A blank form you build yourself.',
                  onTap: () => _create(() async =>
                      (await repo.createForm(title: 'New feedback form')).id),
                ),
                const SizedBox(height: 8),
                for (final t in feedbackTemplates) ...[
                  _PickTile(
                    icon: t.icon,
                    title: t.name,
                    subtitle: t.description,
                    trailing: '${t.questionCount} q',
                    onTap: () => _create(() => repo.createFromTemplate(t)),
                  ),
                  const SizedBox(height: 8),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 4),
                  Text(_error!,
                      style: const TextStyle(color: AppColors.danger)),
                ],
              ],
            ),
    );
  }
}

class _PickTile extends StatelessWidget {
  const _PickTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final String? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: AppCard(
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: AppColors.brand50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: AppColors.brand600, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500)),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Text(trailing!,
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.charcoal400)),
            ],
          ],
        ),
      ),
    );
  }
}
