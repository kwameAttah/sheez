import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../apply/data/lead_form_models.dart';
import '../../apply/presentation/application_field_input.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

/// The application-form builder — what a shop is asked on `/apply/{token}`.
///
/// It starts as a complete template (the server seeds it), so the job here is
/// editing, not authoring from nothing. Fields marked with the shop icon feed
/// the Add-store wizard when the lead converts: those can be relabelled and
/// reworded freely but not deleted, retyped or hidden, because dropping one
/// would quietly break conversion for every application taken afterwards. The
/// server enforces the same rule, so a stale tab can't get round it.
class LeadFormPage extends StatelessWidget {
  const LeadFormPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ConsolePage(
      title: 'Application form',
      subtitle: 'What shops fill in on the link you send them.',
      child: _LeadFormEditor(),
    );
  }
}

class _LeadFormEditor extends ConsumerStatefulWidget {
  const _LeadFormEditor();

  @override
  ConsumerState<_LeadFormEditor> createState() => _LeadFormEditorState();
}

class _LeadFormEditorState extends ConsumerState<_LeadFormEditor> {
  LeadForm? _draft;

  /// The version the draft was loaded from — used to tell "someone else saved"
  /// from "we just saved".
  int? _loadedVersion;
  bool _dirty = false;
  bool _busy = false;
  String? _error;

  final _title = TextEditingController();
  final _intro = TextEditingController();
  final _success = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _intro.dispose();
    _success.dispose();
    super.dispose();
  }

  void _adopt(LeadForm form) {
    _draft = form;
    _loadedVersion = form.version;
    _title.text = form.title;
    _intro.text = form.intro;
    _success.text = form.successMessage;
    _dirty = false;
  }

  void _mutate(List<LeadFormField> fields) {
    setState(() {
      _draft = _draft!.copyWith(fields: _renumber(fields));
      _dirty = true;
    });
  }

  static List<LeadFormField> _renumber(List<LeadFormField> fields) =>
      [for (var i = 0; i < fields.length; i++) fields[i].copyWith(sortOrder: i)];

  // ---- field operations ----------------------------------------------------

  void _patch(int index, LeadFormField next) {
    final list = [..._draft!.fields];
    list[index] = next;
    _mutate(list);
  }

  /// Swap with the neighbour **inside the same section** — moving a field
  /// across a section boundary is a section change, not a reorder, and doing
  /// it silently on an arrow tap surprises people.
  void _move(int index, int delta) {
    final list = [..._draft!.fields];
    final j = index + delta;
    if (j < 0 || j >= list.length) return;
    if (list[j].section != list[index].section) return;
    final item = list.removeAt(index);
    list.insert(j, item);
    _mutate(list);
  }

  void _delete(int index) {
    final list = [..._draft!.fields]..removeAt(index);
    _mutate(list);
  }

  /// Append a field at the end of [section], keeping each section contiguous.
  void _addField(String section) {
    final list = [..._draft!.fields];
    final id = 'f_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final field = LeadFormField(
      id: id,
      label: '',
      type: 'TEXT',
      required: false,
      enabled: true,
      section: section,
      sortOrder: 0,
    );
    var insertAt = list.length;
    for (var i = list.length - 1; i >= 0; i--) {
      if (list[i].section == section) {
        insertAt = i + 1;
        break;
      }
    }
    list.insert(insertAt, field);
    _mutate(list);
  }

  void _addSection() {
    final existing = _draft!.sections.map((s) => s.title).toSet();
    var name = 'New section';
    var n = 2;
    while (existing.contains(name)) {
      name = 'New section $n';
      n++;
    }
    _addField(name);
  }

  void _renameSection(String from, String to) {
    final clean = to.trim();
    if (clean.isEmpty || clean == from) return;
    _mutate([
      for (final f in _draft!.fields)
        if (f.section == from) f.copyWith(section: clean) else f,
    ]);
  }

  // ---- persistence ---------------------------------------------------------

  /// The first problem that would stop a save, or null. Mirrors the server's
  /// validation so the button explains itself instead of failing on submit.
  String? get _problem {
    final form = _draft;
    if (form == null) return null;
    final ids = <String>{};
    for (final f in form.fields) {
      if (f.label.trim().isEmpty) return 'Every question needs a label';
      if (!ids.add(f.id)) return 'Two questions share the id "${f.id}"';
      if (f.hasOptions && f.options.isEmpty) {
        return '"${f.label}" is a choice question, so it needs at least one option';
      }
    }
    if (_title.text.trim().isEmpty) return 'The form needs a title';
    return null;
  }

  Future<void> _save() async {
    final problem = _problem;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await ref.read(systemRepositoryProvider).saveLeadForm(
            _draft!.copyWith(
              title: _title.text.trim(),
              intro: _intro.text.trim(),
              successMessage: _success.text.trim(),
            ),
          );
      ref.invalidate(leadFormProvider);
      if (!mounted) return;
      setState(() => _adopt(saved));
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(
            content: Text('Saved — new applications use this form straight away')));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = "Couldn't save the form. Please try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start over from the template?'),
        content: const Text(
          'This replaces every question with the standard goFoodBase '
          'application. Applications already sent to you keep their answers.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Reset form')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final fresh = await ref.read(systemRepositoryProvider).resetLeadForm();
      ref.invalidate(leadFormProvider);
      if (mounted) setState(() => _adopt(fresh));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _preview() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cream100,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _PreviewSheet(
        form: _draft!.copyWith(
          title: _title.text.trim(),
          intro: _intro.text.trim(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(leadFormProvider);

    return AsyncValueView(
      value: async,
      onRetry: () => ref.invalidate(leadFormProvider),
      data: (form) {
        // Adopt the server copy once, and again if it changed underneath us
        // while we had nothing unsaved.
        if (_draft == null || (!_dirty && form.version != _loadedVersion)) {
          _adopt(form);
        }
        return Column(
          children: [
            _toolbar(),
            if (_error != null) _errorBanner(_error!),
            Expanded(child: _body()),
          ],
        );
      },
    );
  }

  Widget _toolbar() => Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
        child: Row(
          children: [
            if (_dirty)
              const _Pill(
                text: 'Unsaved changes',
                color: AppColors.warning,
                icon: Icons.edit_rounded,
              )
            else
              _Pill(
                text: 'Version ${_draft?.version ?? 1}',
                color: AppColors.charcoal400,
                icon: Icons.check_rounded,
              ),
            const Spacer(),
            TextButton.icon(
              onPressed: _busy ? null : _reset,
              icon: const Icon(Icons.restart_alt_rounded, size: 17),
              label: const Text('Reset to template'),
            ),
            const SizedBox(width: 4),
            OutlinedButton.icon(
              onPressed: _busy || _draft == null ? null : _preview,
              icon: const Icon(Icons.visibility_outlined, size: 17),
              label: const Text('Preview'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _busy || !_dirty ? null : _save,
              icon: _busy
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save_rounded, size: 17),
              label: const Text('Save form'),
            ),
          ],
        ),
      );

  Widget _errorBanner(String message) => Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, size: 18, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(message,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.danger)),
            ),
          ],
        ),
      );

  Widget _body() {
    final form = _draft!;
    final flat = form.fields;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
      children: [
        _pageTextCard(),
        const SizedBox(height: 18),
        for (final section in form.sections) ...[
          _SectionBlock(
            title: section.title,
            onRename: (v) => _renameSection(section.title, v),
            onAddField: () => _addField(section.title),
            children: [
              for (final f in section.fields)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _FieldCard(
                    key: ValueKey('lf_${f.id}'),
                    field: f,
                    canMoveUp: _canMove(flat, f, -1),
                    canMoveDown: _canMove(flat, f, 1),
                    onChanged: (next) => _patch(flat.indexOf(f), next),
                    onMoveUp: () => _move(flat.indexOf(f), -1),
                    onMoveDown: () => _move(flat.indexOf(f), 1),
                    onDelete: () => _delete(flat.indexOf(f)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
        ],
        Center(
          child: TextButton.icon(
            onPressed: _busy ? null : _addSection,
            icon: const Icon(Icons.playlist_add_rounded, size: 18),
            label: const Text('Add a section'),
          ),
        ),
      ],
    );
  }

  static bool _canMove(List<LeadFormField> flat, LeadFormField f, int delta) {
    final i = flat.indexOf(f) + delta;
    return i >= 0 && i < flat.length && flat[i].section == f.section;
  }

  Widget _pageTextCard() => _Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _CardLabel('The page they see'),
            const SizedBox(height: 12),
            TextField(
              controller: _title,
              onChanged: (_) => setState(() => _dirty = true),
              decoration: const InputDecoration(
                labelText: 'Headline',
                isDense: true,
                helperText: 'Big text at the top of the application page.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _intro,
              onChanged: (_) => setState(() => _dirty = true),
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Intro',
                isDense: true,
                helperText: 'One short paragraph under the headline.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _success,
              onChanged: (_) => setState(() => _dirty = true),
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Thank-you message',
                isDense: true,
                helperText: 'Shown the moment they send the form.',
              ),
            ),
          ],
        ),
      );
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cream200),
        ),
        child: child,
      );
}

class _CardLabel extends StatelessWidget {
  const _CardLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          color: AppColors.charcoal500,
        ),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 5),
            Text(text,
                style: TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w700, color: color)),
          ],
        ),
      );
}

/// A named group of questions. The heading is editable in place — renaming it
/// moves every question in the group, which is what people expect.
class _SectionBlock extends StatelessWidget {
  const _SectionBlock({
    required this.title,
    required this.onRename,
    required this.onAddField,
    required this.children,
  });

  final String title;
  final ValueChanged<String> onRename;
  final VoidCallback onAddField;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextFormField(
                key: ValueKey('section_$title'),
                initialValue: title,
                onFieldSubmitted: onRename,
                onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
                style: AppTypography.display(size: 17, color: AppColors.charcoal900),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: UnderlineInputBorder(
                      borderSide: BorderSide(color: AppColors.cream400)),
                  contentPadding: EdgeInsets.symmetric(vertical: 4),
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: onAddField,
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text('Add question'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...children,
      ],
    );
  }
}

/// One question. Locked (mapped) questions keep their type and visibility —
/// the controls are disabled with a reason rather than hidden, so it's obvious
/// why this one is different.
class _FieldCard extends StatelessWidget {
  const _FieldCard({
    super.key,
    required this.field,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onChanged,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onDelete,
  });

  final LeadFormField field;
  final bool canMoveUp;
  final bool canMoveDown;
  final ValueChanged<LeadFormField> onChanged;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final locked = field.isLocked;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: locked ? AppColors.cream50 : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: locked ? AppColors.cream400 : AppColors.cream200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: field.label,
                  onChanged: (v) => onChanged(field.copyWith(label: v)),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'The question, as the shop reads it',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _TypeDropdown(
                value: field.type,
                enabled: !locked,
                onChanged: (v) => onChanged(field.copyWith(
                  type: v,
                  // Switching to a choice type with no options yet would be an
                  // unsaveable state; seed one so the row stays valid.
                  options: (v == 'SELECT' || v == 'MULTISELECT') && field.options.isEmpty
                      ? const ['Option 1']
                      : field.options,
                )),
              ),
            ],
          ),
          if (locked) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.storefront_rounded, size: 13, color: AppColors.brand500),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Becomes the store\'s ${kLeadMappingLabels[field.mapsTo] ?? field.mapsTo}'
                    ' when you convert the lead — reword it freely, but it can\'t be '
                    'removed or hidden.',
                    style: const TextStyle(
                        fontSize: 11.5, color: AppColors.charcoal500, height: 1.4),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              _MiniToggle(
                label: 'Show',
                value: field.enabled,
                onChanged: locked ? null : (v) => onChanged(field.copyWith(enabled: v)),
              ),
              const SizedBox(width: 14),
              _MiniToggle(
                label: 'Required',
                value: field.required,
                onChanged: field.enabled
                    ? (v) => onChanged(field.copyWith(required: v))
                    : null,
              ),
              const Spacer(),
              _iconBtn(Icons.arrow_upward_rounded, canMoveUp ? onMoveUp : null, 'Move up'),
              _iconBtn(Icons.arrow_downward_rounded,
                  canMoveDown ? onMoveDown : null, 'Move down'),
              _iconBtn(
                Icons.delete_outline_rounded,
                locked ? null : onDelete,
                locked ? 'Needed to create the store' : 'Delete question',
                danger: !locked,
              ),
            ],
          ),
          if (field.hasOptions) ...[
            const SizedBox(height: 8),
            TextFormField(
              initialValue: field.options.join(', '),
              onChanged: (v) => onChanged(field.copyWith(
                options: v
                    .split(',')
                    .map((o) => o.trim())
                    .where((o) => o.isNotEmpty)
                    .toList(),
              )),
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Options',
                hintText: 'Comma-separated, e.g. Owner, Manager, Partner',
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: field.helpText ?? '',
                  onChanged: (v) =>
                      onChanged(field.copyWith(helpText: v.trim().isEmpty ? '' : v)),
                  style: const TextStyle(fontSize: 12.5),
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Hint under the question',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              if (field.type != 'CHECKBOX' && !field.hasOptions) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    initialValue: field.placeholder ?? '',
                    onChanged: (v) => onChanged(
                        field.copyWith(placeholder: v.trim().isEmpty ? '' : v)),
                    style: const TextStyle(fontSize: 12.5),
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Example answer',
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _iconBtn(IconData icon, VoidCallback? onTap, String tooltip,
          {bool danger = false}) =>
      IconButton(
        onPressed: onTap,
        icon: Icon(icon, size: 18),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.all(6),
        constraints: const BoxConstraints(),
        color: danger ? AppColors.danger : AppColors.charcoal500,
      );
}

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
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: onChanged == null ? AppColors.charcoal300 : AppColors.charcoal500,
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

class _TypeDropdown extends StatelessWidget {
  const _TypeDropdown({
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final current = kLeadFieldTypeLabels.containsKey(value) ? value : 'TEXT';
    return Tooltip(
      message: enabled ? '' : 'Fixed — this answer creates the store',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: enabled ? Colors.white : AppColors.charcoal50,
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
              for (final e in kLeadFieldTypeLabels.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: enabled
                ? (v) {
                    if (v != null) onChanged(v);
                  }
                : null,
          ),
        ),
      ),
    );
  }
}

/// Exactly what the shop will see, rendered with the same widgets the public
/// page uses — so "looks fine in the editor, broken on the link" can't happen.
class _PreviewSheet extends StatefulWidget {
  const _PreviewSheet({required this.form});

  final LeadForm form;

  @override
  State<_PreviewSheet> createState() => _PreviewSheetState();
}

class _PreviewSheetState extends State<_PreviewSheet> {
  final Map<String, dynamic> _answers = {};

  @override
  Widget build(BuildContext context) {
    final form = widget.form;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 640,
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 10, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Preview',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Nothing here is saved — type away.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
                ),
              ),
            ),
            Flexible(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                children: [
                  Text(form.title,
                      style: AppTypography.display(
                          size: 23, color: AppColors.charcoal950, height: 1.2)),
                  if (form.intro.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(form.intro,
                        style: const TextStyle(
                            fontSize: 14, color: AppColors.charcoal600, height: 1.5)),
                  ],
                  const SizedBox(height: 20),
                  for (final section in form.sections) ...[
                    Text(
                      section.title.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.9,
                        color: AppColors.brand600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final f in section.fields)
                      if (f.enabled)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: ApplicationFieldInput(
                            field: f,
                            value: _answers[f.id],
                            onChanged: (v) => setState(() => _answers[f.id] = v),
                          ),
                        ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
