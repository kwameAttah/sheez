import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_programmes_page.dart';

/// Making a new programme from an old one, and bringing people across.
///
/// Duplicate makes a DRAFT with the parts asked for (serving days, meals and
/// prices, rules, dish menu). People come across with [CopyMembersDialog]: pick
/// the programme, rename classes on the way ("Basic 2" becomes "Basic 3"),
/// untick the leavers. The server matches them the way an upload does, so
/// nobody already on the new programme is added twice. Money never moves.

const _muted = TextStyle(fontSize: 13, color: AppColors.charcoal500);
const _weekdayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Basic 2" → "Basic 3", "Class 6A" → "Class 7A", "JHS 1" → "JHS 2". A class
/// with no number is left as it is.
String nextClassName(String group) {
  final m = RegExp(r'^(.*?)(\d+)(\D*)$').firstMatch(group.trim());
  if (m == null) return group;
  return '${m[1]}${int.parse(m[2]!) + 1}${m[3]}';
}

String _daysText(List<int> weekdays) {
  final d = [...weekdays]..sort();
  if (d.length == 5 && d.first == 1 && d.last == 5) return 'Monday to Friday';
  if (d.length == 7) return 'Every day';
  return d.map((x) => _weekdayShort[(x - 1).clamp(0, 6)]).join(', ');
}

/// Duplicate [source]. Pops with the new programme's id and whether the person
/// asked to bring people across next.
class DuplicateProgrammeDialog extends ConsumerStatefulWidget {
  const DuplicateProgrammeDialog({super.key, required this.source});
  final MpProgramme source;

  @override
  ConsumerState<DuplicateProgrammeDialog> createState() => _DuplicateProgrammeDialogState();
}

class _DuplicateProgrammeDialogState extends ConsumerState<DuplicateProgrammeDialog> {
  late final _name = TextEditingController(text: '${widget.source.name} (copy)');
  late String _institutionId = widget.source.institutionId;
  late DateTime _start = _defaultStart();
  DateTime? _end;
  bool _days = true;
  bool _meals = true;
  bool _rules = true;
  bool _dishes = true;
  bool _people = true;
  bool _saving = false;
  String? _error;

  DateTime _defaultStart() {
    final end = widget.source.endDate;
    final today = DateTime.now();
    if (end != null && end.isNotEmpty) {
      final after = DateTime.parse(end).add(const Duration(days: 1));
      if (after.isAfter(today)) return after;
    }
    return DateTime(today.year, today.month, today.day);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool start}) async {
    final d = await showDatePicker(
      context: context,
      initialDate: start ? _start : (_end ?? _start.add(const Duration(days: 90))),
      firstDate: start ? DateTime(2024) : _start,
      lastDate: DateTime(2035),
    );
    if (d == null) return;
    setState(() {
      if (start) {
        _start = d;
        if (_end != null && _end!.isBefore(d)) _end = null;
      } else {
        _end = d;
      }
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the new programme a name');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final p = await ref.read(mealProgrammesRepositoryProvider).duplicate(widget.source.id, {
        'name': name,
        'institutionId': _institutionId,
        'startDate': mpIsoDate(_start),
        'endDate': _end == null ? null : mpIsoDate(_end!),
        'copy': {'days': _days, 'meals': _meals, 'rules': _rules, 'dishes': _dishes},
      });
      if (mounted) Navigator.pop(context, (id: p.id, people: _people));
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.source;
    final schools = ref.watch(mpInstitutionsProvider).valueOrNull ?? const <MpInstitution>[];
    final mealsLine = s.slots.isEmpty
        ? 'No meals set yet'
        : s.slots.map((x) => x.shownPriceCents == null ? x.name : '${x.name} ${mpMoney(x.shownPriceCents!)}').join(', ');
    final rulesLine = [
      s.guardianPays ? 'Paid by parents' : 'Paid by the ${s.isSchool ? 'school' : 'company'}',
      if (s.allowAdvance) 'paying ahead allowed',
      if (s.allowArrears) 'serving on credit',
    ].join(', ');
    return AlertDialog(
      title: Text('Duplicate ${s.name}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('dup-name'),
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'New programme name', hintText: 'Term 1 lunch 2027'),
                onTap: () => _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length),
              ),
              if (schools.length > 1) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const Key('dup-institution'),
                  isExpanded: true,
                  initialValue: schools.any((i) => i.id == _institutionId) ? _institutionId : null,
                  decoration: const InputDecoration(labelText: 'For'),
                  items: [for (final i in schools) DropdownMenuItem(value: i.id, child: Text(i.name, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setState(() => _institutionId = v ?? _institutionId),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _DateField(
                      key: const Key('dup-start'),
                      label: 'Starts',
                      value: mpIsoDate(_start),
                      onTap: () => _pick(start: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _DateField(
                      key: const Key('dup-end'),
                      label: 'Ends',
                      value: _end == null ? 'No end date' : mpIsoDate(_end!),
                      onTap: () => _pick(start: false),
                      onClear: _end == null ? null : () => setState(() => _end = null),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('Bring across', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    _Tick(key: const Key('dup-days'), title: 'Serving days', subtitle: _daysText(s.weekdays), value: _days, onChanged: (v) => setState(() => _days = v)),
                    _Tick(
                      key: const Key('dup-meals'),
                      title: 'Meals and prices',
                      subtitle: '$mealsLine. Prices start on the new start date.',
                      value: _meals,
                      onChanged: (v) => setState(() => _meals = v),
                    ),
                    _Tick(key: const Key('dup-rules'), title: 'Rules', subtitle: rulesLine, value: _rules, onChanged: (v) => setState(() => _rules = v)),
                    if (s.activeDishes.isNotEmpty)
                      _Tick(
                        key: const Key('dup-dishes'),
                        title: 'Dish menu',
                        subtitle: s.activeDishes.map((d) => d.name).take(4).join(', ') + (s.activeDishes.length > 4 ? '…' : ''),
                        value: _dishes,
                        onChanged: (v) => setState(() => _dishes = v),
                      ),
                    _Tick(
                      key: const Key('dup-people'),
                      title: s.isSchool ? 'Pupils and parents' : 'Staff',
                      subtitle: s.isSchool
                          ? 'You choose who comes next: leave out leavers and move classes up a year.'
                          : 'You choose who comes next.',
                      value: _people,
                      onChanged: (v) => setState(() => _people = v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'The new programme starts as a draft and needs its own go-live. '
                'Money stays on ${s.name}: credit and debts do not move.',
                style: _muted,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('dup-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Duplicating…' : 'Duplicate'),
        ),
      ],
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({super.key, required this.label, required this.value, required this.onTap, this.onClear});
  final String label;
  final String value;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            isDense: true,
            suffixIcon: onClear == null
                ? const Icon(Icons.event_outlined, size: 18)
                : IconButton(tooltip: 'No end date', icon: const Icon(Icons.close_rounded, size: 18), onPressed: onClear),
          ),
          child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
}

class _Tick extends StatelessWidget {
  const _Tick({super.key, required this.title, required this.subtitle, required this.value, required this.onChanged});
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: value,
        onChanged: (v) => onChanged(v ?? false),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      );
}

/// Open the copy dialog full screen on a phone and as a large dialog elsewhere.
/// Returns what was copied, or null if the person backed out.
Future<MpCopyResult?> showCopyMembers(BuildContext context, MpProgramme target, {String? fromProgrammeId}) {
  final narrow = MediaQuery.sizeOf(context).width < 640;
  return showDialog<MpCopyResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) {
      final body = CopyMembersDialog(target: target, fromProgrammeId: fromProgrammeId);
      return narrow
          ? Dialog.fullscreen(child: body)
          : Dialog(
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680, maxHeight: 780), child: body),
            );
    },
  );
}

/// Bring people from another programme onto [target]: pick it, rename classes,
/// untick leavers, copy.
class CopyMembersDialog extends ConsumerStatefulWidget {
  const CopyMembersDialog({super.key, required this.target, this.fromProgrammeId});
  final MpProgramme target;
  final String? fromProgrammeId;

  @override
  ConsumerState<CopyMembersDialog> createState() => _CopyMembersDialogState();
}

class _CopyMembersDialogState extends ConsumerState<CopyMembersDialog> {
  int _step = 0; // 0 pick, 1 classes, 2 people
  String? _fromId;
  String _fromName = '';
  MpCopyPreview? _base;
  MpCopyPreview? _plan;
  final _to = <String, TextEditingController>{};
  final _bring = <String, bool>{};
  final _ticked = <String>{};
  bool _busy = false;
  String? _error;

  String get _people => widget.target.isSchool ? 'pupils' : 'people';
  String get _classWord => widget.target.isSchool ? 'class' : 'department';

  @override
  void initState() {
    super.initState();
    if (widget.fromProgrammeId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _choose(widget.fromProgrammeId!, ''));
    }
  }

  @override
  void dispose() {
    for (final c in _to.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> get _groupMap => {
        for (final g in _base?.groups ?? const <({String group, int count})>[])
          if ((_to[g.group]?.text.trim() ?? '').isNotEmpty && _to[g.group]!.text.trim() != g.group) g.group: _to[g.group]!.text.trim(),
      };

  Future<void> _choose(String fromId, String name) async {
    setState(() {
      _busy = true;
      _error = null;
      _fromId = fromId;
    });
    try {
      final pre = await ref.read(mealProgrammesRepositoryProvider).previewCopy(widget.target.id, fromProgrammeId: fromId);
      if (!mounted) return;
      for (final c in _to.values) {
        c.dispose();
      }
      _to
        ..clear()
        ..addAll({for (final g in pre.groups) g.group: TextEditingController(text: g.group)});
      _bring
        ..clear()
        ..addAll({for (final g in pre.groups) g.group: true});
      setState(() {
        _base = pre;
        _fromName = pre.sourceName.isEmpty ? name : pre.sourceName;
        _step = 1;
        _busy = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
          if (widget.fromProgrammeId != null) _step = 0;
        });
      }
    }
  }

  Future<void> _toPeople() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pre = await ref
          .read(mealProgrammesRepositoryProvider)
          .previewCopy(widget.target.id, fromProgrammeId: _fromId!, groupMap: _groupMap);
      if (!mounted) return;
      _ticked
        ..clear()
        ..addAll(pre.rows.where((r) => r.isNew && (_bring[r.fromGroup] ?? true)).map((r) => r.sourceMemberId));
      setState(() {
        _plan = pre;
        _step = 2;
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

  Future<void> _copy() async {
    final plan = _plan!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final maybes = plan.rows.where((r) => r.isMaybe && _ticked.contains(r.sourceMemberId)).map((r) => r.sourceMemberId).toList();
      final res = await ref.read(mealProgrammesRepositoryProvider).copyMembers(
            widget.target.id,
            fromProgrammeId: _fromId!,
            memberIds: _ticked.toList(),
            groupMap: _groupMap,
            confirmed: maybes,
          );
      if (mounted) Navigator.pop(context, res);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  void _moveUp() {
    for (final e in _to.entries) {
      e.value.text = nextClassName(e.key);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final steps = ['Copy from', widget.target.isSchool ? 'Classes' : 'Departments', 'Who comes'];
    return Scaffold(
      backgroundColor: Theme.of(context).dialogTheme.backgroundColor ?? Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text('Bring $_people to ${widget.target.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            key: const Key('copy-close'),
            tooltip: 'Close',
            icon: const Icon(Icons.close_rounded),
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(40),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                for (var i = 0; i < steps.length; i++) ...[
                  Flexible(
                    // The step being done keeps its whole name; the others give way on a phone.
                    flex: i == _step ? 3 : 2,
                    child: _StepDot(n: i + 1, label: steps[i], state: i < _step ? 1 : (i == _step ? 0 : -1)),
                  ),
                  if (i < steps.length - 1)
                    Container(width: 14, height: 1, margin: const EdgeInsets.symmetric(horizontal: 6), color: AppColors.charcoal200),
                ],
              ],
            ),
          ),
        ),
      ),
      body: _busy && _step == 0 && widget.fromProgrammeId != null && _base == null
          ? const Center(child: CircularProgressIndicator())
          : switch (_step) {
              0 => _pickStep(),
              1 => _classStep(),
              _ => _peopleStep(),
            },
      bottomNavigationBar: _footer(),
    );
  }

  Widget? _footer() {
    final err = _error;
    final Widget? primary = switch (_step) {
      1 => FilledButton(key: const Key('copy-next'), onPressed: _busy ? null : _toPeople, child: const Text('Next')),
      2 => FilledButton.icon(
          key: const Key('copy-save'),
          onPressed: _busy || _ticked.isEmpty ? null : _copy,
          icon: const Icon(Icons.group_add_outlined, size: 18),
          label: Text(_busy ? 'Copying…' : 'Copy ${_ticked.length} ${_ticked.length == 1 ? (widget.target.isSchool ? 'pupil' : 'person') : _people}'),
        ),
      _ => null,
    };
    if (primary == null && err == null) return null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (err != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(err, style: const TextStyle(color: AppColors.danger))),
            if (primary != null)
              Row(
                children: [
                  if (_step > 0)
                    TextButton(
                      key: const Key('copy-back'),
                      onPressed: _busy ? null : () => setState(() => _step--),
                      child: const Text('Back'),
                    ),
                  const Spacer(),
                  Flexible(flex: 6, child: primary),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _pickStep() {
    final inst = ref.watch(mpInstitutionsProvider);
    final list = inst.valueOrNull;
    if (list == null) {
      return inst.hasError
          ? Center(child: Text(mpErrorText(inst.error!)))
          : const Center(child: CircularProgressIndicator());
    }
    final options = [
      for (final i in list)
        for (final p in i.programmes)
          if (p.id != widget.target.id) (inst: i, p: p),
    ]..sort((a, b) {
        // The same school first: a new term usually comes from the last one.
        final same = (b.inst.id == widget.target.institutionId ? 1 : 0) - (a.inst.id == widget.target.institutionId ? 1 : 0);
        return same != 0 ? same : a.inst.name.compareTo(b.inst.name);
      });
    if (options.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('There is no other programme to copy from yet.', style: _muted),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Text('Which programme are they on now?', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
        for (final o in options)
          ListTile(
            key: Key('copy-from-${o.p.id}'),
            leading: Icon(o.inst.isSchool ? Icons.school_outlined : Icons.business_outlined, color: AppColors.sage600),
            title: Text(o.p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(o.inst.name),
            trailing: _busy && _fromId == o.p.id
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : mpStatusChip(o.p.status),
            onTap: _busy ? null : () => _choose(o.p.id, o.p.name),
          ),
      ],
    );
  }

  Widget _classStep() {
    final base = _base!;
    if (base.groups.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text('Nobody is active on $_fromName, so there is nobody to bring.', style: _muted),
      );
    }
    final total = base.groups.fold<int>(0, (n, g) => n + ((_bring[g.group] ?? true) ? g.count : 0));
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        Text(
          'From $_fromName. Rename a $_classWord to move its $_people up, or untick one that is leaving.',
          style: const TextStyle(fontSize: 14),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('copy-move-up'),
            onPressed: _moveUp,
            icon: const Icon(Icons.trending_up_rounded, size: 18),
            label: Text(widget.target.isSchool ? 'Move every class up a year' : 'Number each department up by one'),
          ),
        ),
        const SizedBox(height: 8),
        for (final g in base.groups)
          Padding(
            key: Key('copy-class-${g.group}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Checkbox(
                  key: Key('copy-bring-${g.group}'),
                  value: _bring[g.group] ?? true,
                  onChanged: (v) => setState(() => _bring[g.group] = v ?? false),
                ),
                Expanded(
                  flex: 4,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g.group, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                      Text('${g.count} ${g.count == 1 ? (widget.target.isSchool ? 'pupil' : 'person') : _people}', style: _muted),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.arrow_forward_rounded, size: 18, color: AppColors.charcoal400),
                ),
                Expanded(
                  flex: 5,
                  child: TextField(
                    key: Key('copy-to-${g.group}'),
                    controller: _to[g.group],
                    enabled: _bring[g.group] ?? true,
                    decoration: InputDecoration(isDense: true, hintText: g.group),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(
          total == 0
              ? 'Nobody is ticked.'
              : '$total ${total == 1 ? (widget.target.isSchool ? 'pupil' : 'person') : _people} to look at next. '
                  'Their parents, QR code, card and photo come with them; their money stays on $_fromName.',
          style: _muted,
        ),
      ],
    );
  }

  Widget _peopleStep() {
    final plan = _plan!;
    final byGroup = <String, List<MpCopyRow>>{};
    for (final r in plan.rows) {
      (byGroup[r.group] ??= []).add(r);
    }
    final groups = byGroup.keys.toList()..sort();
    final here = plan.rows.where((r) => r.isHere).length;
    final maybe = plan.rows.where((r) => r.isMaybe).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Text(
            [
              '${_ticked.length} ticked.',
              if (here > 0) '$here already on ${widget.target.name}.',
              if (maybe > 0) '$maybe ${maybe == 1 ? 'looks' : 'look'} like someone already here: tick only if it is a different person.',
            ].join(' '),
            key: const Key('copy-summary'),
            style: const TextStyle(fontSize: 14),
          ),
        ),
        for (final g in groups) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 2),
            child: Row(
              children: [
                Expanded(child: Text(g, style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.sage700))),
                TextButton(
                  key: Key('copy-all-$g'),
                  onPressed: () => setState(() {
                    final ids = byGroup[g]!.where((r) => r.isNew).map((r) => r.sourceMemberId);
                    final all = ids.every(_ticked.contains);
                    all ? _ticked.removeAll(ids) : _ticked.addAll(ids);
                  }),
                  child: Text(byGroup[g]!.where((r) => r.isNew).every((r) => _ticked.contains(r.sourceMemberId)) ? 'Untick all' : 'Tick all'),
                ),
              ],
            ),
          ),
          for (final r in byGroup[g]!) _PersonRow(row: r, ticked: _ticked.contains(r.sourceMemberId), onTick: (v) => setState(() => v ? _ticked.add(r.sourceMemberId) : _ticked.remove(r.sourceMemberId))),
        ],
      ],
    );
  }
}

class _StepDot extends StatelessWidget {
  const _StepDot({required this.n, required this.label, required this.state});
  final int n;
  final String label;

  /// 1 done, 0 current, -1 still to come.
  final int state;

  @override
  Widget build(BuildContext context) {
    final on = state >= 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(
          radius: 11,
          backgroundColor: state == 1 ? AppColors.sage500 : (on ? AppColors.brand500 : AppColors.charcoal100),
          child: state == 1
              ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
              : Text('$n', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? Colors.white : AppColors.charcoal500)),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: state == 0 ? FontWeight.w700 : FontWeight.w500, color: on ? null : AppColors.charcoal500),
          ),
        ),
      ],
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.row, required this.ticked, required this.onTick});
  final MpCopyRow row;
  final bool ticked;
  final ValueChanged<bool> onTick;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final can = r.isNew || r.isMaybe;
    final moved = r.group != r.fromGroup ? '${r.fromGroup} → ${r.group}' : r.group;
    final note = r.isHere
        ? 'Already on this programme'
        : r.isMaybe
            ? (r.matchName != null ? 'Looks like ${r.matchName} in ${r.matchGroup}' : (r.reasons.isEmpty ? 'May be someone already here' : r.reasons.first))
            : r.kind == 'PROBLEM'
                ? (r.reasons.isEmpty ? 'Cannot be copied' : r.reasons.first)
                : [moved, if (r.guardianPhone != null) r.guardianName?.isNotEmpty == true ? r.guardianName! : r.guardianPhone!, if (r.guardianPhone == null) 'no parent phone'].join(' · ');
    return Material(
      type: MaterialType.transparency,
      child: CheckboxListTile(
        key: Key('copy-person-${r.sourceMemberId}'),
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: r.isHere ? true : ticked,
        onChanged: can ? (v) => onTick(v ?? false) : null,
        title: Text(r.name, style: TextStyle(fontWeight: FontWeight.w600, color: can ? null : AppColors.charcoal500)),
        subtitle: Text(
          note,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: r.isMaybe ? const Color(0xFF9A6B14) : (r.guardianPhone == null && r.isNew ? const Color(0xFF9A6B14) : AppColors.charcoal500)),
        ),
        secondary: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (r.hasPhoto) const Tooltip(message: 'Photo comes too', child: Icon(Icons.photo_camera_outlined, size: 16, color: AppColors.charcoal400)),
            if (r.hasCode) const Padding(padding: EdgeInsets.only(left: 4), child: Tooltip(message: 'QR code comes too', child: Icon(Icons.qr_code_2_rounded, size: 16, color: AppColors.charcoal400))),
          ],
        ),
      ),
    );
  }
}
