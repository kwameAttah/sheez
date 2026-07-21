import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/customer.dart';
import '../../roles/data/roles_repository.dart';
import '../data/customers_repository.dart';

/// The customer trash: everything soft-deleted from the Customers page.
///
/// A deleted customer is moved out of the live collection, so it disappears
/// from the list, POS lookup, SMS audiences and reports — but it keeps its id
/// and its addresses, so **Restore** brings it back with its order history
/// intact. Permanent deletion ("Delete forever" / "Empty trash") is ADMIN-only
/// and unrecoverable — the server enforces both.
class DeletedCustomersPage extends ConsumerStatefulWidget {
  const DeletedCustomersPage({super.key});

  @override
  ConsumerState<DeletedCustomersPage> createState() =>
      _DeletedCustomersPageState();
}

class _DeletedCustomersPageState extends ConsumerState<DeletedCustomersPage> {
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
      ref.read(deletedCustomerSearchProvider.notifier).state = value.trim();
      ref.read(deletedCustomerPageProvider.notifier).state = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = ref.watch(permissionsProvider).isAdmin;
    final deleted = ref.watch(deletedCustomersProvider);
    final total = deleted.valueOrNull?.pagination.total ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Recently deleted'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/customers'),
        ),
        actions: [
          if (isAdmin && total > 0)
            TextButton.icon(
              onPressed: () => _emptyTrash(context, total),
              icon: const Icon(Icons.delete_forever_rounded,
                  size: 18, color: AppColors.danger),
              label: const Text('Empty trash',
                  style: TextStyle(color: AppColors.danger)),
            ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: TextField(
                    controller: _controller,
                    onChanged: _onChanged,
                    decoration: const InputDecoration(
                      hintText: 'Search deleted customers',
                      prefixIcon: Icon(Icons.search_rounded),
                    ),
                  ),
                ),
                Expanded(
                  child: AsyncValueView<Paginated<DeletedCustomer>>(
                    value: deleted,
                    onRetry: () => ref.invalidate(deletedCustomersProvider),
                    isEmpty: (d) => d.items.isEmpty,
                    empty: EmptyState(
                      title: 'Trash is empty',
                      message: ref.watch(deletedCustomerSearchProvider).isNotEmpty
                          ? 'No deleted customers match your search.'
                          : 'Customers you delete land here and can be restored.',
                      icon: Icons.delete_outline_rounded,
                    ),
                    data: (page) => ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                      itemCount: page.items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _DeletedTile(
                        customer: page.items[i],
                        isAdmin: isAdmin,
                      ),
                    ),
                  ),
                ),
                const _Pager(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _emptyTrash(BuildContext context, int total) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Empty trash?'),
        content: Text(
          'Permanently delete $total ${total == 1 ? 'customer' : 'customers'}. '
          'This cannot be undone — they can no longer be restored.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(customersRepositoryProvider).emptyTrash();
      ref.invalidate(deletedCustomersProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

class _DeletedTile extends ConsumerStatefulWidget {
  const _DeletedTile({required this.customer, required this.isAdmin});
  final DeletedCustomer customer;
  final bool isAdmin;

  @override
  ConsumerState<_DeletedTile> createState() => _DeletedTileState();
}

class _DeletedTileState extends ConsumerState<_DeletedTile> {
  bool _busy = false;

  Future<void> _restore() async {
    setState(() => _busy = true);
    try {
      final restored =
          await ref.read(customersRepositoryProvider).restore(widget.customer.id);
      ref.invalidate(deletedCustomersProvider);
      ref.invalidate(customersListProvider);
      ref.invalidate(customerStatsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${restored.name} restored.')),
        );
      }
    } on ApiException catch (e) {
      // 409 when the phone number was re-used by a live customer meanwhile.
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _purge() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete forever?'),
        content: Text(
          '"${widget.customer.name}" will be gone for good and can no longer '
          'be restored.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await ref.read(customersRepositoryProvider).purgeDeleted(widget.customer.id);
      ref.invalidate(deletedCustomersProvider);
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.customer;
    final deletedAt = c.deletedAt;
    final meta = [
      if (deletedAt != null) 'Deleted ${Formatters.smartDate(deletedAt)}',
      if (c.deletedBy != null) 'by ${c.deletedBy}',
      if (c.totalOrders > 0)
        '${c.totalOrders} ${c.totalOrders == 1 ? 'order' : 'orders'} · ${Formatters.money(c.totalSpent)}',
    ].join(' · ');

    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          const CircleAvatar(
            backgroundColor: AppColors.cream100,
            child: Icon(Icons.person_off_outlined,
                size: 18, color: AppColors.charcoal400),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(c.phone,
                    style: const TextStyle(
                        fontSize: 13, color: AppColors.charcoal500)),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(meta,
                      style: const TextStyle(
                          fontSize: 11.5, color: AppColors.charcoal400)),
                ],
              ],
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            )
          else ...[
            TextButton.icon(
              onPressed: _restore,
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restore'),
            ),
            if (widget.isAdmin)
              IconButton(
                tooltip: 'Delete forever',
                onPressed: _purge,
                icon: const Icon(Icons.delete_forever_rounded,
                    color: AppColors.danger),
              ),
          ],
        ],
      ),
    );
  }
}

/// Prev/Next pager, mirroring the live customer list's.
class _Pager extends ConsumerWidget {
  const _Pager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(deletedCustomersProvider).maybeWhen(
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
                      'Page ${pag.page} of ${pag.totalPages} · ${pag.total} deleted',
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
                                  .read(deletedCustomerPageProvider.notifier)
                                  .state = pag.page - 1,
                          icon: const Icon(Icons.chevron_left_rounded, size: 18),
                          label: const Text('Prev'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: !pag.hasMore
                              ? null
                              : () => ref
                                  .read(deletedCustomerPageProvider.notifier)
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
