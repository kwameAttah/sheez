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
import 'programme_page.dart' show duplicateProgramme;

/// Meal programmes: the schools and companies this store feeds, and each one's
/// programmes. Feature `meal_programmes` (OFF by default); the route wraps this
/// in a `FeatureModuleGate`.
class MealProgrammesPage extends ConsumerWidget {
  const MealProgrammesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    if (!perms.can('meal_programmes.view')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to meal programmes',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final canManage = perms.can('meal_programmes.manage');
    final list = ref.watch(mpInstitutionsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Meal programmes'),
        actions: [
          IconButton(
            key: const Key('mp-check-in-settings'),
            tooltip: 'Meal programme settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.go('/settings/meal-programmes'),
          ),
          if (canManage)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                key: const Key('mp-add-institution'),
                onPressed: () => _editInstitution(context, ref, null),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add'),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: AsyncValueView<List<MpInstitution>>(
              value: list,
              onRetry: () => ref.invalidate(mpInstitutionsProvider),
              isEmpty: (l) => l.isEmpty,
              empty: EmptyState(
                icon: Icons.school_outlined,
                title: 'No schools or companies yet',
                message: 'Add the first school or company you feed, then set up its programme.',
                action: canManage
                    ? FilledButton(
                        onPressed: () => _editInstitution(context, ref, null),
                        child: const Text('Add a school or company'),
                      )
                    : null,
              ),
              data: (items) => ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (_, i) => _InstitutionCard(
                  institution: items[i],
                  canManage: canManage,
                  onEdit: () => _editInstitution(context, ref, items[i]),
                  onAddProgramme: () => _addProgramme(context, ref, items[i]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String mpErrorText(Object e) =>
    e is ApiException ? e.message : 'Something went wrong. Please try again.';

void mpShowError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(mpErrorText(e))));
}

Future<void> _editInstitution(BuildContext context, WidgetRef ref, MpInstitution? existing) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _InstitutionDialog(existing: existing),
  );
  if (saved == true) ref.invalidate(mpInstitutionsProvider);
}

Future<void> _addProgramme(BuildContext context, WidgetRef ref, MpInstitution institution) async {
  final id = await showDialog<String>(
    context: context,
    builder: (_) => _NewProgrammeDialog(institution: institution),
  );
  if (id == null) return;
  ref.invalidate(mpInstitutionsProvider);
  if (context.mounted) context.go('/meal-programmes/$id');
}

class _InstitutionCard extends ConsumerWidget {
  const _InstitutionCard({
    required this.institution,
    required this.canManage,
    required this.onEdit,
    required this.onAddProgramme,
  });
  final MpInstitution institution;
  final bool canManage;
  final VoidCallback onEdit;
  final VoidCallback onAddProgramme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i = institution;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(i.isSchool ? Icons.school_outlined : Icons.business_outlined, color: AppColors.sage600),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(i.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    Text(
                      [i.isSchool ? 'School' : 'Company', if (i.site.isNotEmpty) i.site, if (i.contactName.isNotEmpty) i.contactName]
                          .join(' · '),
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              if (canManage)
                IconButton(
                  tooltip: 'Edit details',
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined),
                ),
            ],
          ),
          const Divider(height: 24),
          if (i.programmes.isEmpty)
            const Text('No programme yet.', style: TextStyle(color: AppColors.charcoal500))
          else
            for (final p in i.programmes)
              InkWell(
                key: Key('mp-programme-${p.id}'),
                onTap: () => context.go('/meal-programmes/${p.id}'),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(p.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                      ),
                      mpStatusChip(p.status),
                      if (canManage)
                        PopupMenuButton<String>(
                          key: Key('mp-programme-menu-${p.id}'),
                          tooltip: 'More',
                          icon: const Icon(Icons.more_vert_rounded, color: AppColors.charcoal500),
                          onSelected: (v) {
                            if (v == 'duplicate') duplicateProgramme(context, ref, p);
                            if (v == 'qr') context.go('/meal-programmes/${p.id}/qr-codes');
                            if (v == 'cards') context.go('/meal-programmes/${p.id}/cards');
                            if (v == 'report') context.go('/meal-reports?programme=${p.id}');
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                            PopupMenuItem(value: 'qr', child: Text('QR cards')),
                            PopupMenuItem(value: 'cards', child: Text('Meal cards')),
                            PopupMenuItem(value: 'report', child: Text('Who ate: meal report')),
                          ],
                        )
                      else ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right_rounded, color: AppColors.charcoal400),
                      ],
                    ],
                  ),
                ),
              ),
          if (canManage) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              key: Key('mp-add-programme-${i.id}'),
              onPressed: onAddProgramme,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add a programme'),
            ),
          ],
        ],
      ),
    );
  }
}

/// A programme's state, in words as well as colour.
Widget mpStatusChip(String status) => switch (status) {
      'ACTIVE' => const StatusChip('Live', tone: StatusTone.success),
      'ENDED' => const StatusChip('Ended'),
      _ => const StatusChip('Setting up', tone: StatusTone.warning),
    };

class _InstitutionDialog extends ConsumerStatefulWidget {
  const _InstitutionDialog({this.existing});
  final MpInstitution? existing;

  @override
  ConsumerState<_InstitutionDialog> createState() => _InstitutionDialogState();
}

class _InstitutionDialogState extends ConsumerState<_InstitutionDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _site = TextEditingController(text: widget.existing?.site ?? '');
  late final _contact = TextEditingController(text: widget.existing?.contactName ?? '');
  late final _phone = TextEditingController(text: widget.existing?.contactPhone ?? '');
  late final _billing = TextEditingController(text: widget.existing?.billingName ?? '');
  late String _type = widget.existing?.type ?? 'SCHOOL';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _site, _contact, _phone, _billing]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Enter the name of the school or company');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(mealProgrammesRepositoryProvider).saveInstitution(widget.existing?.id, {
        'name': _name.text.trim(),
        if (widget.existing == null) 'type': _type,
        'site': _site.text.trim(),
        'contactName': _contact.text.trim(),
        'contactPhone': _phone.text.trim(),
        'billingName': _billing.text.trim(),
      });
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
    final isNew = widget.existing == null;
    return AlertDialog(
      title: Text(isNew ? 'Add a school or company' : 'Edit details'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isNew) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'SCHOOL', label: Text('School'), icon: Icon(Icons.school_outlined)),
                    ButtonSegment(value: 'COMPANY', label: Text('Company'), icon: Icon(Icons.business_outlined)),
                  ],
                  selected: {_type},
                  onSelectionChanged: (s) => setState(() => _type = s.first),
                ),
                const SizedBox(height: 16),
              ],
              TextField(
                key: const Key('mp-institution-name'),
                controller: _name,
                autofocus: isNew,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 12),
              TextField(controller: _site, decoration: const InputDecoration(labelText: 'Location (optional)')),
              const SizedBox(height: 12),
              TextField(controller: _contact, decoration: const InputDecoration(labelText: 'Contact person (optional)')),
              const SizedBox(height: 12),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Contact phone (optional)'),
              ),
              const SizedBox(height: 12),
              TextField(controller: _billing, decoration: const InputDecoration(labelText: 'Who receives the bills (optional)')),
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
          key: const Key('mp-institution-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}

String mpIsoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class _NewProgrammeDialog extends ConsumerStatefulWidget {
  const _NewProgrammeDialog({required this.institution});
  final MpInstitution institution;

  @override
  ConsumerState<_NewProgrammeDialog> createState() => _NewProgrammeDialogState();
}

class _NewProgrammeDialogState extends ConsumerState<_NewProgrammeDialog> {
  final _name = TextEditingController();
  final _price = TextEditingController();
  DateTime _start = DateTime.now();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final price = mpParseMoney(_price.text);
    if (name.isEmpty) {
      setState(() => _error = 'Give the programme a name');
      return;
    }
    if (_price.text.trim().isNotEmpty && price == null) {
      setState(() => _error = 'Enter the price as a number, for example 25');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final p = await ref.read(mealProgrammesRepositoryProvider).createProgramme(widget.institution.id, {
        'name': name,
        'startDate': mpIsoDate(_start),
        'slots': [
          {'name': 'Lunch', if (price != null) 'priceCents': price},
        ],
      });
      if (mounted) Navigator.pop(context, p.id);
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
    final school = widget.institution.isSchool;
    return AlertDialog(
      title: Text('New programme for ${widget.institution.name}'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('mp-programme-name'),
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Programme name',
                hintText: school ? 'Term 1 lunch' : 'Staff lunch',
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_outlined),
              title: const Text('Starts'),
              subtitle: Text(mpIsoDate(_start)),
              trailing: TextButton(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _start,
                    firstDate: DateTime(2024),
                    lastDate: DateTime(2035),
                  );
                  if (d != null) setState(() => _start = d);
                },
                child: const Text('Change'),
              ),
            ),
            TextField(
              key: const Key('mp-programme-price'),
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Price per lunch (GH₵)',
                helperText: 'You can add more meal slots and change prices afterwards.',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              school
                  ? 'Starts as: counted when a child is served, paid by the parent, prepayment allowed. Each rule can be changed afterwards.'
                  : 'Starts as: counted by order, paid by the company. Each rule can be changed afterwards.',
              style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('mp-programme-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Creating…' : 'Create'),
        ),
      ],
    );
  }
}
