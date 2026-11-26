import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/branch.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../inventory/data/inventory_repository.dart';
import '../../pos/data/pos_repository.dart';
import '../../sales/data/sales_repository.dart';
import '../data/branches_repository.dart';

/// App-shell branch switcher. Renders only when multi-branch is enabled AND the
/// user can reach more than one active branch — single-location tenants never
/// see it. Selecting a branch updates the `x-branch-id` header and refreshes the
/// main branch-scoped views so the change is visible immediately.
class BranchSwitcher extends ConsumerWidget {
  const BranchSwitcher({super.key, this.compact = false});

  /// The phone app-bar uses the compact form (narrower label).
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(isMultiBranchActiveProvider)) return const SizedBox.shrink();

    final branches = ref.watch(activeBranchesProvider);
    final current = ref.watch(currentBranchProvider);

    void onSelect(Branch b) {
      if (b.id == current?.id) return;
      ref.read(activeBranchIdProvider.notifier).select(b.id);
      // Flush the resolved header onto the ApiClient before refetching so the
      // invalidated queries below go out with the new x-branch-id. The rest of
      // the app's data providers are autoDispose and refetch on navigation; we
      // eagerly refresh the surfaces likely on-screen when switching.
      ref.read(branchHeaderSyncProvider);
      ref.invalidate(dashboardStatsProvider);
      ref.invalidate(topProductsProvider);
      ref.invalidate(salesListProvider);
      ref.invalidate(currentSessionProvider);
      // Each branch's till has its own menu (categories limited to branches).
      ref.invalidate(posGroupProvider);
      ref.invalidate(posCategoryProvider);
      ref.invalidate(posCategoriesProvider);
      ref.invalidate(posCatalogProvider);
      ref.invalidate(posProductsProvider);
      ref.invalidate(stockLevelsProvider);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('Now viewing ${b.name}')));
    }

    return PopupMenuButton<Branch>(
      tooltip: 'Switch branch',
      position: PopupMenuPosition.under,
      onSelected: onSelect,
      itemBuilder: (_) => [
        for (final b in branches)
          PopupMenuItem<Branch>(
            value: b,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(b.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(b.code,
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.charcoal400)),
                    ],
                  ),
                ),
                if (b.id == current?.id)
                  const Icon(Icons.check_rounded,
                      size: 18, color: AppColors.sage600),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.cream50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.cream200),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.storefront_rounded,
                size: 16, color: AppColors.sage600),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 90 : 140),
              child: Text(
                current?.name ?? 'Branch',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal700),
              ),
            ),
            const Icon(Icons.expand_more_rounded,
                size: 18, color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }
}
