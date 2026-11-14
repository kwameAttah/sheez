import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/theme/app_colors.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_programmes_page.dart';

/// Upload a school's or company's list: choose the file, review what the system
/// made of it, decide the uncertain rows, then save. Nothing is saved before
/// the last step.
///
/// The server works the plan out again when saving, so what is shown here is a
/// preview, never the authority.
class MemberImportDialog extends ConsumerStatefulWidget {
  const MemberImportDialog({super.key, required this.programme, this.initialRows, this.initialPlan});
  final MpProgramme programme;

  /// Test seam: start on the review step with these rows and this plan.
  final List<MpImportRow>? initialRows;
  final MpImportPlan? initialPlan;

  @override
  ConsumerState<MemberImportDialog> createState() => _MemberImportDialogState();
}

enum _Step { choose, review, done }

class _MemberImportDialogState extends ConsumerState<MemberImportDialog> {
  late _Step _step = widget.initialPlan == null ? _Step.choose : _Step.review;
  late List<MpImportRow> _rows = widget.initialRows ?? const [];
  late MpImportPlan? _plan = widget.initialPlan;
  String? _filename;
  bool _busy = false;
  String? _error;
  MpImportResult? _result;

  /// Possible duplicates: row → 'UPDATE' | 'ADD_NEW' | 'SKIP'. Absent = undecided.
  final Map<int, String> _decisions = {};

  /// Members the file left out that staff chose to mark as left.
  final Set<String> _inactivate = {};

  MealProgrammesRepository get _repo => ref.read(mealProgrammesRepositoryProvider);

  Future<void> _template() async {
    try {
      final bytes = await _repo.template(school: widget.programme.isSchool);
      const name = 'member-list-template.xlsx';
      await Share.shareXFiles(
        [
          XFile.fromData(
            bytes,
            name: name,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ),
        ],
        fileNameOverrides: [name],
      );
    } catch (e) {
      if (mounted) setState(() => _error = mpErrorText(e));
    }
  }

  Future<void> _pick() async {
    final res = await FilePicker.platform.pickFiles(
      withData: true,
      type: FileType.custom,
      allowedExtensions: const ['csv', 'xlsx', 'xls'],
    );
    final file = res?.files.single;
    final bytes = file?.bytes;
    if (file == null || bytes == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final parsed = await _repo.parseFile(bytes, file.name);
      final plan = await _repo.previewImport(widget.programme.id, parsed.rows);
      if (!mounted) return;
      setState(() {
        _rows = parsed.rows;
        _filename = parsed.filename;
        _plan = plan;
        _step = _Step.review;
        _busy = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  Future<void> _commit() async {
    final plan = _plan!;
    final decisions = <int, Map<String, dynamic>>{};
    for (final r in plan.of('POSSIBLE_DUPLICATE')) {
      final d = _decisions[r.row];
      if (d == 'UPDATE' && r.memberId != null) {
        decisions[r.row] = {'action': 'UPDATE', 'memberId': r.memberId};
      } else if (d == 'ADD_NEW') {
        decisions[r.row] = {'action': 'ADD_NEW'};
      } else {
        decisions[r.row] = {'action': 'SKIP'};
      }
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _repo.commitImport(
        widget.programme.id,
        rows: _rows,
        decisions: decisions,
        missing: {for (final id in _inactivate) id: 'INACTIVATE'},
        filename: _filename,
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _step = _Step.done;
        _busy = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: EdgeInsets.all(size.width < 600 ? 8 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, maxHeight: size.height * 0.9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      switch (_step) {
                        _Step.choose => 'Upload a list',
                        _Step.review => 'Check before saving',
                        _Step.done => 'List saved',
                      },
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _busy ? null : () => Navigator.pop(context, _step == _Step.done),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: switch (_step) {
                  _Step.choose => _choose(),
                  _Step.review => _review(_plan!),
                  _Step.done => _done(_result!),
                },
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              // A Wrap: "Cancel, save nothing" and "Save" do not fit one line
              // on a phone.
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: switch (_step) {
                  _Step.choose => [
                      TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
                    ],
                  _Step.review => [
                      TextButton(
                        onPressed: _busy ? null : () => Navigator.pop(context, false),
                        child: const Text('Cancel, save nothing'),
                      ),
                      FilledButton(
                        key: const Key('mp-import-save'),
                        onPressed: _busy ? null : _commit,
                        child: Text(_busy ? 'Saving…' : 'Save'),
                      ),
                    ],
                  _Step.done => [
                      FilledButton(
                        key: const Key('mp-import-close'),
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Done'),
                      ),
                    ],
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _choose() {
    final p = widget.programme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Upload the list ${p.isSchool ? 'the school' : 'the company'} gave you, as Excel or CSV. '
          'You will see what will change before anything is saved.',
        ),
        const SizedBox(height: 12),
        Text(
          p.isSchool
              ? 'It needs a Name and a Class column, and a Parent phone column. A Student ID column makes matching more reliable.'
              : 'It needs a Name and a Department column. A Staff ID column makes matching more reliable.',
          style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              key: const Key('mp-import-pick'),
              onPressed: _busy ? null : _pick,
              icon: const Icon(Icons.upload_file_outlined, size: 18),
              label: Text(_busy ? 'Reading the file…' : 'Choose a file'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _template,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('Download our template'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        const Text(
          'Uploading a new list each term updates the people already here. It never adds them twice, and it never removes anyone unless you choose to.',
          style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
        ),
      ],
    );
  }

  Widget _review(MpImportPlan plan) {
    final fresh = plan.of('NEW');
    final changed = plan.of('CHANGED');
    final unchanged = plan.of('UNCHANGED');
    final dups = plan.of('POSSIBLE_DUPLICATE');
    final problems = plan.of('PROBLEM');
    final undecided = dups.where((r) => !_decisions.containsKey(r.row)).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _Count('New', fresh.length, AppColors.sage100),
            _Count('Changed', changed.length, AppColors.brand50),
            _Count('No change', unchanged.length, AppColors.charcoal100),
            _Count('To decide', dups.length, const Color(0xFFFBF1DD)),
            _Count('Cannot be read', problems.length, const Color(0xFFFBE9E9)),
            _Count('Not on this list', plan.missing.length, AppColors.charcoal100),
          ],
        ),
        if (dups.isNotEmpty) ...[
          _SectionTitle('Decide: is this someone already here?', '$undecided not decided yet. Undecided rows are left out.'),
          for (final r in dups) _duplicate(r),
        ],
        if (changed.isNotEmpty) ...[
          const _SectionTitle('Changed', 'These people are already here. Their details will be updated.'),
          for (final r in changed)
            _RowTile(
              title: r.memberName ?? r.name,
              lines: [for (final c in r.changes) '${c.label}: ${c.from.isEmpty ? 'none' : c.from} → ${c.to}'],
            ),
        ],
        if (problems.isNotEmpty) ...[
          const _SectionTitle('Cannot be read', 'These rows will be left out. Fix them in the file and upload it again.'),
          for (final r in problems)
            _RowTile(
              title: 'Row ${r.row}${r.name.isEmpty ? '' : ': ${r.name}'}',
              lines: r.reasons,
              danger: true,
            ),
        ],
        if (plan.missing.isNotEmpty) ...[
          const _SectionTitle(
            'Not on this list',
            'These people are here but not in the file. They stay unless you tick them.',
          ),
          for (final m in plan.missing)
            CheckboxListTile(
              key: Key('mp-missing-${m.memberId}'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text('${m.name} · ${m.group}'),
              subtitle: const Text('Tick to mark as left'),
              value: _inactivate.contains(m.memberId),
              onChanged: (v) => setState(() => v == true ? _inactivate.add(m.memberId) : _inactivate.remove(m.memberId)),
            ),
        ],
        if (fresh.isNotEmpty) ...[
          _SectionTitle('New', '${fresh.length} will be added.'),
          for (final r in fresh.take(8)) _RowTile(title: r.name, lines: [r.group]),
          if (fresh.length > 8)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('and ${fresh.length - 8} more', style: const TextStyle(color: AppColors.charcoal500)),
            ),
        ],
        if (fresh.isEmpty && changed.isEmpty && dups.isEmpty && plan.missing.isEmpty && problems.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: Text('This list matches what is already here. Saving will change nothing.'),
          ),
      ],
    );
  }

  Widget _duplicate(MpPlannedRow r) {
    final choice = _decisions[r.row];
    final inFile = r.duplicateOfRow != null;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFBF1DD),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Row ${r.row}: ${r.name} · ${r.group}', style: const TextStyle(fontWeight: FontWeight.w700)),
          for (final reason in r.reasons) Text(reason, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (!inFile && r.memberId != null)
                ChoiceChip(
                  key: Key('mp-dup-same-${r.row}'),
                  label: Text('Same person as ${r.memberName ?? 'them'}'),
                  selected: choice == 'UPDATE',
                  onSelected: (_) => setState(() => _decisions[r.row] = 'UPDATE'),
                ),
              ChoiceChip(
                key: Key('mp-dup-new-${r.row}'),
                label: const Text('A different person, add them'),
                selected: choice == 'ADD_NEW',
                onSelected: (_) => setState(() => _decisions[r.row] = 'ADD_NEW'),
              ),
              ChoiceChip(
                key: Key('mp-dup-skip-${r.row}'),
                label: const Text('Leave out'),
                selected: choice == 'SKIP',
                onSelected: (_) => setState(() => _decisions[r.row] = 'SKIP'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _done(MpImportResult r) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.check_circle_rounded, color: AppColors.success, size: 36),
        const SizedBox(height: 12),
        _ResultLine('Added', r.created),
        _ResultLine('Updated', r.updated),
        _ResultLine('No change', r.unchanged),
        _ResultLine('Left out', r.skipped),
        _ResultLine('Marked as left', r.inactivated),
        const SizedBox(height: 8),
        const Text(
          'This upload is kept in the programme\'s history.',
          style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
        ),
      ],
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.label, this.count, this.color);
  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
      child: Text('$count $label', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, this.subtitle);
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          Text(subtitle, style: const TextStyle(fontSize: 13, color: AppColors.charcoal600)),
        ],
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.title, required this.lines, this.danger = false});
  final String title;
  final List<String> lines;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          for (final l in lines)
            Text(l, style: TextStyle(fontSize: 13, color: danger ? AppColors.danger : AppColors.charcoal600)),
        ],
      ),
    );
  }
}

class _ResultLine extends StatelessWidget {
  const _ResultLine(this.label, this.count);
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(width: 140, child: Text(label, style: const TextStyle(color: AppColors.charcoal600))),
          Text('$count', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        ],
      ),
    );
  }
}
