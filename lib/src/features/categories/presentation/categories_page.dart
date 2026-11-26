import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/branch.dart';
import '../../../models/category.dart';
import '../../branches/data/branches_repository.dart';
import '../data/categories_repository.dart';

class CategoriesPage extends ConsumerWidget {
  const CategoriesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(categoriesListProvider);
    final total = categories.valueOrNull?.length;
    const pageSize = 20;
    final int totalPages = total == null
        ? 1
        : ((total + pageSize - 1) ~/ pageSize).clamp(1, 1 << 30).toInt();
    final int page =
        ref.watch(categoriesPageProvider).clamp(1, totalPages).toInt();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Categories',
                        style: AppTypography.display(size: 26)),
                    Text(
                      total == null ? ' ' : _categoryCountLabel(total),
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: () => _openEditor(context, ref),
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('New category'),
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView<List<Category>>(
            value: categories,
            onRetry: () => ref.invalidate(categoriesListProvider),
            isEmpty: (d) => d.isEmpty,
            empty: const EmptyState(
              title: 'No categories',
              message: 'Group your products by creating a category.',
              icon: Icons.category_rounded,
            ),
            data: (items) {
              final int start =
                  ((page - 1) * pageSize).clamp(0, items.length).toInt();
              final int end =
                  (start + pageSize).clamp(0, items.length).toInt();
              final visible = items.sublist(start, end);
              return RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(categoriesListProvider);
                  await ref.read(categoriesListProvider.future);
                },
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  itemCount: visible.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) => _CategoryTile(
                    category: visible[i],
                    onEdit: () =>
                        _openEditor(context, ref, existing: visible[i]),
                    onDelete: () => _confirmDelete(context, ref, visible[i]),
                  ),
                ),
              );
            },
          ),
        ),
        if (total != null && totalPages > 1)
          _CategoriesPager(page: page, totalPages: totalPages),
      ],
    );
  }

  Future<void> _openEditor(BuildContext context, WidgetRef ref,
      {Category? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CategoryEditor(existing: existing),
    );
  }

  Future<void> _confirmDelete(
      BuildContext context, WidgetRef ref, Category category) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete category'),
        content: Text('Delete "${category.name}"? Products keep existing but '
            'become uncategorized.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(categoriesRepositoryProvider).delete(category.id);
      ref.invalidate(categoriesListProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

/// "N categories" label shown under the Categories title.
String _categoryCountLabel(int n) => n == 1 ? '1 category' : '$n categories';

/// Prev / "Page X of Y" / Next bar for the categories list. The full list is
/// fetched once and paged client-side, so this just drives [categoriesPageProvider].
class _CategoriesPager extends ConsumerWidget {
  const _CategoriesPager({required this.page, required this.totalPages});

  final int page;
  final int totalPages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(int p) => ref.read(categoriesPageProvider.notifier).state = p;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: page > 1 ? () => go(page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
              label: const Text('Prev'),
            ),
            Text('Page $page of $totalPages',
                style: const TextStyle(color: AppColors.charcoal500)),
            TextButton(
              onPressed: page < totalPages ? () => go(page + 1) : null,
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Next'),
                Icon(Icons.chevron_right_rounded),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryTile extends ConsumerWidget {
  const _CategoryTile(
      {required this.category, required this.onEdit, required this.onDelete});
  final Category category;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final soldAt = ref.watch(isMultiBranchActiveProvider)
        ? categoryBranchSummary(category, ref.watch(activeBranchesProvider))
        : null;
    final color = _parseColor(category.color) ?? AppColors.brand400;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Row(
        children: [
          Container(
            width: 12,
            height: 40,
            decoration:
                BoxDecoration(color: color, borderRadius: BorderRadius.circular(6)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text(category.name,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  if (!category.isActive)
                    const StatusChip('Inactive', tone: StatusTone.neutral),
                ]),
                Text(
                  [
                    if (category.group != null && category.group!.isNotEmpty)
                      category.group,
                    if (category.productCount != null)
                      '${category.productCount} products',
                    if (soldAt != null) soldAt,
                  ].join(' · '),
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          IconButton(
              onPressed: onEdit, icon: const Icon(Icons.edit_outlined, size: 20)),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline_rounded,
                size: 20, color: AppColors.danger),
          ),
        ],
      ),
    );
  }

  Color? _parseColor(String? hex) {
    if (hex == null) return null;
    var h = hex.replaceFirst('#', '');
    if (h.length == 6) h = 'FF$h';
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }
}

class _CategoryEditor extends ConsumerStatefulWidget {
  const _CategoryEditor({this.existing});
  final Category? existing;

  @override
  ConsumerState<_CategoryEditor> createState() => _CategoryEditorState();
}

class _CategoryEditorState extends ConsumerState<_CategoryEditor> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _description =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _color = widget.existing?.color ?? _palette.first;
  // Selected existing main category (group); null = None. When [_addingNewGroup]
  // is true the value is taken from [_newGroup] instead.
  late String? _group = widget.existing?.group?.trim().isEmpty ?? true
      ? null
      : widget.existing!.group!.trim();
  bool _addingNewGroup = false;
  final TextEditingController _newGroup = TextEditingController();
  // Branches whose till sells this category; empty = every branch.
  late final Set<String> _branchIds = {...?widget.existing?.branchIds};
  bool _submitting = false;
  String? _error;

  static const _palette = [
    '#e67e3a', '#677a54', '#3b7bc2', '#c23b3b',
    '#d9a441', '#8f3d27', '#506141', '#454545',
  ];

  /// The chosen main category, or '' to clear it.
  String _resolvedGroup() =>
      (_addingNewGroup ? _newGroup.text.trim() : (_group ?? '')).trim();

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _newGroup.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final repo = ref.read(categoriesRepositoryProvider);
    final group = _resolvedGroup();
    // Only a shop with branches is offered the choice; anyone else sends
    // nothing, so what is stored is left alone.
    final branchIds = ref.read(isMultiBranchActiveProvider)
        ? _branchIds.toList()
        : null;
    try {
      if (widget.existing == null) {
        await repo.create(
            name: _name.text.trim(),
            description: _description.text.trim(),
            color: _color,
            group: group.isEmpty ? null : group,
            branchIds: branchIds);
      } else {
        await repo.update(widget.existing!.id,
            name: _name.text.trim(),
            description: _description.text.trim(),
            color: _color,
            // '' clears the group server-side.
            group: group,
            branchIds: branchIds);
      }
      ref.invalidate(categoriesListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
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
      // Scrolls: with the branch choice the form is taller than a small phone.
      child: SingleChildScrollView(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.existing == null ? 'New category' : 'Edit category',
              style: AppTypography.display(size: 22)),
          const SizedBox(height: 20),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
            textCapitalization: TextCapitalization.words,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _description,
            decoration: const InputDecoration(labelText: 'Description (optional)'),
          ),
          const SizedBox(height: 18),
          const Text('Colour', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            children: [
              for (final hex in _palette)
                GestureDetector(
                  onTap: () => setState(() => _color = hex),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Color(int.parse('FF${hex.substring(1)}', radix: 16)),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _color == hex
                            ? AppColors.charcoal900
                            : Colors.transparent,
                        width: 2.5,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
          _MainCategoryPicker(
            existingGroups: (ref.watch(categoriesListProvider).valueOrNull ?? [])
                .map((c) => c.group?.trim() ?? '')
                .where((g) => g.isNotEmpty)
                .toSet()
                .toList()
              ..sort(),
            selected: _group,
            addingNew: _addingNewGroup,
            newGroupController: _newGroup,
            onSelectNone: () => setState(() {
              _addingNewGroup = false;
              _group = null;
            }),
            onSelectGroup: (g) => setState(() {
              _addingNewGroup = false;
              _group = g;
            }),
            onSelectNew: () => setState(() => _addingNewGroup = true),
          ),
          if (ref.watch(isMultiBranchActiveProvider)) ...[
            const SizedBox(height: 18),
            _BranchPicker(
              branches: ref.watch(activeBranchesProvider),
              selected: _branchIds,
              onAll: () => setState(_branchIds.clear),
              onToggle: (id) => setState(() {
                if (!_branchIds.remove(id)) _branchIds.add(id);
              }),
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _submitting ? null : _save,
              child: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: Colors.white))
                  : const Text('Save'),
            ),
          ),
        ],
      )),
    );
  }
}

/// "Main branch only", or null when the category is sold at every branch.
String? categoryBranchSummary(Category category, List<Branch> branches) {
  if (category.branchIds.isEmpty) return null;
  final names = [
    for (final b in branches)
      if (category.branchIds.contains(b.id)) b.name,
  ];
  if (names.isEmpty) return 'Other branches only';
  return '${names.join(', ')} only';
}

/// "Sold at" picker for the category editor: every branch, or the ones ticked.
/// The till of a branch lists only the categories sold there.
class _BranchPicker extends StatelessWidget {
  const _BranchPicker({
    required this.branches,
    required this.selected,
    required this.onAll,
    required this.onToggle,
  });

  final List<Branch> branches;
  final Set<String> selected;
  final VoidCallback onAll;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Sold at', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        const Text(
          'The till of a branch shows only the categories sold there.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('All branches'),
              selected: selected.isEmpty,
              onSelected: (_) => onAll(),
            ),
            for (final b in branches)
              FilterChip(
                label: Text(b.name),
                selected: selected.contains(b.id),
                onSelected: (_) => onToggle(b.id),
              ),
          ],
        ),
      ],
    );
  }
}

/// "Main category" picker for the category editor: choose None, an existing
/// group the tenant already uses, or create a new one. The set of main
/// categories is just the distinct groups in use — no separate management.
class _MainCategoryPicker extends StatelessWidget {
  const _MainCategoryPicker({
    required this.existingGroups,
    required this.selected,
    required this.addingNew,
    required this.newGroupController,
    required this.onSelectNone,
    required this.onSelectGroup,
    required this.onSelectNew,
  });

  final List<String> existingGroups;
  final String? selected;
  final bool addingNew;
  final TextEditingController newGroupController;
  final VoidCallback onSelectNone;
  final ValueChanged<String> onSelectGroup;
  final VoidCallback onSelectNew;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Main category (optional)',
            style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        const Text('Group this category under, e.g. Food or Drinks.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('None'),
              selected: !addingNew && (selected == null || selected!.isEmpty),
              onSelected: (_) => onSelectNone(),
            ),
            for (final g in existingGroups)
              ChoiceChip(
                label: Text(g),
                selected: !addingNew && selected == g,
                onSelected: (_) => onSelectGroup(g),
              ),
            ChoiceChip(
              label: const Text('+ New'),
              selected: addingNew,
              onSelected: (_) => onSelectNew(),
            ),
          ],
        ),
        if (addingNew) ...[
          const SizedBox(height: 10),
          TextField(
            controller: newGroupController,
            decoration:
                const InputDecoration(labelText: 'New main category'),
            textCapitalization: TextCapitalization.words,
          ),
        ],
      ],
    );
  }
}
