import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/stat_card.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/customer.dart';
import '../../roles/data/roles_repository.dart';
import '../data/customers_repository.dart';
import '../import/presentation/import_sheet.dart';

class CustomersPage extends ConsumerStatefulWidget {
  const CustomersPage({super.key});

  @override
  ConsumerState<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends ConsumerState<CustomersPage> {
  final _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(customerSearchProvider.notifier).state = value.trim();
      ref.read(customerPageProvider.notifier).state = 1; // back to first page
    });
  }

  /// Enter or leave multi-select. Leaving always clears the current selection so
  /// a stale set can't linger behind the (hidden) checkboxes.
  void _toggleSelectionMode(bool on) {
    ref.read(customerSelectionModeProvider.notifier).state = on;
    if (!on) ref.read(customerSelectionProvider.notifier).state = const {};
  }

  @override
  Widget build(BuildContext context) {
    final selectionMode = ref.watch(customerSelectionModeProvider);
    final canDelete = ref.watch(permissionsProvider).can('customers.delete');
    return Scaffold(
      floatingActionButton: selectionMode
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _edit(context),
              icon: const Icon(Icons.person_add_alt_rounded),
              label: const Text('Customer'),
            ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final isPhone = c.maxWidth < 720;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 12, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text('Customers',
                                style: AppTypography.display(size: 26)),
                          ),
                          IconButton(
                            tooltip: selectionMode
                                ? 'Cancel selection'
                                : 'Select multiple',
                            icon: Icon(selectionMode
                                ? Icons.close_rounded
                                : Icons.checklist_rounded),
                            onPressed: () => _toggleSelectionMode(!selectionMode),
                          ),
                          if (!selectionMode) ...[
                            IconButton(
                              tooltip: 'Customer groups',
                              icon: const Icon(Icons.sell_outlined),
                              onPressed: () => context.push('/customers/groups'),
                            ),
                            IconButton(
                              tooltip: 'Bulk import',
                              icon: const Icon(Icons.upload_file_rounded),
                              onPressed: () => showCustomerImportSheet(context),
                            ),
                            if (canDelete)
                              IconButton(
                                tooltip: 'Recently deleted',
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: () =>
                                    context.push('/customers/deleted'),
                              ),
                          ],
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                      child: const _StatsRow(),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: _FiltersRow(
                        controller: _controller,
                        onChanged: _onChanged,
                        isPhone: isPhone,
                      ),
                    ),
                    Expanded(
                      child: _CustomerList(
                        onTap: (c) => _showProfile(context, c),
                      ),
                    ),
                    const _SelectionBar(),
                    const _Pager(),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showProfile(BuildContext context, Customer customer) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CustomerSheet(
        customer: customer,
        onEdit: () {
          Navigator.pop(context);
          _edit(context, existing: customer);
        },
        onDelete: () {
          Navigator.pop(context);
          _delete(context, customer);
        },
      ),
    );
  }

  /// Soft delete with an inline undo. The record moves to the trash rather than
  /// being erased, so "Undo" (and the Recently deleted page) is just a restore.
  Future<void> _delete(BuildContext context, Customer customer) async {
    final hasHistory = customer.totalOrders > 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${customer.name}?'),
        content: Text(
          hasHistory
              ? 'They have ${customer.totalOrders} '
                  '${customer.totalOrders == 1 ? 'order' : 'orders'} '
                  '(${Formatters.money(customer.totalSpent)}). Past sales are kept, '
                  'but they leave the customer list, POS lookup and SMS audiences. '
                  'You can restore them from Recently deleted.'
              : 'They leave the customer list, POS lookup and SMS audiences. '
                  'You can restore them from Recently deleted.',
        ),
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
    if (confirmed != true || !context.mounted) return;

    final repo = ref.read(customersRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.delete(customer.id);
      if (!mounted) return;
      _refreshLists();
      messenger.showSnackBar(SnackBar(
        content: Text('${customer.name} deleted.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _restore(customer.id),
        ),
      ));
    } on ApiException catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _restore(String id) async {
    final repo = ref.read(customersRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.restore(id);
      if (!mounted) return;
      _refreshLists();
    } on ApiException catch (e) {
      // 409 when the number was re-used by a live customer in the meantime.
      if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  void _refreshLists() {
    ref.invalidate(customersListProvider);
    ref.invalidate(customerStatsProvider);
    ref.invalidate(deletedCustomersProvider);
  }

  Future<void> _edit(BuildContext context, {Customer? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CustomerEditor(existing: existing),
    );
  }
}

/// Total / Male / Female counts for the selected period. Responsive: a
/// horizontal carousel on small phones, a 3-up grid otherwise (mirrors the
/// dashboard stat row).
class _StatsRow extends ConsumerWidget {
  const _StatsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(customerStatsProvider);
    return AsyncValueView<CustomerStats>(
      value: stats,
      onRetry: () => ref.invalidate(customerStatsProvider),
      loading: const _StatsLoading(),
      data: (s) {
        final cards = <Widget>[
          StatCard(
            label: 'Total',
            value: Formatters.number(s.total),
            icon: Icons.people_alt_rounded,
            tone: AppColors.sage500,
          ),
          StatCard(
            label: 'Male',
            value: Formatters.number(s.male),
            icon: Icons.male_rounded,
            tone: AppColors.info,
          ),
          StatCard(
            label: 'Female',
            value: Formatters.number(s.female),
            icon: Icons.female_rounded,
            tone: AppColors.brand500,
          ),
        ];
        return LayoutBuilder(
          builder: (context, c) {
            if (c.maxWidth <= 560) {
              return SizedBox(
                height: 132,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.zero,
                  physics: const BouncingScrollPhysics(),
                  itemCount: cards.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => SizedBox(width: 150, child: cards[i]),
                ),
              );
            }
            return GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: c.maxWidth > 900 ? 2.2 : 1.7,
              children: cards,
            );
          },
        );
      },
    );
  }
}

class _StatsLoading extends StatelessWidget {
  const _StatsLoading();

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        childAspectRatio: 2.0,
        children: List.generate(
          3,
          (_) => Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.cream100),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Label'),
                Text('123', style: TextStyle(fontSize: 24)),
                Text('metric'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Search field + period selector. Stacks on phones, single row on wider
/// screens.
class _FiltersRow extends ConsumerWidget {
  const _FiltersRow({
    required this.controller,
    required this.onChanged,
    required this.isPhone,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final bool isPhone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(customerPeriodProvider);

    final search = TextField(
      controller: controller,
      onChanged: onChanged,
      decoration: const InputDecoration(
        hintText: 'Search by name or phone',
        prefixIcon: Icon(Icons.search_rounded),
      ),
    );

    final selector = SegmentedButton<CustomerPeriod>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: CustomerPeriod.all, label: Text('All')),
        ButtonSegment(value: CustomerPeriod.today, label: Text('Today')),
        ButtonSegment(value: CustomerPeriod.week, label: Text('Week')),
        ButtonSegment(value: CustomerPeriod.month, label: Text('Month')),
      ],
      selected: {period},
      onSelectionChanged: (s) {
        ref.read(customerPeriodProvider.notifier).state = s.first;
        ref.read(customerPageProvider.notifier).state = 1; // back to first page
      },
    );

    if (isPhone) {
      return Column(
        children: [
          search,
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: selector),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: search),
        const SizedBox(width: 12),
        selector,
      ],
    );
  }
}

class _CustomerList extends ConsumerWidget {
  const _CustomerList({required this.onTap});
  final void Function(Customer) onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customers = ref.watch(customersListProvider);
    final search = ref.watch(customerSearchProvider);
    final period = ref.watch(customerPeriodProvider);

    return AsyncValueView<Paginated<Customer>>(
      value: customers,
      onRetry: () => ref.invalidate(customersListProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: EmptyState(
        title: 'No customers',
        message: search.isNotEmpty
            ? 'No customers match your search.'
            : period != CustomerPeriod.all
                ? 'No customers added in this period.'
                : 'Add customers to track orders and loyalty.',
        icon: Icons.people_outline_rounded,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _CustomerTile(
          customer: page.items[i],
          onTap: () => onTap(page.items[i]),
        ),
      ),
    );
  }
}

/// Prev/Next pager + count line, fed by the list's pagination metadata.
class _Pager extends ConsumerWidget {
  const _Pager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customers = ref.watch(customersListProvider);
    return customers.maybeWhen(
      data: (page) {
        final pag = page.pagination;
        final showNav = pag.totalPages > 1;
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
                  'Page ${pag.page} of ${pag.totalPages} · ${pag.total} customers',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.charcoal500),
                ),
              ),
              if (showNav)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton.icon(
                      onPressed: pag.page <= 1
                          ? null
                          : () => ref.read(customerPageProvider.notifier).state =
                              pag.page - 1,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label: const Text('Prev'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: !pag.hasMore
                          ? null
                          : () => ref.read(customerPageProvider.notifier).state =
                              pag.page + 1,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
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

/// Contextual bar shown while multi-selecting: how many are picked, a shortcut
/// to select the whole page, and the bulk "Add to group" action. Hidden unless
/// selection mode is on.
class _SelectionBar extends ConsumerWidget {
  const _SelectionBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(customerSelectionModeProvider)) {
      return const SizedBox.shrink();
    }
    final count = ref.watch(customerSelectionProvider.select((s) => s.length));
    final canDelete = ref.watch(permissionsProvider).can('customers.delete');

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream100)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count == 0 ? 'None selected' : '$count selected',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(
            onPressed: () => _selectPage(ref),
            child: const Text('Select page'),
          ),
          if (canDelete)
            IconButton(
              tooltip: 'Delete selected',
              onPressed: count == 0 ? null : () => _deleteSelected(context, ref),
              icon: const Icon(Icons.delete_outline_rounded,
                  color: AppColors.danger),
            ),
          const SizedBox(width: 6),
          FilledButton.icon(
            onPressed: count == 0 ? null : () => _addToGroup(context, ref),
            icon: const Icon(Icons.sell_outlined, size: 18),
            label: const Text('Add to group'),
          ),
        ],
      ),
    );
  }

  /// Soft-delete every selected customer. Sent in chunks of 200 (the server's
  /// per-request cap) so a selection spanning many pages still goes through.
  Future<void> _deleteSelected(BuildContext context, WidgetRef ref) async {
    final ids = ref.read(customerSelectionProvider).toList();
    if (ids.isEmpty) return;
    final noun = ids.length == 1 ? 'customer' : 'customers';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${ids.length} $noun?'),
        content: Text(
          'They leave the customer list, POS lookup and SMS audiences — past '
          'sales are kept. You can restore them from Recently deleted.',
        ),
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
    if (ok != true || !context.mounted) return;

    final repo = ref.read(customersRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    try {
      var deleted = 0;
      for (var i = 0; i < ids.length; i += 200) {
        deleted += await repo
            .bulkDelete(ids.sublist(i, (i + 200).clamp(0, ids.length)));
      }
      ref.read(customerSelectionProvider.notifier).state = const {};
      ref.read(customerSelectionModeProvider.notifier).state = false;
      ref.invalidate(customersListProvider);
      ref.invalidate(customerStatsProvider);
      ref.invalidate(deletedCustomersProvider);
      messenger.showSnackBar(SnackBar(
        content: Text(
            'Deleted $deleted ${deleted == 1 ? 'customer' : 'customers'}.'),
        action: SnackBarAction(
          label: 'View trash',
          onPressed: () => context.push('/customers/deleted'),
        ),
      ));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  /// Add every customer on the current page to the selection.
  void _selectPage(WidgetRef ref) {
    final page = ref.read(customersListProvider).valueOrNull;
    if (page == null) return;
    ref.read(customerSelectionProvider.notifier).state = {
      ...ref.read(customerSelectionProvider),
      for (final c in page.items) c.id,
    };
  }

  Future<void> _addToGroup(BuildContext context, WidgetRef ref) async {
    final ids = ref.read(customerSelectionProvider);
    if (ids.isEmpty) return;
    final groupId = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _GroupPickerSheet(customerCount: ids.length),
    );
    if (groupId == null || !context.mounted) return;
    try {
      final added = await ref
          .read(customersRepositoryProvider)
          .addCustomersToGroup(groupId, ids.toList());
      ref.read(customerSelectionProvider.notifier).state = const {};
      ref.read(customerSelectionModeProvider.notifier).state = false;
      ref.invalidate(customersListProvider);
      ref.invalidate(customerGroupsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Added $added ${added == 1 ? 'customer' : 'customers'} to the group.',
            ),
          ),
        );
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

/// Bottom sheet to pick which group the selected customers join — an existing
/// group, or a new one created inline. Pops the chosen group id.
class _GroupPickerSheet extends ConsumerWidget {
  const _GroupPickerSheet({required this.customerCount});
  final int customerCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(customerGroupsProvider);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Add to group',
                          style: AppTypography.display(size: 20)),
                      const SizedBox(height: 2),
                      Text(
                        '$customerCount ${customerCount == 1 ? 'customer' : 'customers'} selected',
                        style: const TextStyle(
                            fontSize: 12.5, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.add_rounded, color: AppColors.brand600),
            title: const Text('New group',
                style: TextStyle(fontWeight: FontWeight.w600)),
            onTap: () => _createAndPick(context, ref),
          ),
          Flexible(
            child: groups.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(20),
                child: SkeletonLines(lines: 3),
              ),
              error: (_, __) => const Padding(
                padding: EdgeInsets.all(20),
                child: Text('Could not load groups.',
                    style: TextStyle(color: AppColors.danger)),
              ),
              data: (list) => list.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(20, 8, 20, 20),
                      child: Text(
                        'No groups yet — create one above.',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.charcoal500),
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 12),
                      children: [
                        for (final g in list)
                          ListTile(
                            leading: const Icon(Icons.sell_outlined,
                                color: AppColors.charcoal400),
                            title: Text(g.name),
                            subtitle: Text(
                              '${g.customerCount ?? 0} ${(g.customerCount ?? 0) == 1 ? 'member' : 'members'}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            onTap: () => Navigator.pop(context, g.id),
                          ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _createAndPick(BuildContext context, WidgetRef ref) async {
    final name = await _promptGroupName(context);
    if (name == null || name.trim().isEmpty || !context.mounted) return;
    try {
      final group = await ref
          .read(customersRepositoryProvider)
          .createGroup(name: name.trim());
      ref.invalidate(customerGroupsProvider);
      if (context.mounted) Navigator.pop(context, group.id);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

Future<String?> _promptGroupName(BuildContext context) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('New group'),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(labelText: 'Group name'),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, controller.text),
          child: const Text('Create'),
        ),
      ],
    ),
  );
}

class _CustomerTile extends ConsumerWidget {
  const _CustomerTile({required this.customer, required this.onTap});
  final Customer customer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectionMode = ref.watch(customerSelectionModeProvider);
    // Only re-render this tile when its own membership flips, not on every toggle.
    final selected = ref.watch(
        customerSelectionProvider.select((s) => s.contains(customer.id)));

    void toggle() {
      final next = {...ref.read(customerSelectionProvider)};
      if (!next.add(customer.id)) next.remove(customer.id);
      ref.read(customerSelectionProvider.notifier).state = next;
    }

    void enterSelectingThis() {
      ref.read(customerSelectionModeProvider.notifier).state = true;
      ref.read(customerSelectionProvider.notifier).state = {
        ...ref.read(customerSelectionProvider),
        customer.id,
      };
    }

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: selectionMode ? toggle : onTap,
      onLongPress: selectionMode ? null : enterSelectingThis,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? AppColors.brand50 : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: selected ? AppColors.brand500 : AppColors.cream100),
        ),
        child: Row(
          children: [
            if (selectionMode) ...[
              Checkbox(
                value: selected,
                onChanged: (_) => toggle(),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              const SizedBox(width: 6),
            ],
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
                Text('${customer.totalOrders} orders',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomerSheet extends ConsumerWidget {
  const _CustomerSheet({
    required this.customer,
    required this.onEdit,
    required this.onDelete,
  });
  final Customer customer;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canDelete = ref.watch(permissionsProvider).can('customers.delete');
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(customer.name, style: AppTypography.display(size: 22)),
              ),
              IconButton(
                  onPressed: onEdit, icon: const Icon(Icons.edit_outlined)),
              if (canDelete)
                IconButton(
                  tooltip: 'Delete customer',
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: AppColors.danger),
                ),
            ],
          ),
          Text(customer.phone, style: const TextStyle(color: AppColors.charcoal500)),
          if (customer.email != null) Text(customer.email!),
          const SizedBox(height: 8),
          Row(children: [
            Icon(
              customer.gender == 'FEMALE'
                  ? Icons.female_rounded
                  : customer.gender == 'MALE'
                      ? Icons.male_rounded
                      : Icons.person_outline_rounded,
              size: 16,
              color: AppColors.charcoal400,
            ),
            const SizedBox(width: 6),
            Text(customer.genderLabel,
                style: const TextStyle(color: AppColors.charcoal500)),
          ]),
          if (customer.defaultAddress != null) ...[
            const SizedBox(height: 8),
            Row(children: [
              const Icon(Icons.location_on_outlined,
                  size: 16, color: AppColors.charcoal400),
              const SizedBox(width: 6),
              Expanded(child: Text(customer.defaultAddress!)),
            ]),
          ],
          const Divider(height: 28),
          Row(
            children: [
              _stat('Orders', customer.totalOrders.toString()),
              _stat('Spent', Formatters.money(customer.totalSpent)),
              if (customer.lastOrderAt != null)
                _stat('Last order', Formatters.date(customer.lastOrderAt!)),
            ],
          ),
          const SizedBox(height: 4),
          _SmsConsentTile(customer: customer),
          const SizedBox(height: 12),
          _TierSelector(customer: customer),
        ],
      ),
    );
  }

  Widget _stat(String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: AppTypography.display(size: 18)),
            Text(label,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.charcoal500)),
          ],
        ),
      );
}

/// SMS marketing opt-in/opt-out switch on the customer detail sheet. Optimistic:
/// flips immediately, reverting and surfacing a snackbar if the call fails.
class _SmsConsentTile extends ConsumerStatefulWidget {
  const _SmsConsentTile({required this.customer});
  final Customer customer;

  @override
  ConsumerState<_SmsConsentTile> createState() => _SmsConsentTileState();
}

class _SmsConsentTileState extends ConsumerState<_SmsConsentTile> {
  late bool _optIn = widget.customer.smsOptIn;
  bool _saving = false;

  Future<void> _toggle(bool value) async {
    setState(() {
      _optIn = value;
      _saving = true;
    });
    try {
      await ref
          .read(customersRepositoryProvider)
          .setSmsConsent(widget.customer.id, value);
      ref.invalidate(customersListProvider);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _optIn = !value); // revert
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final optOutAt = widget.customer.smsOptOutAt;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: _optIn,
      onChanged: _saving ? null : _toggle,
      title: const Text('SMS marketing'),
      subtitle: Text(
        !_optIn && optOutAt != null
            ? 'Opted out on ${Formatters.date(optOutAt)}'
            : _optIn
                ? 'Receives marketing SMS'
                : 'Opted out of marketing SMS',
        style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
      ),
    );
  }
}

class _TierSelector extends ConsumerWidget {
  const _TierSelector({required this.customer});
  final Customer customer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tiers = ref.watch(customerTiersProvider);
    return tiers.maybeWhen(
      data: (list) => Wrap(
        spacing: 8,
        children: [
          for (final tier in list)
            ChoiceChip(
              label: Text(tier.name),
              selected: customer.tierName == tier.name,
              onSelected: (_) async {
                try {
                  await ref
                      .read(customersRepositoryProvider)
                      .setTier(customer.id, tier.id);
                  ref.invalidate(customersListProvider);
                  if (context.mounted) Navigator.pop(context);
                } on ApiException catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(e.message)));
                  }
                }
              },
            ),
        ],
      ),
      orElse: () => const SizedBox.shrink(),
    );
  }
}

/// Multi-select group chips for the customer editor, fed by
/// [customerGroupsProvider]. Renders nothing when the tenant has no groups.
class _GroupPicker extends ConsumerWidget {
  const _GroupPicker({required this.selected, required this.onToggle});
  final Set<String> selected;
  final void Function(String id, bool selected) onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(customerGroupsProvider);
    return groups.maybeWhen(
      data: (list) {
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 14),
            const Text('Groups',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.charcoal500)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final g in list)
                  FilterChip(
                    label: Text(g.name),
                    selected: selected.contains(g.id),
                    onSelected: (sel) => onToggle(g.id, sel),
                  ),
              ],
            ),
          ],
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}

class _CustomerEditor extends ConsumerStatefulWidget {
  const _CustomerEditor({this.existing});
  final Customer? existing;

  @override
  ConsumerState<_CustomerEditor> createState() => _CustomerEditorState();
}

class _CustomerEditorState extends ConsumerState<_CustomerEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _phone = TextEditingController(text: widget.existing?.phone ?? '');
  late final _email = TextEditingController(text: widget.existing?.email ?? '');
  late final _address =
      TextEditingController(text: widget.existing?.defaultAddress ?? '');
  late String? _gender = widget.existing?.gender;
  late final Set<String> _groupIds = {...?widget.existing?.groupIds};
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _phone, _email, _address]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _phone.text.trim().isEmpty) {
      setState(() => _error = 'Name and phone are required.');
      return;
    }
    if (_gender == null) {
      setState(() => _error = 'Please select a gender.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(customersRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.create(
          name: _name.text.trim(),
          phone: _phone.text.trim(),
          email: _email.text.trim(),
          defaultAddress: _address.text.trim(),
          gender: _gender,
          groupIds: _groupIds.toList(),
        );
      } else {
        await repo.update(widget.existing!.id, {
          'name': _name.text.trim(),
          'phone': _phone.text.trim(),
          'email': _email.text.trim(),
          'defaultAddress': _address.text.trim(),
          'gender': _gender,
          'groupIds': _groupIds.toList(),
        });
      }
      ref.invalidate(customersListProvider);
      ref.invalidate(customerStatsProvider);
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
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.existing == null ? 'New customer' : 'Edit customer',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 18),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 14),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Gender',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: AppColors.charcoal500)),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                emptySelectionAllowed: true,
                segments: const [
                  ButtonSegment(
                      value: 'MALE',
                      label: Text('Male'),
                      icon: Icon(Icons.male_rounded)),
                  ButtonSegment(
                      value: 'FEMALE',
                      label: Text('Female'),
                      icon: Icon(Icons.female_rounded)),
                ],
                selected: _gender == null ? <String>{} : {_gender!},
                onSelectionChanged: (s) =>
                    setState(() => _gender = s.isEmpty ? null : s.first),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone')),
            const SizedBox(height: 14),
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration:
                    const InputDecoration(labelText: 'Email (optional)')),
            const SizedBox(height: 14),
            TextField(
                controller: _address,
                decoration: const InputDecoration(
                    labelText: 'Default address (optional)')),
            _GroupPicker(
              selected: _groupIds,
              onToggle: (id, sel) => setState(() {
                if (sel) {
                  _groupIds.add(id);
                } else {
                  _groupIds.remove(id);
                }
              }),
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
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
