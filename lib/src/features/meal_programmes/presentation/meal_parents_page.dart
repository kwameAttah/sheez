import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../roles/data/roles_repository.dart';
import '../../whatsapp_inbox/data/whatsapp_inbox_repository.dart';
import '../data/meal_parents.dart';
import '../data/meal_payments.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_programmes_page.dart';
import 'programme_page.dart';

/// Every parent, one per phone number, and the children linked to them; and,
/// on the same page, every child with whether their face is enrolled with the
/// scanner app and when they last had a meal.
///
/// Read-only: a link is changed on the child's own record (the member dialog,
/// opened from here), so there is one place links change. Siblings sit under
/// one parent; a child with two parents sits under both.

const _muted = TextStyle(fontSize: 13, color: AppColors.charcoal500);
const _amber = Color(0xFF9A6B14);
const _amberBg = Color(0xFFFBF1DD);
const _wide = 960.0;

class MealParentsPage extends ConsumerStatefulWidget {
  const MealParentsPage({super.key, this.programmeId});

  /// Open filtered to this programme (from a programme's menu).
  final String? programmeId;

  @override
  ConsumerState<MealParentsPage> createState() => _MealParentsPageState();
}

class _MealParentsPageState extends ConsumerState<MealParentsPage> {
  late ParentsQuery _q = ParentsQuery(programmeId: widget.programmeId);
  final _search = TextEditingController();
  String? _selected;
  bool _gaps = false;

  /// The Children view is showing instead of the parents list.
  bool _childrenView = false;
  ChildrenShow _childShow = ChildrenShow.current;
  String? _selectedChild;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _setQuery(ParentsQuery q) => setState(() => _q = q);

  Future<void> _editChild(String programmeId, MpMember member) async {
    try {
      final programme = await ref.read(mealProgrammesRepositoryProvider).programme(programmeId);
      if (!mounted) return;
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) => MemberDialog(programme: programme, member: member),
      );
      if (saved == true) ref.invalidate(mealParentsProvider);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    if (!perms.can('meal_programmes.view')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to parents',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final data = ref.watch(mealParentsProvider);
    final view = data.valueOrNull;
    final wide = MediaQuery.sizeOf(context).width >= _wide;
    final parents = view == null ? const <ParentEntry>[] : filterParents(view.parents, _q);
    final selected = view?.parents.where((p) => p.guardianId == _selected).firstOrNull;
    final selectedChild = view?.children.where((c) => c.id == _selectedChild).firstOrNull;
    final showDetailOnly = !wide && (_childrenView ? selectedChild != null : selected != null);

    return PopScope(
      // On a phone the detail replaces the list; Back goes back to the list.
      canPop: !showDetailOnly && !(!wide && _gaps),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (showDetailOnly) {
            _selected = null;
            _selectedChild = null;
          } else {
            _gaps = false;
          }
        });
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Parents'),
          actions: [
            IconButton(
              key: const Key('parents-refresh'),
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => ref.invalidate(mealParentsProvider),
            ),
          ],
        ),
        body: SafeArea(
          child: view == null
              ? (data.hasError
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(mpErrorText(data.error!), textAlign: TextAlign.center),
                            TextButton(onPressed: () => ref.invalidate(mealParentsProvider), child: const Text('Try again')),
                          ],
                        ),
                      ),
                    )
                  : const Center(child: CircularProgressIndicator()))
              : view.parents.isEmpty && view.noParent.isEmpty && view.children.isEmpty
                  ? const EmptyState(
                      icon: Icons.family_restroom_outlined,
                      title: 'No parents yet',
                      message: 'Parents appear here once children are added to a programme with a parent\'s phone number.',
                    )
                  : Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1240),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(width: 430, child: _childrenView ? _childrenPane(view) : _listPane(view, parents)),
                                  const VerticalDivider(width: 1),
                                  Expanded(
                                    child: _childrenView ? _childDetailPane(view, selectedChild, wide: true) : _detailPane(selected, wide: true),
                                  ),
                                ],
                              )
                            : showDetailOnly
                                ? (_childrenView ? _childDetailPane(view, selectedChild, wide: false) : _detailPane(selected, wide: false))
                                : (_childrenView ? _childrenPane(view) : _listPane(view, parents)),
                      ),
                    ),
        ),
      ),
    );
  }

  // ── The list ──────────────────────────────────────────────────────────────

  Widget _listPane(ParentsView view, List<ParentEntry> parents) {
    final gaps = view.noParent
        .where((c) => _q.programmeId == null || c.programmeId == _q.programmeId)
        .where((c) => _q.group == null || c.group.toLowerCase() == _q.group!.toLowerCase())
        .toList();
    if (_gaps) return _gapsList(gaps);
    final counts = parentsShowCounts(view.parents, _q.copyWith(search: ''));
    final sum = parentsSummary(parents, _q);
    return ListView.builder(
      key: const Key('parents-list'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      itemCount: parents.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _viewSwitch(view),
              const SizedBox(height: 12),
              _controls(view, counts),
              const SizedBox(height: 12),
              _Summary(sum: sum),
              if (gaps.isNotEmpty) ...[
                const SizedBox(height: 12),
                _GapBanner(count: gaps.length, onOpen: () => setState(() => _gaps = true)),
              ],
              const SizedBox(height: 8),
              if (parents.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Text(
                    _q.search.trim().isNotEmpty ? 'Nobody matches "${_q.search.trim()}".' : 'No parents to show here.',
                    textAlign: TextAlign.center,
                    style: _muted,
                  ),
                ),
            ],
          );
        }
        final p = parents[i - 1];
        return _ParentTile(
          parent: p,
          scope: parentChildrenInScope(p, _q),
          selected: p.guardianId == _selected,
          onTap: () => setState(() => _selected = p.guardianId),
        );
      },
    );
  }

  /// Parents or Children: two ways to read the same people.
  Widget _viewSwitch(ParentsView view) => SizedBox(
        width: double.infinity,
        child: SegmentedButton<bool>(
          key: const Key('parents-view'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: false, icon: const Icon(Icons.family_restroom_outlined, size: 18), label: Text('Parents ${view.parents.length}')),
            ButtonSegment(value: true, icon: const Icon(Icons.face_outlined, size: 18), label: Text('Children ${view.children.where((c) => c.isActive).length}')),
          ],
          selected: {_childrenView},
          onSelectionChanged: (s) => setState(() {
            _childrenView = s.single;
            _gaps = false;
          }),
        ),
      );

  // ── The Children view ─────────────────────────────────────────────────────

  Widget _childrenPane(ParentsView view) {
    final counts = childrenShowCounts(view.children, _q);
    final children = filterChildren(view.children, _q, _childShow);
    final inScope = filterChildren(view.children, _q.copyWith(search: ''), ChildrenShow.current);
    final enrolled = inScope.where((c) => c.faceEnrolled).length;
    return ListView.builder(
      key: const Key('children-list'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      itemCount: children.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _viewSwitch(view),
              const SizedBox(height: 12),
              _controls(
                view,
                const {},
                hint: 'Search a child, class or parent',
                chips: [
                  for (final s in ChildrenShow.values)
                    if (s == ChildrenShow.current || s == ChildrenShow.all || (counts[s] ?? 0) > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: Key('children-show-${s.name}'),
                          label: Text('${s.label} ${counts[s] ?? 0}'),
                          selected: _childShow == s,
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _childShow = s),
                        ),
                      ),
                ],
              ),
              const SizedBox(height: 12),
              _EnrolmentSummary(total: inScope.length, enrolled: enrolled),
              const SizedBox(height: 8),
              if (children.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      _q.search.trim().isNotEmpty ? 'Nobody matches "${_q.search.trim()}".' : 'No children to show here.',
                      textAlign: TextAlign.center,
                      style: _muted,
                    ),
                  ),
                ),
            ],
          );
        }
        final c = children[i - 1];
        return _ChildTile(
          child: c,
          selected: c.id == _selectedChild,
          onTap: () => setState(() => _selectedChild = c.id),
        );
      },
    );
  }

  Widget _childDetailPane(ParentsView view, ParentChild? c, {required bool wide}) {
    if (c == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.face_outlined, size: 40, color: AppColors.sage300),
              SizedBox(height: 10),
              Text('Choose a child to see their enrolment and meals', style: _muted),
            ],
          ),
        ),
      );
    }
    final canManage = ref.watch(permissionsProvider).can('meal_programmes.manage');
    return _ChildDetail(
      key: Key('children-detail-${c.id}'),
      child: c,
      onBack: wide ? null : () => setState(() => _selectedChild = null),
      onEdit: canManage ? () => _editChild(c.programmeId, c.toMember()) : null,
      onOpenParent: (g) {
        final digits = g.phone.replaceAll(RegExp(r'\D'), '');
        final parent = view.parents.where((p) => p.guardianId == digits).firstOrNull;
        if (parent == null) return;
        setState(() {
          _childrenView = false;
          _selected = parent.guardianId;
        });
      },
    );
  }

  Widget _controls(ParentsView view, Map<ParentsShow, int> counts, {String hint = 'Search a parent, phone or child', List<Widget>? chips}) {
    final programmes = view.programmes
        .where((p) => p.status != 'DRAFT' || view.children.any((c) => c.programmeId == p.id))
        .toList();
    final current = programmes.where((p) => p.id == _q.programmeId).firstOrNull;
    final groups = parentsGroups(view, _q.programmeId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const Key('parents-search'),
          controller: _search,
          onChanged: (v) => _setQuery(_q.copyWith(search: v)),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            hintText: hint,
            suffixIcon: _q.search.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () {
                      _search.clear();
                      _setQuery(_q.copyWith(search: ''));
                    },
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Picker(
              key: const Key('parents-programme'),
              label: current == null ? 'All programmes' : current.name,
              items: [
                (value: null, label: 'All programmes'),
                for (final p in programmes)
                  (value: p.id, label: p.institutionName.isEmpty ? p.name : '${p.institutionName} · ${p.name}'),
              ],
              onSelected: (id) => _setQuery(_q.copyWith(programmeId: () => id, group: () => null)),
            ),
            if (groups.isNotEmpty)
              _Picker(
                key: const Key('parents-group'),
                label: _q.group ?? 'Every class',
                items: [
                  (value: null, label: 'Every class'),
                  for (final g in groups) (value: g, label: g),
                ],
                onSelected: (g) => _setQuery(_q.copyWith(group: () => g)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: chips ?? [
              for (final s in ParentsShow.values)
                if (s == ParentsShow.current || s == ParentsShow.all || (counts[s] ?? 0) > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: Key('parents-show-${s.name}'),
                      label: Text('${s.label} ${counts[s] ?? 0}'),
                      selected: _q.show == s,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _setQuery(_q.copyWith(show: s)),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _gapsList(List<NoParentChild> gaps) {
    final canManage = ref.watch(permissionsProvider).can('meal_programmes.manage');
    return ListView(
      key: const Key('parents-gaps'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('parents-gaps-back'),
            onPressed: () => setState(() => _gaps = false),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('All parents'),
          ),
        ),
        Text('No parent number', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 4),
        const Text(
          'These children are on a programme parents pay for, but no parent phone is saved. '
          'Nobody can be sent their card or asked to pay until one is added.',
          style: _muted,
        ),
        const SizedBox(height: 12),
        if (gaps.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Every child has a parent number.', style: _muted)),
        for (final c in gaps)
          Container(
            key: Key('parents-gap-${c.id}'),
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.charcoal100))),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                      Text([c.group, c.programmeName].where((x) => x.isNotEmpty).join(' · '), style: _muted),
                    ],
                  ),
                ),
                if (canManage)
                  TextButton(
                    key: Key('parents-gap-add-${c.id}'),
                    onPressed: () => _editChild(c.programmeId, c.toMember()),
                    child: const Text('Add a number'),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  // ── The detail ────────────────────────────────────────────────────────────

  Widget _detailPane(ParentEntry? p, {required bool wide}) {
    if (p == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.family_restroom_outlined, size: 40, color: AppColors.sage300),
              SizedBox(height: 10),
              Text('Choose a parent to see their children', style: _muted),
            ],
          ),
        ),
      );
    }
    return _ParentDetail(
      key: Key('parents-detail-${p.guardianId}'),
      parent: p,
      onBack: wide ? null : () => setState(() => _selected = null),
      onEditChild: (c) => _editChild(c.programmeId, c.toMember()),
    );
  }
}

// ── Pieces ──────────────────────────────────────────────────────────────────

String _initials(String name) {
  final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty && RegExp(r'[A-Za-z]').hasMatch(w[0])).toList();
  if (words.isEmpty) return '?';
  if (words.length == 1) return words.first[0].toUpperCase();
  return '${words.first[0]}${words.last[0]}'.toUpperCase();
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.name, required this.size, this.dim = false});
  final String name;
  final double size;
  final bool dim;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: dim ? AppColors.charcoal100 : AppColors.sage100,
          shape: BoxShape.circle,
        ),
        child: Text(
          _initials(name),
          style: TextStyle(
            fontSize: size * 0.36,
            fontWeight: FontWeight.w700,
            color: dim ? AppColors.charcoal500 : AppColors.sage700,
          ),
        ),
      );
}

class _Picker extends StatelessWidget {
  const _Picker({super.key, required this.label, required this.items, required this.onSelected});
  final String label;
  final List<({String? value, String label})> items;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) => PopupMenuButton<int>(
        tooltip: '',
        onSelected: (i) => onSelected(items[i].value),
        itemBuilder: (_) => [for (var i = 0; i < items.length; i++) PopupMenuItem(value: i, child: Text(items[i].label))],
        child: Container(
          constraints: const BoxConstraints(maxWidth: 260),
          padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.charcoal200),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
              const Icon(Icons.expand_more_rounded, size: 18),
            ],
          ),
        ),
      );
}

class _Summary extends StatelessWidget {
  const _Summary({required this.sum});
  final ({int parents, int children, int owedCents, int owingChildren, int aheadCents}) sum;

  @override
  Widget build(BuildContext context) {
    Widget fig(String value, String label, {Color color = AppColors.charcoal900}) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: color)),
            Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
          ],
        );
    final money = [
      if (sum.owedCents > 0)
        fig(mpMoney(sum.owedCents), 'owed for ${sum.owingChildren} ${sum.owingChildren == 1 ? 'child' : 'children'}', color: AppColors.danger),
      if (sum.aheadCents > 0) fig(mpMoney(sum.aheadCents), 'paid ahead', color: AppColors.sage600),
    ];
    return Column(
      key: const Key('parents-summary'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 24, runSpacing: 10, children: [
          fig('${sum.parents}', sum.parents == 1 ? 'parent' : 'parents'),
          fig('${sum.children}', sum.children == 1 ? 'child here' : 'children here'),
        ]),
        if (money.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 24, runSpacing: 10, children: money),
        ],
      ],
    );
  }
}

class _GapBanner extends StatelessWidget {
  const _GapBanner({required this.count, required this.onOpen});
  final int count;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Material(
        color: _amberBg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const Key('parents-gaps-open'),
          borderRadius: BorderRadius.circular(10),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Row(
              children: [
                const Icon(Icons.phone_disabled_outlined, size: 20, color: _amber),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    count == 1 ? '1 child has no parent number' : '$count children have no parent number',
                    style: const TextStyle(color: _amber, fontWeight: FontWeight.w600),
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: _amber),
              ],
            ),
          ),
        ),
      );
}

class _ParentTile extends StatelessWidget {
  const _ParentTile({required this.parent, required this.scope, required this.selected, required this.onTap});
  final ParentEntry parent;

  /// The children the filters point at; the rest are counted, not named.
  final List<ParentChild> scope;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = parent;
    final shown = scope.isEmpty ? p.children : scope;
    final names = shown.take(3).map((c) => c.isActive ? '${c.name} (${c.group})' : '${c.name} (left)').join(', ');
    final more = p.children.length - shown.take(3).length;
    return Material(
      color: selected ? AppColors.sage50 : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('parents-row-${p.guardianId}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Avatar(name: p.displayName, size: 40, dim: p.allLeft),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: p.allLeft ? AppColors.charcoal500 : AppColors.charcoal900,
                      ),
                    ),
                    if (p.name.trim().isNotEmpty) Text(mpLocalPhone(p.phone), style: _muted),
                    const SizedBox(height: 3),
                    Text(
                      more > 0 ? '$names and $more more' : names,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal700),
                    ),
                    if (p.otherNames.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          'Also saved as ${p.otherNames.join(', ')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: _amber),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _MoneyBadge(owed: p.owedCents, ahead: p.aheadCents),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoneyBadge extends StatelessWidget {
  const _MoneyBadge({required this.owed, required this.ahead});
  final int owed;
  final int ahead;

  @override
  Widget build(BuildContext context) {
    if (owed > 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(mpMoney(owed), style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.danger)),
          const Text('owes', style: TextStyle(fontSize: 12, color: AppColors.danger)),
        ],
      );
    }
    if (ahead > 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(mpMoney(ahead), style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.sage600)),
          const Text('ahead', style: TextStyle(fontSize: 12, color: AppColors.sage600)),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

class _ParentDetail extends ConsumerWidget {
  const _ParentDetail({super.key, required this.parent, required this.onBack, required this.onEditChild});
  final ParentEntry parent;
  final VoidCallback? onBack;
  final ValueChanged<ParentChild> onEditChild;

  Future<void> _chat(BuildContext context, WidgetRef ref) async {
    try {
      final chat = await ref.read(whatsappInboxRepositoryProvider).openChat(parent.phone);
      if (context.mounted) context.go('/whatsapp/${chat.id}');
    } catch (e) {
      if (context.mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = parent;
    final perms = ref.watch(permissionsProvider);
    final canManage = perms.can('meal_programmes.manage');
    final canFinance = perms.can('meal_programmes.finance');
    final canChat = ref.watch(whatsappInboxEntitledProvider) && perms.can('whatsapp_inbox.reply');
    // Roles count the children here now; a child who has left is said separately.
    String kids(int n) => n == 1 ? '1 child' : '$n children';
    final current = p.children.where((c) => c.isActive);
    final main = current.where((c) => c.isMain).length;
    final second = current.length - main;
    final left = p.children.length - current.length;
    final roles = [
      if (main > 0) 'main parent for ${kids(main)}',
      if (second > 0) 'second parent for ${kids(second)}',
      if (left > 0) p.allLeft ? (left == 1 ? 'their child has left' : 'all ${kids(left)} have left') : '${kids(left)} left',
    ];
    final joined = roles.join(', ');
    final rolesText = joined.isEmpty ? '' : '${joined[0].toUpperCase()}${joined.substring(1)}';
    final compact = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      visualDensity: VisualDensity.compact,
    );
    return ListView(
      key: const Key('parents-detail'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
      children: [
        if (onBack != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('parents-back'),
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('All parents'),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Avatar(name: p.displayName, size: 56, dim: p.allLeft),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.displayName, style: Theme.of(context).textTheme.headlineSmall),
                  if (p.name.trim().isNotEmpty)
                    Text(mpLocalPhone(p.phone), style: const TextStyle(fontSize: 15, color: AppColors.charcoal600)),
                  if (rolesText.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(rolesText, style: _muted),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (p.otherNames.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            key: const Key('parents-two-names'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: _amberBg, borderRadius: BorderRadius.circular(8)),
            child: Text(
              'This number is also saved as ${p.otherNames.map((n) => '"$n"').join(', ')} on another child. '
              'Edit that child to use one name.',
              style: const TextStyle(fontSize: 13, color: _amber),
            ),
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (canChat)
              OutlinedButton.icon(
                key: const Key('parents-chat'),
              style: compact,
                onPressed: () => _chat(context, ref),
                icon: const Icon(Icons.forum_outlined, size: 18),
                label: const Text('Chat'),
              ),
            if (canFinance)
              OutlinedButton.icon(
                key: const Key('parents-statement'),
              style: compact,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => _StatementDialog(phone: p.phone, name: p.displayName),
                ),
                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                label: const Text('Statement'),
              ),
            OutlinedButton.icon(
              key: const Key('parents-copy'),
              style: compact,
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: mpLocalPhone(p.phone).replaceAll(' ', '')));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Number copied')));
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copy number'),
            ),
          ],
        ),
        if (p.owedCents > 0 || p.aheadCents > 0 || p.refundHeldCents > 0) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children: [
              if (p.owedCents > 0) _Figure(value: mpMoney(p.owedCents), label: 'owed for meals eaten', color: AppColors.danger),
              if (p.aheadCents > 0) _Figure(value: mpMoney(p.aheadCents), label: 'paid ahead', color: AppColors.sage600),
              if (p.refundHeldCents > 0) _Figure(value: mpMoney(p.refundHeldCents), label: 'refund waiting', color: _amber),
            ],
          ),
        ],
        const SizedBox(height: 22),
        Text(
          p.children.length == 1 ? 'Their child' : 'Their children',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        for (var i = 0; i < p.children.length; i++)
          _ChildBranch(
            child: p.children[i],
            parentPhone: p.phone,
            isLast: i == p.children.length - 1,
            onEdit: canManage ? () => onEditChild(p.children[i]) : null,
          ),
      ],
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.value, required this.label, required this.color});
  final String value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
          Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        ],
      );
}

/// One child hanging off the parent: a line down the left joins every child
/// to the parent above, so siblings read as one family.
class _ChildBranch extends StatelessWidget {
  const _ChildBranch({required this.child, required this.parentPhone, required this.isLast, this.onEdit});
  final ParentChild child;
  final String parentPhone;
  final bool isLast;
  final VoidCallback? onEdit;

  static const _rail = 22.0;
  static const _branchY = 30.0;

  @override
  Widget build(BuildContext context) {
    final c = child;
    final digits = parentPhone.replaceAll(RegExp(r'\D'), '');
    final others = c.guardians.where((g) => g.phone.replaceAll(RegExp(r'\D'), '') != digits).toList();
    final line = c.isActive ? AppColors.sage200 : AppColors.charcoal200;
    return Stack(
      key: Key('parents-child-${c.id}'),
      children: [
        Positioned(
          left: _rail / 2 - 1,
          top: 0,
          bottom: isLast ? null : 0,
          height: isLast ? _branchY + 1 : null,
          child: Container(width: 2, color: line),
        ),
        Positioned(
          left: _rail / 2 - 1,
          top: _branchY - 1,
          child: Container(width: _rail / 2 + 3, height: 2, color: line),
        ),
        Padding(
          padding: const EdgeInsets.only(left: _rail + 4, top: 8, bottom: 6),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
            decoration: BoxDecoration(
              color: c.isActive ? AppColors.cream50 : AppColors.charcoal50,
              border: Border.all(color: c.isActive ? AppColors.cream300 : AppColors.charcoal100),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          c.name,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: c.isActive ? AppColors.charcoal900 : AppColors.charcoal500,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!c.isActive)
                      const StatusChip('Left')
                    else
                      StatusChip(c.isMain ? 'Main parent' : 'Second parent', tone: c.isMain ? StatusTone.success : StatusTone.neutral),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [c.group, c.programmeName, c.institutionName].where((x) => x.isNotEmpty).join(' · '),
                  style: _muted,
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 1),
                        child: Icon(Icons.people_outline_rounded, size: 16, color: AppColors.charcoal500),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Also linked: ${others.map((g) => '${g.name.isEmpty ? mpLocalPhone(g.phone) : '${g.name}, ${mpLocalPhone(g.phone)}'}${g.primary ? ' (main)' : ''}').join('; ')}',
                          style: const TextStyle(fontSize: 13, color: AppColors.charcoal700),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                _ScanLine(child: c),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _ChildMoney(child: c)),
                    if (onEdit != null)
                      TextButton(
                        key: Key('parents-edit-${c.id}'),
                        onPressed: onEdit,
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('Edit child'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChildMoney extends StatelessWidget {
  const _ChildMoney({required this.child});
  final ParentChild child;

  @override
  Widget build(BuildContext context) {
    final c = child;
    final parts = <InlineSpan>[
      if (c.arrearsCents > 0)
        TextSpan(text: 'Owes ${mpMoney(c.arrearsCents)}', style: const TextStyle(color: AppColors.danger, fontWeight: FontWeight.w600)),
      if (c.advanceCents > 0)
        TextSpan(text: '${mpMoney(c.advanceCents)} paid ahead', style: const TextStyle(color: AppColors.sage600, fontWeight: FontWeight.w600)),
      if (c.refundHeldCents > 0)
        TextSpan(text: 'refund of ${mpMoney(c.refundHeldCents)} waiting', style: const TextStyle(color: _amber)),
    ];
    if (parts.isEmpty) return const Text('Nothing owed, nothing paid ahead', style: _muted);
    final spaced = <InlineSpan>[];
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) spaced.add(const TextSpan(text: ', '));
      spaced.add(parts[i]);
    }
    return Text.rich(TextSpan(style: const TextStyle(fontSize: 13), children: spaced));
  }
}

/// The parent's statement: every child's meals, payments and corrections.
class _StatementDialog extends ConsumerWidget {
  const _StatementDialog({required this.phone, required this.name});
  final String phone;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(guardianStatementProvider(phone));
    return AlertDialog(
      title: Text('Statement for $name'),
      content: SizedBox(
        width: 520,
        child: st.when(
          loading: () => const SizedBox(height: 120, child: Center(child: CircularProgressIndicator())),
          error: (e, _) => Text(mpErrorText(e)),
          data: (s) => SingleChildScrollView(
            child: Column(
              key: const Key('parents-statement-body'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final w in s.wards) ...[
                  Text(w.ward.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  Text(
                    [w.ward.group, w.ward.programmeName].where((x) => x.isNotEmpty).join(' · '),
                    style: _muted,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${w.mealsCollected} ${w.mealsCollected == 1 ? 'meal' : 'meals'} collected, '
                    '${mpMoney(w.paidCents)} paid. '
                    '${w.ward.arrearsCents > 0 ? 'Owes ${mpMoney(w.ward.arrearsCents)}.' : w.ward.advanceCents > 0 ? '${mpMoney(w.ward.advanceCents)} paid ahead.' : 'Nothing owed.'}',
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  for (final l in w.lines.reversed.take(30))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          SizedBox(width: 92, child: Text(l.date, style: _muted)),
                          Expanded(child: Text(l.label, style: const TextStyle(fontSize: 13))),
                          Text(mpMoney(l.amountCents), style: const TextStyle(fontSize: 13)),
                        ],
                      ),
                    ),
                  if (w.lines.length > 30) Text('and ${w.lines.length - 30} earlier', style: _muted),
                  const Divider(height: 24),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

// ── The Children view: pieces ───────────────────────────────────────────────

String _day(DateTime d) => DateFormat('d MMM yyyy').format(d);

/// "today", "yesterday" or the date: how staff say when someone last ate.
String _lastMeal(DateTime? on, {DateTime? now}) {
  if (on == null) return 'No meal recorded yet';
  final today = now ?? DateTime.now();
  final days = DateTime(today.year, today.month, today.day).difference(DateTime(on.year, on.month, on.day)).inDays;
  if (days <= 0) return 'Last meal today';
  if (days == 1) return 'Last meal yesterday';
  return 'Last meal ${_day(on)}';
}

/// Whether the child's face is enrolled with the scanner app, and their last
/// meal: the two things the scanner knows about a child.
class _ScanLine extends StatelessWidget {
  const _ScanLine({required this.child});
  final ParentChild child;

  @override
  Widget build(BuildContext context) {
    final c = child;
    return Wrap(
      key: Key('child-scan-${c.id}'),
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        StatusChip(
          c.faceEnrolled ? 'Face enrolled' : 'Face not enrolled',
          tone: c.faceEnrolled ? StatusTone.success : StatusTone.neutral,
        ),
        Text(_lastMeal(c.lastServedOn), style: _muted),
      ],
    );
  }
}

class _EnrolmentSummary extends StatelessWidget {
  const _EnrolmentSummary({required this.total, required this.enrolled});
  final int total;
  final int enrolled;

  @override
  Widget build(BuildContext context) {
    final missing = total - enrolled;
    return Container(
      key: const Key('children-summary'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cream50,
        border: Border.all(color: AppColors.cream300),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            total == 0 ? 'No current children here' : '$enrolled of $total ${total == 1 ? 'child has' : 'children have'} a face enrolled',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          if (total > 0) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: enrolled / total,
                minHeight: 6,
                backgroundColor: AppColors.cream200,
                color: AppColors.sage600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              missing == 0 ? 'Everyone can be recognised by the scanner app.' : '$missing still to enroll in the scanner app.',
              style: _muted,
            ),
          ],
        ],
      ),
    );
  }
}

class _ChildTile extends StatelessWidget {
  const _ChildTile({required this.child, required this.selected, required this.onTap});
  final ParentChild child;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = child;
    final parent = c.mainParent;
    return Material(
      color: selected ? AppColors.sage50 : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: Key('children-row-${c.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Avatar(name: c.name, size: 40, dim: !c.isActive),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            c.name,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: c.isActive ? AppColors.charcoal900 : AppColors.charcoal500,
                            ),
                          ),
                        ),
                        if (!c.isActive) const StatusChip('Left'),
                      ],
                    ),
                    Text([c.group, c.programmeName].where((x) => x.isNotEmpty).join(' · '), style: _muted),
                    Text(
                      parent == null
                          ? 'No parent number'
                          : 'Parent: ${parent.name.isEmpty ? mpLocalPhone(parent.phone) : parent.name}',
                      style: _muted,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    _ScanLine(child: c),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One child: enrolment, last meal, money and the parents linked to them.
class _ChildDetail extends StatelessWidget {
  const _ChildDetail({super.key, required this.child, required this.onBack, required this.onEdit, required this.onOpenParent});
  final ParentChild child;
  final VoidCallback? onBack;
  final VoidCallback? onEdit;
  final ValueChanged<MpGuardian> onOpenParent;

  @override
  Widget build(BuildContext context) {
    final c = child;
    return ListView(
      key: const Key('children-detail'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
      children: [
        if (onBack != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('children-back'),
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('All children'),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Avatar(name: c.name, size: 56, dim: !c.isActive),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(c.name, style: Theme.of(context).textTheme.titleLarge),
                  Text([c.group, c.programmeName, c.institutionName].where((x) => x.isNotEmpty).join(' · '), style: _muted),
                  if ((c.externalId ?? '').isNotEmpty) Text('School number ${c.externalId}', style: _muted),
                  if (!c.isActive) const Padding(padding: EdgeInsets.only(top: 6), child: StatusChip('Left')),
                ],
              ),
            ),
            if (onEdit != null)
              OutlinedButton(
                key: Key('children-edit-${c.id}'),
                onPressed: onEdit,
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                child: const Text('Edit child'),
              ),
          ],
        ),
        const SizedBox(height: 20),
        _Section(
          title: 'Scanner app',
          children: [
            _Fact(
              key: const Key('children-face'),
              icon: c.faceEnrolled ? Icons.verified_outlined : Icons.face_retouching_off_outlined,
              color: c.faceEnrolled ? AppColors.sage600 : AppColors.charcoal500,
              title: c.faceEnrolled ? 'Face enrolled' : 'Face not enrolled',
              detail: c.faceEnrolled
                  ? [
                      if (c.faceEnrolledAt != null) 'Enrolled ${_day(c.faceEnrolledAt!)}',
                      c.faceCaptures == 1 ? '1 capture (forward only)' : '${c.faceCaptures} captures',
                    ].join(', ')
                  : 'Enroll them in the scanner app: choose their programme, tap Enroll and pick their name. '
                      'Until then they are served from the name list.',
            ),
            _Fact(
              key: const Key('children-last-meal'),
              icon: Icons.restaurant_outlined,
              color: c.lastServedOn == null ? AppColors.charcoal500 : AppColors.sage600,
              title: _lastMeal(c.lastServedOn),
              detail: c.lastServedOn == null ? 'Nothing has been recorded for them on this programme.' : 'Recorded by any check-in method, not only the scanner.',
            ),
          ],
        ),
        const SizedBox(height: 16),
        _Section(title: 'Money', children: [_ChildMoney(child: c)]),
        const SizedBox(height: 16),
        _Section(
          title: c.guardians.length == 1 ? 'Parent' : 'Parents',
          children: [
            if (c.guardians.isEmpty)
              const Text('No parent number on this child. Add one with Edit child.', style: _muted)
            else
              for (final g in c.guardians)
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: Key('children-parent-${g.phone.replaceAll(RegExp(r'\D'), '')}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onOpenParent(g),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          _Avatar(name: g.name.isEmpty ? '?' : g.name, size: 36),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(g.name.isEmpty ? mpLocalPhone(g.phone) : g.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                Text('${mpLocalPhone(g.phone)}, ${g.primary ? 'main parent' : 'second parent'}', style: _muted),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right_rounded, color: AppColors.charcoal500),
                        ],
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: AppColors.cream50,
          border: Border.all(color: AppColors.cream300),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      );
}

class _Fact extends StatelessWidget {
  const _Fact({super.key, required this.icon, required this.color, required this.title, required this.detail});
  final IconData icon;
  final Color color;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
                  Text(detail, style: _muted),
                ],
              ),
            ),
          ],
        ),
      );
}
