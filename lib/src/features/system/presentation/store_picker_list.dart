import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/system_repository.dart';

/// Searchable list of every store on the platform — the "master" half of the
/// console's per-store master-detail sections (SMS wallets, Feature flags).
/// Selecting a store hands it to [onSelect]; the caller loads that store's data
/// with a per-request tenant override (no global "managing" change).
class ConsoleStoreList extends ConsumerStatefulWidget {
  const ConsoleStoreList({
    super.key,
    required this.onSelect,
    this.subtitle,
    this.trailing,
  });

  final ValueChanged<SystemTenant> onSelect;

  /// Row subtitle. Default: "slug · owner email".
  final String Function(SystemTenant)? subtitle;

  /// Row trailing widget. Default: a chevron.
  final Widget Function(SystemTenant)? trailing;

  @override
  ConsumerState<ConsoleStoreList> createState() => _ConsoleStoreListState();
}

class _ConsoleStoreListState extends ConsumerState<ConsoleStoreList> {
  String _search = '';
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350),
        () => mounted ? setState(() => _search = v.trim()) : null);
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(systemTenantsProvider(_search));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: TextField(
            onChanged: _onSearch,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search_rounded, size: 20),
              hintText: 'Search stores by name, slug or owner email',
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: results,
            onRetry: () => ref.invalidate(systemTenantsProvider(_search)),
            data: (page) => page.tenants.isEmpty
                ? const EmptyState(
                    title: 'No stores match',
                    message: 'Try a different search.',
                    icon: Icons.storefront_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    itemCount: page.tenants.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final t = page.tenants[i];
                      return ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 2),
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: AppColors.cream100,
                          child: Text(
                            t.name.isEmpty
                                ? '?'
                                : t.name.characters.first.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.charcoal700),
                          ),
                        ),
                        title: Text(t.name,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(
                            widget.subtitle?.call(t) ??
                                '${t.slug} · ${t.ownerEmail}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                        trailing: widget.trailing?.call(t) ??
                            const Icon(Icons.chevron_right_rounded,
                                color: AppColors.charcoal400),
                        onTap: () => widget.onSelect(t),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

/// A compact "← All stores" + store-name header for a detail view, with a
/// refresh action. Shared by the per-store detail pages.
class ConsoleDetailHeader extends StatelessWidget {
  const ConsoleDetailHeader({
    super.key,
    required this.store,
    required this.onBack,
    this.onRefresh,
  });

  final SystemTenant store;
  final VoidCallback onBack;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            TextButton.icon(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('All stores'),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.charcoal600,
                  padding: const EdgeInsets.symmetric(horizontal: 8)),
            ),
            const Spacer(),
            if (onRefresh != null)
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: onRefresh,
              ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: AppColors.brand600,
              child: Text(
                store.name.isEmpty
                    ? '?'
                    : store.name.characters.first.toUpperCase(),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 14),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(store.name,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700)),
                  // Only the parts we actually have — a store reached from a
                  // device search carries its slug but no owner email.
                  Text(
                      [store.slug, store.ownerEmail]
                          .where((s) => s.isNotEmpty)
                          .join(' · '),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
