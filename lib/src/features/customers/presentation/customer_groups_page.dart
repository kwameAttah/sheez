import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/customer.dart';
import '../../roles/data/roles_repository.dart';
import '../data/customers_repository.dart';

/// Tenant-defined customer groups (e.g. "VIP", "Wholesale"). The server mirrors
/// each group to an SMS audience segment, so groups double as marketing
/// audiences. Mirrors the SMS `_TemplatesTab` shape (list + FAB + per-row
/// edit/delete) inside a standalone settings-style page (like Branches).
///
/// Tapping a row opens the group's members
/// ([CustomerGroupDetailPage] at `/customers/groups/:id`), where customers can
/// be added to or taken out of the group.
///
/// Create / edit / delete are gated on `customers.manage_groups` (the server
/// enforces it too); the list itself is always shown.
class CustomerGroupsPage extends ConsumerWidget {
  const CustomerGroupsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    final canManage = perms.can('customers.manage_groups');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Customer groups'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/customers'),
        ),
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: () => openCustomerGroupEditor(context, ref, null),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Group'),
            )
          : null,
      body: AsyncValueView<List<CustomerGroup>>(
        value: ref.watch(customerGroupsProvider),
        onRetry: () => ref.invalidate(customerGroupsProvider),
        isEmpty: (d) => d.isEmpty,
        empty: const EmptyState(
          title: 'No groups',
          message: 'Create groups like "VIP" or "Wholesale" to label customers '
              'and target them with SMS.',
          icon: Icons.sell_outlined,
        ),
        data: (groups) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: groups.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) => _GroupTile(
            group: groups[i],
            canManage: canManage,
          ),
        ),
      ),
    );
  }
}

class _GroupTile extends ConsumerWidget {
  const _GroupTile({required this.group, required this.canManage});
  final CustomerGroup group;
  final bool canManage;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete group?'),
        content: Text(
            'Delete "${group.name}"? Customers stay, but lose this group label '
            'and its SMS audience.'),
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
      await ref.read(customersRepositoryProvider).deleteGroup(group.id);
      ref.invalidate(customerGroupsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = group.customerCount;
    return AppCard(
      onTap: () => context.push('/customers/groups/${group.id}'),
      child: Row(
        children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: parseGroupColor(group.color) ?? AppColors.sage500,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(group.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                if (group.description != null &&
                    group.description!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(group.description!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500)),
                ],
              ],
            ),
          ),
          if (count != null) ...[
            StatusChip(
              '$count ${count == 1 ? 'customer' : 'customers'}',
              tone: StatusTone.neutral,
            ),
          ],
          if (canManage) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Rename',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () => openCustomerGroupEditor(context, ref, group),
            ),
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline_rounded,
                  size: 20, color: AppColors.danger),
              onPressed: () => _delete(context, ref),
            ),
          ],
          const SizedBox(width: 2),
          const Icon(Icons.chevron_right_rounded,
              size: 20, color: AppColors.charcoal400),
        ],
      ),
    );
  }
}

/// Parses a group's stored `#rrggbb` colour. Shared with the group detail page.
Color? parseGroupColor(String? hex) {
  if (hex == null) return null;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(v);
}

const _palette = [
  '#2e7d4a', '#677a54', '#3b7bc2', '#c23b3b',
  '#d9a441', '#8f3d27', '#506141', '#454545',
];

/// Create / edit group bottom sheet (name, description, colour). Also opened
/// from the group detail page's "Rename" action.
void openCustomerGroupEditor(
    BuildContext context, WidgetRef ref, CustomerGroup? existing) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _GroupEditor(existing: existing),
  );
}

class _GroupEditor extends ConsumerStatefulWidget {
  const _GroupEditor({this.existing});
  final CustomerGroup? existing;

  @override
  ConsumerState<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends ConsumerState<_GroupEditor> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _description =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _color = widget.existing?.color ?? _palette.first;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(customersRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.createGroup(
          name: _name.text.trim(),
          color: _color,
          description: _description.text.trim(),
        );
      } else {
        await repo.updateGroup(
          widget.existing!.id,
          name: _name.text.trim(),
          color: _color,
          description: _description.text.trim(),
        );
      }
      ref.invalidate(customerGroupsProvider);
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
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.existing == null ? 'New group' : 'Edit group',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 20),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _description,
              decoration:
                  const InputDecoration(labelText: 'Description (optional)'),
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
                        color: parseGroupColor(hex),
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
            const SizedBox(height: 22),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : Text(widget.existing == null ? 'Create' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
