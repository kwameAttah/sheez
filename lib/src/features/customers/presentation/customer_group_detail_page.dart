import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/customer.dart';
import '../../roles/data/roles_repository.dart';
import '../data/customers_repository.dart';
import 'customer_groups_page.dart';

/// Who is in one customer group — and the two ways somebody leaves it.
///
/// The distinction is the whole point of this screen, so both actions are
/// spelled out on every row rather than hidden behind one "delete":
///   * **Remove from group** drops only the label. The customer keeps their
///     history and stays in the customer list; they just stop matching this
///     group's mirrored SMS audience. Undoable from the snackbar.
///   * **Delete customer** removes them from the ENTIRE customer database —
///     list, POS lookup, SMS audiences — not just from this group. It is the
///     same soft delete as the Customers page, so they land in Recently
///     deleted and can be restored.
///
/// Membership edits need `customers.manage_groups`; deleting a customer needs
/// `customers.delete` (the server enforces both).
class CustomerGroupDetailPage extends ConsumerStatefulWidget {
  const CustomerGroupDetailPage({super.key, required this.groupId});

  final String groupId;

  @override
  ConsumerState<CustomerGroupDetailPage> createState() =>
      _CustomerGroupDetailPageState();
}

class _CustomerGroupDetailPageState
    extends ConsumerState<CustomerGroupDetailPage> {
  final _controller = TextEditingController();
  Timer? _debounce;

  String get _groupId => widget.groupId;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(groupMemberSearchProvider(_groupId).notifier).state =
          value.trim();
      ref.read(groupMemberPageProvider(_groupId).notifier).state = 1;
    });
  }

  /// The group's own record, read from the (already cached) groups list — the
  /// page needs its name and colour, not a second endpoint.
  CustomerGroup? _group() {
    final groups = ref.watch(customerGroupsProvider).valueOrNull;
    if (groups == null) return null;
    for (final g in groups) {
      if (g.id == _groupId) return g;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    final canManage = perms.can('customers.manage_groups');
    final canDelete = perms.can('customers.delete');
    final group = _group();
    final groupsLoaded = ref.watch(customerGroupsProvider).hasValue;
    final search = ref.watch(groupMemberSearchProvider(_groupId));

    // The group id came from a URL, so it can point at something deleted (or
    // never existed) — say so rather than showing an empty member list.
    if (groupsLoaded && group == null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Group'),
          leading: _backButton(context),
        ),
        body: const EmptyState(
          title: 'Group not found',
          message: 'This group was deleted or never existed.',
          icon: Icons.sell_outlined,
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(group?.name ?? 'Group'),
        leading: _backButton(context),
        actions: [
          if (canManage && group != null)
            IconButton(
              tooltip: 'Rename group',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => openCustomerGroupEditor(context, ref, group),
            ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: _addCustomers,
              icon: const Icon(Icons.person_add_alt_rounded),
              label: const Text('Add customers'),
            )
          : null,
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Column(
              children: [
                if (group != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: _GroupSummary(group: group),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: TextField(
                    controller: _controller,
                    onChanged: _onSearchChanged,
                    decoration: const InputDecoration(
                      hintText: 'Search members by name or phone',
                      prefixIcon: Icon(Icons.search_rounded),
                    ),
                  ),
                ),
                Expanded(
                  child: AsyncValueView<Paginated<Customer>>(
                    value: ref.watch(groupMembersProvider(_groupId)),
                    onRetry: () =>
                        ref.invalidate(groupMembersProvider(_groupId)),
                    isEmpty: (d) => d.items.isEmpty,
                    empty: EmptyState(
                      title: search.isNotEmpty
                          ? 'No matches'
                          : 'No customers in this group',
                      message: search.isNotEmpty
                          ? 'No members match your search.'
                          : canManage
                              ? 'Add customers to this group to label them and '
                                  'target them with SMS.'
                              : 'Nobody has been added to this group yet.',
                      icon: Icons.people_outline_rounded,
                    ),
                    data: (page) => ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                      itemCount: page.items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _MemberTile(
                        customer: page.items[i],
                        canManage: canManage,
                        canDelete: canDelete,
                        onRemove: () => _removeFromGroup(page.items[i]),
                        onDelete: () =>
                            _deleteCustomer(page.items[i], group?.name),
                      ),
                    ),
                  ),
                ),
                _Pager(groupId: _groupId),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _backButton(BuildContext context) => IconButton(
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: () => context.canPop()
            ? context.pop()
            : context.go('/customers/groups'),
      );

  /// Membership changed: the member list, the group's count chip and the main
  /// customer list (whose rows carry `groupIds`) are all stale.
  void _refreshMembership() {
    ref.invalidate(groupMembersProvider(_groupId));
    ref.invalidate(customerGroupsProvider);
    ref.invalidate(customersListProvider);
  }

  Future<void> _addCustomers() async {
    final added = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _AddMembersSheet(groupId: _groupId),
    );
    if (added == null || added == 0 || !mounted) return;
    _refreshMembership();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content:
          Text('Added $added ${added == 1 ? 'customer' : 'customers'} to the group.'),
    ));
  }

  /// Takes the label off — the customer stays. Undo re-adds it.
  Future<void> _removeFromGroup(Customer customer) async {
    final repo = ref.read(customersRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.removeCustomerFromGroup(_groupId, customer.id);
      if (!mounted) return;
      _refreshMembership();
      messenger.showSnackBar(SnackBar(
        content: Text('${customer.name} removed from the group.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await repo.addCustomersToGroup(_groupId, [customer.id]);
              if (mounted) _refreshMembership();
            } on ApiException catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(e.message)));
            }
          },
        ),
      ));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  /// Deletes the customer everywhere, not just from this group. Soft delete, so
  /// "Undo" (and Recently deleted) restores them with their history — group
  /// labels included, since the whole record rides along into the trash.
  Future<void> _deleteCustomer(Customer customer, String? groupName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${customer.name}?'),
        content: Text(
          'This deletes the customer everywhere — not just from '
          '${groupName == null ? 'this group' : '"$groupName"'}. They leave the '
          'customer list, POS lookup and SMS audiences'
          '${customer.totalOrders > 0 ? ', though their ${customer.totalOrders} '
              '${customer.totalOrders == 1 ? 'order is' : 'orders are'} kept' : ''}'
          '. You can restore them from Recently deleted.\n\n'
          'To take them out of this group only, use "Remove from group".',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete customer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final repo = ref.read(customersRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.delete(customer.id);
      if (!mounted) return;
      _refreshMembership();
      ref.invalidate(customerStatsProvider);
      ref.invalidate(deletedCustomersProvider);
      messenger.showSnackBar(SnackBar(
        content: Text('${customer.name} deleted from all customers.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await repo.restore(customer.id);
              if (!mounted) return;
              _refreshMembership();
              ref.invalidate(customerStatsProvider);
              ref.invalidate(deletedCustomersProvider);
            } on ApiException catch (e) {
              // 409 when the number was re-claimed in the meantime.
              messenger.showSnackBar(SnackBar(content: Text(e.message)));
            }
          },
        ),
      ));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}

/// Colour dot + description + live member count for the group being viewed.
class _GroupSummary extends StatelessWidget {
  const _GroupSummary({required this.group});
  final CustomerGroup group;

  @override
  Widget build(BuildContext context) {
    final count = group.customerCount;
    return AppCard(
      padding: const EdgeInsets.all(14),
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
          if (count != null)
            StatusChip(
              '$count ${count == 1 ? 'customer' : 'customers'}',
              tone: StatusTone.neutral,
            ),
        ],
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.customer,
    required this.canManage,
    required this.canDelete,
    required this.onRemove,
    required this.onDelete,
  });

  final Customer customer;
  final bool canManage;
  final bool canDelete;
  final VoidCallback onRemove;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: AppColors.brand50,
            child: Text(
              customer.name.isNotEmpty ? customer.name[0].toUpperCase() : '?',
              style: const TextStyle(
                  color: AppColors.brand700, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(customer.name,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  if (customer.tierName != null) ...[
                    const SizedBox(width: 8),
                    StatusChip(customer.tierName!, tone: StatusTone.brand),
                  ],
                ]),
                const SizedBox(height: 2),
                Text(customer.phone,
                    style: const TextStyle(
                        fontSize: 13, color: AppColors.charcoal500)),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              MoneyText(customer.totalSpent, size: 14),
              Text(
                  '${customer.totalOrders} '
                  '${customer.totalOrders == 1 ? 'order' : 'orders'}',
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.charcoal400)),
            ],
          ),
          if (canManage || canDelete)
            PopupMenuButton<String>(
              tooltip: 'Actions',
              icon: const Icon(Icons.more_vert_rounded,
                  size: 20, color: AppColors.charcoal500),
              onSelected: (value) =>
                  value == 'remove' ? onRemove() : onDelete(),
              itemBuilder: (_) => [
                if (canManage)
                  const PopupMenuItem(
                    value: 'remove',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.label_off_outlined, size: 20),
                      title: Text('Remove from group'),
                      subtitle: Text('Keeps the customer',
                          style: TextStyle(fontSize: 11)),
                    ),
                  ),
                if (canDelete)
                  const PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline_rounded,
                          size: 20, color: AppColors.danger),
                      title: Text('Delete customer',
                          style: TextStyle(color: AppColors.danger)),
                      subtitle: Text('Removes them everywhere',
                          style: TextStyle(fontSize: 11)),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Prev/Next pager over the group's members, mirroring the customer list's.
class _Pager extends ConsumerWidget {
  const _Pager({required this.groupId});
  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(groupMembersProvider(groupId)).maybeWhen(
          data: (page) {
            final pag = page.pagination;
            if (pag.total == 0) return const SizedBox.shrink();
            return Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: AppColors.cream100)),
              ),
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      'Page ${pag.page} of ${pag.totalPages} · ${pag.total} '
                      '${pag.total == 1 ? 'member' : 'members'}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ),
                  if (pag.totalPages > 1)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton.icon(
                          onPressed: pag.page <= 1
                              ? null
                              : () => ref
                                  .read(groupMemberPageProvider(groupId).notifier)
                                  .state = pag.page - 1,
                          icon: const Icon(Icons.chevron_left_rounded, size: 18),
                          label: const Text('Prev'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: !pag.hasMore
                              ? null
                              : () => ref
                                  .read(groupMemberPageProvider(groupId).notifier)
                                  .state = pag.page + 1,
                          icon:
                              const Icon(Icons.chevron_right_rounded, size: 18),
                          label: const Text('Next'),
                        ),
                      ],
                    ),
                ],
              ),
            );
          },
          orElse: () => const SizedBox.shrink(),
        );
  }
}

// ---------------------------------------------------------------------------
// Add members
// ---------------------------------------------------------------------------

/// Search term for the "Add customers" picker. Its own provider so typing here
/// never disturbs the Customers page's search.
final _pickerSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Customers to choose from: the first page alphabetically, or search hits.
final _pickerResultsProvider = FutureProvider.autoDispose<Paginated<Customer>>(
  (ref) => ref.watch(customersRepositoryProvider).list(
        search: ref.watch(_pickerSearchProvider),
        limit: 30,
      ),
);

/// Pick existing customers to add to the group. Pops how many were added (0 or
/// null when cancelled). Customers already in the group are shown as such and
/// can't be picked twice — the server call is idempotent either way.
class _AddMembersSheet extends ConsumerStatefulWidget {
  const _AddMembersSheet({required this.groupId});
  final String groupId;

  @override
  ConsumerState<_AddMembersSheet> createState() => _AddMembersSheetState();
}

class _AddMembersSheetState extends ConsumerState<_AddMembersSheet> {
  final _controller = TextEditingController();
  final Set<String> _selected = {};
  Timer? _debounce;
  bool _saving = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(_pickerSearchProvider.notifier).state = value.trim();
    });
  }

  Future<void> _save() async {
    if (_selected.isEmpty) return;
    setState(() => _saving = true);
    try {
      final added = await ref
          .read(customersRepositoryProvider)
          .addCustomersToGroup(widget.groupId, _selected.toList());
      if (mounted) Navigator.pop(context, added);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(_pickerResultsProvider);
    return SafeArea(
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.75,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('Add customers',
                          style: AppTypography.display(size: 20)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: TextField(
                  controller: _controller,
                  onChanged: _onChanged,
                  decoration: const InputDecoration(
                    hintText: 'Search by name or phone',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                ),
              ),
              Expanded(
                child: AsyncValueView<Paginated<Customer>>(
                  value: results,
                  onRetry: () => ref.invalidate(_pickerResultsProvider),
                  loading: const Padding(
                    padding: EdgeInsets.all(20),
                    child: SkeletonLines(lines: 5),
                  ),
                  isEmpty: (d) => d.items.isEmpty,
                  empty: const EmptyState(
                    title: 'No customers',
                    message: 'No customers match your search.',
                    icon: Icons.people_outline_rounded,
                  ),
                  data: (page) => ListView.builder(
                    padding: const EdgeInsets.only(bottom: 8),
                    itemCount: page.items.length,
                    itemBuilder: (_, i) {
                      final c = page.items[i];
                      final already = c.groupIds.contains(widget.groupId);
                      return CheckboxListTile(
                        value: already || _selected.contains(c.id),
                        onChanged: already
                            ? null
                            : (on) => setState(() {
                                  if (on == true) {
                                    _selected.add(c.id);
                                  } else {
                                    _selected.remove(c.id);
                                  }
                                }),
                        title: Text(c.name),
                        subtitle: Text(
                          already ? 'Already in this group' : c.phone,
                          style: const TextStyle(fontSize: 12),
                        ),
                        secondary: already
                            ? const Icon(Icons.check_circle_outline_rounded,
                                color: AppColors.sage500)
                            : null,
                        controlAffinity: ListTileControlAffinity.leading,
                        dense: true,
                      );
                    },
                  ),
                ),
              ),
              Container(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.cream100)),
                ),
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _selected.isEmpty
                            ? 'Select customers to add'
                            : '${_selected.length} selected',
                        style: const TextStyle(
                            fontSize: 13, color: AppColors.charcoal500),
                      ),
                    ),
                    FilledButton(
                      onPressed: _selected.isEmpty || _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.4, color: Colors.white))
                          : Text('Add ${_selected.length}'),
                    ),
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
