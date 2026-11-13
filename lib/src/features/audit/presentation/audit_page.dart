import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/audit_log.dart';
import '../../auth/application/auth_controller.dart';
import '../data/audit_repository.dart';
import '../../settings/presentation/settings_shell.dart';

const _categories = [
  'AUTH',
  'NAVIGATION',
  'SALES',
  'POS',
  'PRODUCTS',
  'CUSTOMERS',
  'SETTINGS',
  'DATA-MANAGEMENT',
  'USERS',
  'FINANCE',
];

class AuditPage extends ConsumerWidget {
  const AuditPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    if (!isAdmin) {
      return Scaffold(
        appBar: settingsAppBar('Audit log'),
        body: const Center(
          child: Text('Admins only.',
              style: TextStyle(color: AppColors.charcoal500)),
        ),
      );
    }

    final filter = ref.watch(auditFilterProvider);
    final logs = ref.watch(auditLogProvider);

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: const SettingsBackButton(),
        leadingWidth: SettingsBackButton.width,
        titleSpacing: 4,
        title: const Text('Audit log'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(auditLogProvider),
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 50,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('All'),
                    selected: filter.category == null,
                    onSelected: (_) => ref
                        .read(auditFilterProvider.notifier)
                        .state = filter.copyWith(page: 1, category: null),
                  ),
                ),
                for (final c in _categories)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(c),
                      selected: filter.category == c,
                      onSelected: (_) => ref
                          .read(auditFilterProvider.notifier)
                          .state = filter.copyWith(page: 1, category: c),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<Paginated<AuditEvent>>(
              value: logs,
              onRetry: () => ref.invalidate(auditLogProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No activity',
                message: 'User activity will appear here as it happens.',
                icon: Icons.history_rounded,
              ),
              data: (page) => Column(
                children: [
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: page.items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _AuditTile(event: page.items[i]),
                    ),
                  ),
                  _Pager(pagination: page.pagination, filter: filter),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

StatusTone _toneFor(String category) {
  switch (category) {
    case 'AUTH':
      return StatusTone.brand;
    case 'NAVIGATION':
      return StatusTone.neutral;
    case 'DATA-MANAGEMENT':
      return StatusTone.danger;
    default:
      return StatusTone.info;
  }
}

class _AuditTile extends StatelessWidget {
  const _AuditTile({required this.event});
  final AuditEvent event;

  @override
  Widget build(BuildContext context) {
    final path = event.details?['path']?.toString();
    return AppCard(
      onTap: () => showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => _AuditDetail(event: event),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  StatusChip(event.category, tone: _toneFor(event.category)),
                  const SizedBox(width: 6),
                  Text(event.action,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 4),
                Text(
                  '${event.userName ?? 'Unknown'}'
                  '${path != null ? ' · $path' : (event.entityId != null ? ' · ${event.entityId}' : '')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          if (event.createdAt != null)
            Text(Formatters.smartDate(event.createdAt!),
                style:
                    const TextStyle(fontSize: 11, color: AppColors.charcoal400)),
        ],
      ),
    );
  }
}

class _AuditDetail extends StatelessWidget {
  const _AuditDetail({required this.event});
  final AuditEvent event;

  @override
  Widget build(BuildContext context) {
    Widget row(String k, String? v) => v == null || v.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                    width: 90,
                    child: Text(k,
                        style: const TextStyle(color: AppColors.charcoal500))),
                Expanded(
                    child: Text(v,
                        style: const TextStyle(fontWeight: FontWeight.w500))),
              ],
            ),
          );

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${event.category} · ${event.action}',
              style: AppTypography.display(size: 20)),
          const SizedBox(height: 12),
          row('User', event.userName),
          row('When',
              event.createdAt != null ? Formatters.dateTime(event.createdAt!) : null),
          row('Entity', event.entityId),
          row('IP', event.ipAddress),
          row('Path', event.details?['path']?.toString()),
          row('Method', event.details?['method']?.toString()),
        ],
      ),
    );
  }
}

class _Pager extends ConsumerWidget {
  const _Pager({required this.pagination, required this.filter});
  final Pagination pagination;
  final AuditFilter filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (pagination.totalPages <= 1) return const SizedBox.shrink();
    void go(int page) =>
        ref.read(auditFilterProvider.notifier).state = filter.copyWith(page: page);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: pagination.page > 1 ? () => go(pagination.page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
              label: const Text('Prev'),
            ),
            Text('Page ${pagination.page} of ${pagination.totalPages}',
                style: const TextStyle(color: AppColors.charcoal500)),
            TextButton(
              onPressed: pagination.hasMore ? () => go(pagination.page + 1) : null,
              child: Row(children: const [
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
