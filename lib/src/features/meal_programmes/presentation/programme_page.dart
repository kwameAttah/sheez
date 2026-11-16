import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'check_in_pages.dart';
import 'company_pages.dart';
import 'meal_programmes_page.dart';
import 'member_import_sheet.dart';
import 'programme_copy.dart';

/// One programme: its go-live checklist, its rules and its members.
class ProgrammePage extends ConsumerWidget {
  const ProgrammePage({super.key, required this.programmeId, this.copyFrom});
  final String programmeId;

  /// Set right after Duplicate when people should come across too: the copy
  /// dialog opens on that programme.
  final String? copyFrom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    final canManage = perms.can('meal_programmes.manage');
    final programme = ref.watch(mpProgrammeProvider(programmeId));
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to meal programmes',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/meal-programmes'),
        ),
        title: Text(programme.valueOrNull?.name ?? 'Programme'),
        actions: [
          if (perms.can('meal_programmes.view'))
            IconButton(
              key: const Key('mp-open-report'),
              tooltip: 'Who ate: meal report',
              icon: const Icon(Icons.fact_check_outlined),
              onPressed: () => context.go('/meal-reports?programme=$programmeId'),
            ),
          if (canManage && programme.valueOrNull != null)
            PopupMenuButton<String>(
              key: const Key('mp-programme-more'),
              tooltip: 'More',
              onSelected: (v) async {
                final p = programme.valueOrNull;
                if (p == null) return;
                if (v == 'duplicate') await duplicateProgramme(context, ref, p);
                if (v == 'qr' && context.mounted) context.go('/meal-programmes/${p.id}/qr-codes');
                if (v == 'cards' && context.mounted) context.go('/meal-programmes/${p.id}/cards');
                if (v == 'parents' && context.mounted) context.go('/meal-parents?programme=${p.id}');
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'duplicate', child: ListTile(leading: Icon(Icons.copy_all_outlined), title: Text('Duplicate'), dense: true)),
                PopupMenuItem(value: 'qr', child: ListTile(leading: Icon(Icons.qr_code_2_rounded), title: Text('QR cards'), dense: true)),
                PopupMenuItem(value: 'cards', child: ListTile(leading: Icon(Icons.credit_card_rounded), title: Text('Meal cards'), dense: true)),
                PopupMenuItem(value: 'parents', child: ListTile(leading: Icon(Icons.family_restroom_rounded), title: Text('Parents'), dense: true)),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: !perms.can('meal_programmes.view')
            ? const EmptyState(
                icon: Icons.lock_outline_rounded,
                title: 'You do not have access to meal programmes',
              )
            : AsyncValueView<MpProgramme>(
                value: programme,
                onRetry: () => ref.invalidate(mpProgrammeProvider(programmeId)),
                data: (p) => Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (copyFrom != null && canManage) _CopyOnArrival(programme: p, fromProgrammeId: copyFrom!),
                        _Header(programme: p),
                        const SizedBox(height: 12),
                        if (!p.isLive) ...[
                          _ChecklistCard(programme: p, canManage: canManage),
                          const SizedBox(height: 12),
                        ],
                        _RulesCard(programme: p, canManage: canManage),
                        const SizedBox(height: 12),
                        if (p.countedByOrder || !p.guardianPays) ...[
                          ProgrammeOrdersCard(programme: p, canManage: canManage),
                          const SizedBox(height: 12),
                        ],
                        _MembersCard(programme: p, canManage: canManage),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

void _refresh(WidgetRef ref, String programmeId) {
  ref.invalidate(mpProgrammeProvider(programmeId));
  ref.invalidate(mpMembersProvider(programmeId));
}

/// Duplicate [source] and open the copy. When people should come too, the copy
/// dialog opens there straight away.
Future<void> duplicateProgramme(BuildContext context, WidgetRef ref, MpProgramme source) async {
  final r = await showDialog<({String id, bool people})>(
    context: context,
    builder: (_) => DuplicateProgrammeDialog(source: source),
  );
  if (r == null) return;
  ref.invalidate(mpInstitutionsProvider);
  if (context.mounted) context.go('/meal-programmes/${r.id}${r.people ? '?copyFrom=${source.id}' : ''}');
}

/// Say what a copy brought, in one line.
void showCopyResult(BuildContext context, MpCopyResult r, {required bool school}) {
  final who = school ? (r.created == 1 ? 'pupil' : 'pupils') : (r.created == 1 ? 'person' : 'people');
  final parts = [
    'Copied ${r.created} $who.',
    if (r.alreadyHere > 0) '${r.alreadyHere} already here.',
    if (r.skipped > 0) '${r.skipped} left out.',
  ];
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(parts.join(' '))));
}

/// Opens the copy dialog once, on arrival from Duplicate, then drops the
/// `copyFrom` from the address so a refresh does not open it again.
class _CopyOnArrival extends ConsumerStatefulWidget {
  const _CopyOnArrival({required this.programme, required this.fromProgrammeId});
  final MpProgramme programme;
  final String fromProgrammeId;
  @override
  ConsumerState<_CopyOnArrival> createState() => _CopyOnArrivalState();
}

class _CopyOnArrivalState extends ConsumerState<_CopyOnArrival> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final p = widget.programme;
      final r = await showCopyMembers(context, p, fromProgrammeId: widget.fromProgrammeId);
      if (!mounted) return;
      if (r != null) {
        _refresh(ref, p.id);
        showCopyResult(context, r, school: p.isSchool);
      }
      context.go('/meal-programmes/${p.id}');
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// The "Meals and rules" editor, for the serving list's "Change serving days"
/// (a day it does not serve can be added without leaving the queue). True when
/// saved; the caller refreshes what it shows.
Future<bool> showMealRulesDialog(BuildContext context, MpProgramme programme) async =>
    await showDialog<bool>(context: context, builder: (_) => _RulesDialog(programme: programme)) == true;

class _Header extends StatelessWidget {
  const _Header({required this.programme});
  final MpProgramme programme;

  @override
  Widget build(BuildContext context) {
    final p = programme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(p.institutionName, style: const TextStyle(fontSize: 14, color: AppColors.charcoal500)),
              Text(p.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              if (p.isLive && p.signedOffBy != null)
                Text('Signed off by ${p.signedOffBy}', style: const TextStyle(fontSize: 13, color: AppColors.charcoal500)),
              if (p.copiedFromName != null)
                Text('Made from ${p.copiedFromName}', style: const TextStyle(fontSize: 13, color: AppColors.charcoal500)),
            ],
          ),
        ),
        if (p.isLive) ...[
          FilledButton.icon(
            key: const Key('mp-open-serving'),
            onPressed: () => context.go('/meal-serving/${p.id}'),
            icon: const Icon(Icons.restaurant_outlined, size: 18),
            label: const Text('Serve'),
          ),
          const SizedBox(width: 8),
        ],
        mpStatusChip(p.status),
      ],
    );
  }
}

class _ChecklistCard extends ConsumerStatefulWidget {
  const _ChecklistCard({required this.programme, required this.canManage});
  final MpProgramme programme;
  final bool canManage;

  @override
  ConsumerState<_ChecklistCard> createState() => _ChecklistCardState();
}

class _ChecklistCardState extends ConsumerState<_ChecklistCard> {
  bool _busy = false;

  Future<void> _goLive() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Go live?'),
        content: Text(
          'This signs off ${widget.programme.name} as ready, in your name. '
          'Its members, prices and rules can still be changed afterwards.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Go live')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await ref.read(mealProgrammesRepositoryProvider).activate(widget.programme.id);
      _refresh(ref, widget.programme.id);
      ref.invalidate(mpInstitutionsProvider);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.programme;
    if (p.status == 'ENDED') return const SizedBox.shrink();
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Before going live', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final item in p.checklist)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    item.done ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    size: 20,
                    color: item.done ? AppColors.success : AppColors.charcoal400,
                    semanticLabel: item.done ? 'Done' : 'Not done',
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      item.detail.isEmpty ? item.label : '${item.label} (${item.detail})',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                ],
              ),
            ),
          if (widget.canManage) ...[
            const SizedBox(height: 10),
            FilledButton(
              key: const Key('mp-go-live'),
              onPressed: p.ready && !_busy ? _goLive : null,
              child: Text(_busy ? 'Going live…' : 'Go live'),
            ),
            if (!p.ready)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Finish the steps above first.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String mpCountBasisLabel(String v) => v == 'ORDER' ? 'When it is ordered' : 'When it is served (check-in)';
String mpChargeLabel(String v) => switch (v) {
      'ORDERED_AT_CUTOFF' => 'Every meal ordered at the cut-off',
      'GUARANTEED_MINIMUM' => 'A guaranteed minimum',
      _ => 'Only meals actually collected',
    };
String mpPayerLabel(String v, {required bool school}) =>
    v == 'INSTITUTION' ? (school ? 'The school' : 'The company') : 'Each parent or guardian';
String mpIntervalLabel(String v) => switch (v) { 'WEEK' => 'Weekly', 'MONTH' => 'Monthly', _ => 'Each term' };

class _RulesCard extends ConsumerWidget {
  const _RulesCard({required this.programme, required this.canManage});
  final MpProgramme programme;
  final bool canManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = programme;
    final days = p.weekdays.map((d) => _dayNames[(d - 1).clamp(0, 6)]).join(', ');
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Meals and rules', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              if (canManage)
                TextButton.icon(
                  key: const Key('mp-edit-rules'),
                  onPressed: () async {
                    final saved = await showDialog<bool>(
                      context: context,
                      builder: (_) => _RulesDialog(programme: p),
                    );
                    if (saved == true) _refresh(ref, p.id);
                  },
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final s in p.slots)
            _Line(s.name, s.shownPriceCents == null ? 'No price yet' : mpMoney(s.shownPriceCents!)),
          if (p.slots.isEmpty) const _Line('Meal slots', 'None yet'),
          const Divider(height: 20),
          _Line('Starts', p.endDate == null ? p.startDate : '${p.startDate} to ${p.endDate}'),
          _Line('Serving days', days.isEmpty ? 'None' : days),
          _Line('A meal is counted', mpCountBasisLabel(p.countBasis)),
          _Line('What is charged', mpChargeLabel(p.chargeTrigger)),
          _Line('Who pays', mpPayerLabel(p.payer, school: p.isSchool)),
          _Line('Billed', mpIntervalLabel(p.billingInterval)),
          _Line('Paying in advance', p.allowAdvance ? 'Allowed' : 'Not allowed'),
          _Line('Serving on credit', p.allowArrears ? 'Allowed' : 'Not allowed'),
          if (p.countBasis == 'ORDER') _Line('Order cut-off', mpCutoffText(p)),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(label, style: const TextStyle(fontSize: 14, color: AppColors.charcoal600)),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 5,
            child: Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _SlotDraft {
  _SlotDraft({this.id, String name = '', String price = ''})
      : name = TextEditingController(text: name),
        price = TextEditingController(text: price);
  final String? id;
  final TextEditingController name;
  final TextEditingController price;
}

class _RulesDialog extends ConsumerStatefulWidget {
  const _RulesDialog({required this.programme});
  final MpProgramme programme;

  @override
  ConsumerState<_RulesDialog> createState() => _RulesDialogState();
}

class _RulesDialogState extends ConsumerState<_RulesDialog> {
  late final List<_SlotDraft> _slots = [
    for (final s in widget.programme.slots)
      _SlotDraft(
        id: s.id,
        name: s.name,
        price: s.shownPriceCents == null ? '' : (s.shownPriceCents! / 100).toStringAsFixed(2),
      ),
  ];
  late final Set<int> _days = widget.programme.weekdays.toSet();
  late String _count = widget.programme.countBasis;
  late String _charge = widget.programme.chargeTrigger;
  late String _payer = widget.programme.payer;
  late String _interval = widget.programme.billingInterval;
  late bool _advance = widget.programme.allowAdvance;
  late bool _arrears = widget.programme.allowArrears;
  late final _cutoff = TextEditingController(text: widget.programme.cutoffTime ?? '');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final s in _slots) {
      s.name.dispose();
      s.price.dispose();
    }
    _cutoff.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final slots = <Map<String, dynamic>>[];
    for (final s in _slots) {
      final name = s.name.text.trim();
      if (name.isEmpty) continue;
      final price = mpParseMoney(s.price.text);
      if (s.price.text.trim().isNotEmpty && price == null) {
        setState(() => _error = 'The price for "$name" is not a number');
        return;
      }
      slots.add({if (s.id != null) 'id': s.id, 'name': name, if (price != null) 'priceCents': price});
    }
    if (_days.isEmpty) {
      setState(() => _error = 'Choose at least one serving day');
      return;
    }
    final cutoff = _cutoff.text.trim();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(mealProgrammesRepositoryProvider).updateProgramme(widget.programme.id, {
        'slots': slots,
        'weekdays': _days.toList()..sort(),
        'countBasis': _count,
        'chargeTrigger': _charge,
        'payer': _payer,
        'billingInterval': _interval,
        'allowAdvance': _advance,
        'allowArrears': _arrears,
        'cutoffTime': cutoff.isEmpty ? null : cutoff,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e is ApiException ? e.message : 'Could not save. Please try again.';
        });
      }
    }
  }

  Widget _choice<T>(String label, T value, Map<T, String> options, ValueChanged<T> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DropdownButtonFormField<T>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final e in options.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final school = widget.programme.isSchool;
    return AlertDialog(
      title: const Text('Meals and rules'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Meal slots', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text(
                'A changed price starts today on a live programme. Earlier prices are kept.',
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              for (var i = 0; i < _slots.length; i++)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _slots[i].name,
                          decoration: const InputDecoration(labelText: 'Meal', isDense: true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: _slots[i].price,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Price GH₵', isDense: true),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove this meal',
                        onPressed: () => setState(() => _slots.removeAt(i)),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
              TextButton.icon(
                onPressed: _slots.length >= 6 ? null : () => setState(() => _slots.add(_SlotDraft())),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add a meal slot'),
              ),
              const SizedBox(height: 8),
              const Text('Serving days', style: TextStyle(fontWeight: FontWeight.w700)),
              Wrap(
                spacing: 6,
                children: [
                  for (var d = 1; d <= 7; d++)
                    FilterChip(
                      label: Text(_dayNames[d - 1]),
                      selected: _days.contains(d),
                      onSelected: (on) => setState(() => on ? _days.add(d) : _days.remove(d)),
                    ),
                ],
              ),
              _choice('A meal is counted', _count, {
                'CHECK_IN': mpCountBasisLabel('CHECK_IN'),
                'ORDER': mpCountBasisLabel('ORDER'),
              }, (v) => setState(() => _count = v)),
              _choice('What is charged', _charge, {
                'COLLECTED': mpChargeLabel('COLLECTED'),
                'ORDERED_AT_CUTOFF': mpChargeLabel('ORDERED_AT_CUTOFF'),
                'GUARANTEED_MINIMUM': mpChargeLabel('GUARANTEED_MINIMUM'),
              }, (v) => setState(() => _charge = v)),
              _choice('Who pays', _payer, {
                'GUARDIAN': mpPayerLabel('GUARDIAN', school: school),
                'INSTITUTION': mpPayerLabel('INSTITUTION', school: school),
              }, (v) => setState(() => _payer = v)),
              _choice('Billed', _interval, {
                'WEEK': 'Weekly',
                'MONTH': 'Monthly',
                'TERM': 'Each term',
              }, (v) => setState(() => _interval = v)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Paying in advance'),
                value: _advance,
                onChanged: (v) => setState(() => _advance = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Serving on credit'),
                subtitle: const Text('A member with no money can still be served and owes for it.'),
                value: _arrears,
                onChanged: (v) => setState(() => _arrears = v),
              ),
              if (_count == 'ORDER')
                TextField(
                  controller: _cutoff,
                  decoration: const InputDecoration(labelText: 'Order cut-off time', hintText: '09:30'),
                ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('mp-rules-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}

// ── Members ─────────────────────────────────────────────────────────────────

class _MembersCard extends ConsumerStatefulWidget {
  const _MembersCard({required this.programme, required this.canManage});
  final MpProgramme programme;
  final bool canManage;

  @override
  ConsumerState<_MembersCard> createState() => _MembersCardState();
}

class _MembersCardState extends ConsumerState<_MembersCard> {
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  String get _id => widget.programme.id;

  Future<void> _edit(MpMember? member) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => MemberDialog(programme: widget.programme, member: member),
    );
    if (saved == true) _refresh(ref, _id);
  }

  Future<void> _copyFrom() async {
    final r = await showCopyMembers(context, widget.programme);
    if (r == null || !mounted) return;
    _refresh(ref, _id);
    showCopyResult(context, r, school: widget.programme.isSchool);
  }

  Future<void> _upload() async {
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MemberImportDialog(programme: widget.programme),
    );
    if (done == true) _refresh(ref, _id);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.programme;
    final filter = ref.watch(mpMemberFilterProvider(_id));
    final members = ref.watch(mpMembersProvider(_id));
    final data = members.valueOrNull;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                data == null ? 'Members' : 'Members (${data.active} active)',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              if (widget.canManage) ...[
                OutlinedButton.icon(
                  key: const Key('mp-upload-list'),
                  onPressed: _upload,
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Upload a list'),
                ),
                OutlinedButton.icon(
                  key: const Key('mp-copy-members'),
                  onPressed: _copyFrom,
                  icon: const Icon(Icons.history_rounded, size: 18),
                  label: const Text('Copy from another programme'),
                ),
                OutlinedButton.icon(
                  key: const Key('mp-add-member'),
                  onPressed: () => _edit(null),
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                  label: const Text('Add one'),
                ),
                OutlinedButton.icon(
                  key: const Key('mp-qr-codes'),
                  onPressed: () => context.go('/meal-programmes/${p.id}/qr-codes'),
                  icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: const Text('QR cards'),
                ),
                OutlinedButton.icon(
                  key: const Key('mp-meal-cards'),
                  onPressed: () => context.go('/meal-programmes/${p.id}/cards'),
                  icon: const Icon(Icons.credit_card_rounded, size: 18),
                  label: const Text('Meal cards'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('mp-member-search'),
            decoration: const InputDecoration(
              hintText: 'Search name, number or parent phone',
              prefixIcon: Icon(Icons.search_rounded),
              isDense: true,
            ),
            onChanged: (v) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 300), () {
                ref.read(mpMemberFilterProvider(_id).notifier).state = filter.copyWith(search: v.trim());
              });
            },
          ),
          if (data != null && data.groups.isNotEmpty) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final g in [null, ...data.groups])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(g ?? 'All'),
                        selected: filter.group == g,
                        onSelected: (_) => ref.read(mpMemberFilterProvider(_id).notifier).state =
                            filter.copyWith(group: () => g),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (data != null && data.inactive > 0)
            // A ListTile paints its ink on the nearest Material; the card is a
            // plain decorated box, so give it one of its own.
            Material(
              type: MaterialType.transparency,
              child: CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text('Show the ${data.inactive} who left'),
                value: filter.showInactive,
                onChanged: (v) => ref.read(mpMemberFilterProvider(_id).notifier).state =
                    filter.copyWith(showInactive: v ?? false),
              ),
            ),
          const SizedBox(height: 4),
          AsyncValueView<MpMemberList>(
            value: members,
            onRetry: () => ref.invalidate(mpMembersProvider(_id)),
            isEmpty: (l) => l.items.isEmpty,
            empty: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                filter.search.isNotEmpty || filter.group != null
                    ? 'Nobody matches.'
                    : 'Nobody yet. Upload the ${p.isSchool ? 'school' : 'company'}\'s list, or add people one at a time.',
                style: const TextStyle(color: AppColors.charcoal500),
              ),
            ),
            data: (l) => Column(
              children: [
                for (final m in l.items)
                  _MemberRow(
                    member: m,
                    showGuardian: p.guardianPays,
                    onTap: widget.canManage ? () => _edit(m) : null,
                    onCheckIn: widget.canManage && m.isActive
                        ? () => showDialog<void>(context: context, builder: (_) => MemberCheckInDialog(member: m))
                        : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({required this.member, required this.showGuardian, this.onTap, this.onCheckIn});
  final MpMember member;
  final bool showGuardian;
  final VoidCallback? onTap;

  /// Their card, photo and terminal number.
  final VoidCallback? onCheckIn;

  @override
  Widget build(BuildContext context) {
    final m = member;
    final g = m.primaryGuardian;
    final second = [
      m.group,
      if (m.externalId != null && m.externalId!.isNotEmpty) m.externalId!,
      if (showGuardian) g == null ? 'No parent phone' : (g.name.isEmpty ? g.phone : '${g.name} ${g.phone}'),
    ].join(' · ');
    return InkWell(
      key: Key('mp-member-${m.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    m.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: m.isActive ? AppColors.charcoal900 : AppColors.charcoal500,
                    ),
                  ),
                  Text(second, style: const TextStyle(fontSize: 13, color: AppColors.charcoal500)),
                ],
              ),
            ),
            if (onCheckIn != null)
              IconButton(
                key: Key('mp-member-checkin-${m.id}'),
                tooltip: 'Card, photo and check-in',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.badge_outlined, size: 20),
                onPressed: onCheckIn,
              ),
            if (!m.isActive) const StatusChip('Left'),
            if (showGuardian && g == null && m.isActive)
              const StatusChip('No phone', tone: StatusTone.warning),
          ],
        ),
      ),
    );
  }
}

/// Add or edit one member: name, class, number and parents. Used by the
/// programme's member list and by the Parents page, so links change in one place.
class MemberDialog extends ConsumerStatefulWidget {
  const MemberDialog({super.key, required this.programme, this.member});
  final MpProgramme programme;
  final MpMember? member;

  @override
  ConsumerState<MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends ConsumerState<MemberDialog> {
  MpMember? get _m => widget.member;
  late final _name = TextEditingController(text: _m?.name ?? '');
  late final _group = TextEditingController(text: _m?.group ?? '');
  late final _number = TextEditingController(text: _m?.externalId ?? '');
  late final _gName = TextEditingController(text: _m?.primaryGuardian?.name ?? '');
  late final _gPhone = TextEditingController(text: _m?.primaryGuardian?.phone ?? '');
  late final _second = TextEditingController(
    text: _m == null ? '' : _m!.guardians.where((g) => !g.primary).map((g) => g.phone).firstOrNull ?? '',
  );
  bool _saving = false;
  String? _error;

  /// Parents beyond the two the dialog shows (an upload can add up to four).
  List<MpGuardian> get _extraGuardians =>
      _m == null ? const [] : _m!.guardians.where((g) => !g.primary).skip(1).toList();

  /// Set when the server says this may be someone already on the list.
  String? _maybeDuplicate;

  @override
  void dispose() {
    for (final c in [_name, _group, _number, _gName, _gPhone, _second]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save({bool confirmNotDuplicate = false}) async {
    final repo = ref.read(mealProgrammesRepositoryProvider);
    final name = _name.text.trim();
    final group = _group.text.trim();
    if (name.isEmpty || group.isEmpty) {
      setState(() => _error = 'Enter the name and the ${widget.programme.groupLabel.toLowerCase()}');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _maybeDuplicate = null;
    });
    try {
      if (_m == null) {
        await repo.addMember(widget.programme.id, {
          'name': name,
          'group': group,
          if (_number.text.trim().isNotEmpty) 'externalId': _number.text.trim(),
          if (_gName.text.trim().isNotEmpty) 'guardianName': _gName.text.trim(),
          if (_gPhone.text.trim().isNotEmpty) 'guardianPhone': _gPhone.text.trim(),
          if (_second.text.trim().isNotEmpty) 'secondPhone': _second.text.trim(),
          if (confirmNotDuplicate) 'confirmNotDuplicate': true,
        });
      } else {
        final second = _second.text.trim();
        final wasSecond = _m!.guardians.where((g) => !g.primary).firstOrNull;
        await repo.updateMember(_m!.id, {
          'name': name,
          'group': group,
          'externalId': _number.text.trim().isEmpty ? null : _number.text.trim(),
          'guardians': [
            if (_gPhone.text.trim().isNotEmpty)
              {'name': _gName.text.trim(), 'phone': _gPhone.text.trim(), 'primary': true},
            // The second parent keeps their name while their number is unchanged.
            if (second.isNotEmpty)
              {
                'phone': second,
                if (wasSecond != null && _samePhone(wasSecond.phone, second) && wasSecond.name.isNotEmpty)
                  'name': wasSecond.name,
              },
            // The dialog shows two numbers; a third or fourth from an upload stays as it was.
            for (final g in _extraGuardians) {'name': g.name, 'phone': g.phone},
          ],
        });
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (e is ApiException && e.code == 'MEMBER_POSSIBLE_DUPLICATE') {
          _maybeDuplicate = e.message;
        } else {
          _error = mpErrorText(e);
        }
      });
    }
  }

  Future<void> _setActive(bool active) async {
    String reason = '';
    if (!active) {
      final c = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Mark ${_m!.name} as left?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Their record and history are kept. They can be brought back at any time.'),
              const SizedBox(height: 12),
              TextField(controller: c, decoration: const InputDecoration(labelText: 'Reason (optional)')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Mark as left')),
          ],
        ),
      );
      // The controller is not disposed here: the dialog is still animating out.
      reason = c.text.trim();
      if (ok != true) return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(mealProgrammesRepositoryProvider).setMemberStatus(_m!.id, active: active, reason: reason);
      if (mounted) Navigator.pop(context, true);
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
    final p = widget.programme;
    final isNew = _m == null;
    return AlertDialog(
      title: Text(isNew ? 'Add a member' : 'Edit member'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('mp-member-name'),
                controller: _name,
                autofocus: isNew,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Full name'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('mp-member-group'),
                controller: _group,
                decoration: InputDecoration(labelText: p.groupLabel),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _number,
                decoration: InputDecoration(
                  labelText: p.isSchool ? 'Student number (optional)' : 'Staff number (optional)',
                ),
              ),
              if (p.guardianPays) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _gName,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Parent or guardian name'),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('mp-member-phone'),
                  controller: _gPhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Parent or guardian phone',
                    helperText: 'Their WhatsApp number. It links their messages to this child.',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _second,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Second phone (optional)'),
                ),
                if (_extraGuardians.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Also linked, kept as they are: '
                    '${_extraGuardians.map((g) => g.name.isEmpty ? g.phone : '${g.name} ${g.phone}').join(', ')}',
                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                ],
              ],
              if (_maybeDuplicate != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFBF1DD),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('$_maybeDuplicate.', style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      const Text('If this is a different person, add them anyway.'),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        key: const Key('mp-member-add-anyway'),
                        onPressed: _saving ? null : () => _save(confirmNotDuplicate: true),
                        child: const Text('Add as a different person'),
                      ),
                    ],
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ],
              if (!isNew && p.guardianPays) _MemberBalance(memberId: _m!.id),
              if (!isNew) ...[
                const SizedBox(height: 16),
                TextButton.icon(
                  key: const Key('mp-member-status'),
                  onPressed: _saving ? null : () => _setActive(!_m!.isActive),
                  icon: Icon(_m!.isActive ? Icons.logout_rounded : Icons.undo_rounded, size: 18),
                  label: Text(_m!.isActive ? 'Mark as left' : 'Bring back'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('mp-member-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}

/// A member's money: what they have paid ahead and what they owe, with the way
/// to record what they brought in on day one.
class _MemberBalance extends ConsumerWidget {
  const _MemberBalance({required this.memberId});
  final String memberId;

  Future<void> _opening(BuildContext context, WidgetRef ref) async {
    final advance = TextEditingController();
    final owed = TextEditingController();
    final reason = TextEditingController();
    String? error;
    final body = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, setState) => AlertDialog(
          title: const Text('Opening balance'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'What this member brings in from before the system: money already paid, or meals already owed. '
                  'It can be recorded once. Later payments are recorded as payments.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('mp-opening-advance'),
                  controller: advance,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Already paid (GH₵)'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: owed,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Already owed (GH₵)'),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('mp-opening-reason'),
                  controller: reason,
                  decoration: const InputDecoration(labelText: 'Where this comes from (required)'),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!, style: const TextStyle(color: AppColors.danger)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              key: const Key('mp-opening-save'),
              onPressed: () {
                final a = advance.text.trim().isEmpty ? 0 : mpParseMoney(advance.text);
                final o = owed.text.trim().isEmpty ? 0 : mpParseMoney(owed.text);
                if (a == null || o == null) {
                  setState(() => error = 'Enter amounts as numbers');
                } else if (a == 0 && o == 0) {
                  setState(() => error = 'Enter an amount');
                } else if (reason.text.trim().length < 3) {
                  setState(() => error = 'Say where this comes from');
                } else {
                  Navigator.pop(dialogContext, {'advanceCents': a, 'arrearsCents': o, 'reason': reason.text.trim()});
                }
              },
              child: const Text('Record'),
            ),
          ],
        ),
      ),
    );
    // Controllers are not disposed here: the dialog is still animating out.
    if (body == null) return;
    try {
      await ref.read(mealProgrammesRepositoryProvider).setOpeningBalance(memberId, body);
      ref.invalidate(mpMemberStatementProvider(memberId));
    } catch (e) {
      if (context.mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(mpMemberStatementProvider(memberId));
    final canManage = ref.watch(permissionsProvider).can('meal_programmes.manage');
    final data = st.valueOrNull;
    if (data == null) return const SizedBox.shrink();
    return Container(
      key: const Key('mp-member-balance'),
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppColors.cream100, borderRadius: BorderRadius.circular(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Paid ahead: ${mpMoney(data.advanceCents)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('Owes: ${mpMoney(data.arrearsCents)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          if (data.lastServedDate != null)
            Text('Last meal: ${data.lastServedDate}', style: const TextStyle(fontSize: 13, color: AppColors.charcoal600)),
          if (canManage && !data.hasOpeningBalance)
            TextButton(
              key: const Key('mp-opening-balance'),
              onPressed: () => _opening(context, ref),
              child: const Text('Record an opening balance'),
            ),
        ],
      ),
    );
  }
}

/// Two ways of writing one Ghana number ("024 111 2222", "+233241112222").
bool _samePhone(String a, String b) {
  String tail(String s) {
    final d = s.replaceAll(RegExp(r'\D'), '');
    return d.length > 9 ? d.substring(d.length - 9) : d;
  }

  return tail(a).isNotEmpty && tail(a) == tail(b);
}
