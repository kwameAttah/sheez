import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';

/// Categories the platform audit writes (see server AuditCategory). Kept as
/// strings so unknown/legacy categories still render + filter.
const _auditCategories = [
  'PLATFORM_CONFIG',
  'IMPERSONATION',
  'SUBSCRIPTION',
  'FEATURE',
  'WALLET',
  'API_KEY',
  'TENANT',
  'BILLING',
  'SUPER_ADMIN',
];

final _auditCategoryFilterProvider = StateProvider<String>((_) => '');
final _auditPageProvider = StateProvider<int>((_) => 1);
final _auditTenantOnlyProvider = StateProvider<bool>((_) => false);

/// Platform audit viewer — the top-level `platform_audit_logs`, newest first.
/// Shows rows from BOTH eras (the retired hirobase portal and the in-app
/// console); "This tenant only" scopes to the tenant the console is targeting.
class PlatformAuditTab extends ConsumerWidget {
  const PlatformAuditTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final category = ref.watch(_auditCategoryFilterProvider);
    final page = ref.watch(_auditPageProvider);
    final tenantOnly = ref.watch(_auditTenantOnlyProvider);
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    final filter = (
      category: category,
      tenantId: tenantOnly ? (acting?.tenantId ?? '') : '',
      page: page,
    );
    final logs = ref.watch(platformAuditProvider(filter));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: const Text('All'),
                        selected: category.isEmpty,
                        onSelected: (_) {
                          ref.read(_auditCategoryFilterProvider.notifier).state = '';
                          ref.read(_auditPageProvider.notifier).state = 1;
                        },
                      ),
                      for (final c in _auditCategories) ...[
                        const SizedBox(width: 6),
                        ChoiceChip(
                          label: Text(c,
                              style: const TextStyle(fontSize: 11.5)),
                          selected: category == c,
                          onSelected: (_) {
                            ref
                                .read(_auditCategoryFilterProvider.notifier)
                                .state = c;
                            ref.read(_auditPageProvider.notifier).state = 1;
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text(acting == null
                    ? 'This store only'
                    : 'Only ${acting.name}'),
                selected: tenantOnly,
                onSelected: acting == null && !tenantOnly
                    // Without an acting tenant there is no picked tenant to
                    // scope to — the toggle would filter on '' (no-op).
                    ? null
                    : (v) {
                        ref.read(_auditTenantOnlyProvider.notifier).state = v;
                        ref.read(_auditPageProvider.notifier).state = 1;
                      },
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () => ref.invalidate(platformAuditProvider),
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: logs,
            onRetry: () => ref.invalidate(platformAuditProvider(filter)),
            data: (result) => result.logs.isEmpty
                ? const EmptyState(
                    title: 'No audit entries',
                    message: 'Platform actions will appear here.',
                    icon: Icons.history_rounded,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    itemCount:
                        result.logs.length + (result.pagination.hasMore ? 1 : 0),
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      if (i == result.logs.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: OutlinedButton(
                              onPressed: () => ref
                                  .read(_auditPageProvider.notifier)
                                  .state = page + 1,
                              child: Text(
                                  'Older entries (page ${page + 1} of ${result.pagination.totalPages})'),
                            ),
                          ),
                        );
                      }
                      return _AuditRow(entry: result.logs[i]);
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _AuditRow extends StatelessWidget {
  const _AuditRow({required this.entry});

  final PlatformAuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final hasDetails = entry.previousValue != null || entry.newValue != null;
    final subtitle = [
      if (entry.actorEmail != null) entry.actorEmail!,
      if (entry.tenantName != null) entry.tenantName!,
      if (entry.createdAt != null) Formatters.dateTime(entry.createdAt!),
    ].join(' · ');

    final title = Row(
      children: [
        StatusChip(
          entry.category,
          tone: switch (entry.category) {
            'IMPERSONATION' => StatusTone.warning,
            'WALLET' || 'BILLING' || 'SUBSCRIPTION' => StatusTone.brand,
            'API_KEY' => StatusTone.info,
            _ => StatusTone.neutral,
          },
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(entry.action,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
        ),
      ],
    );

    if (!hasDetails) {
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: Text(subtitle,
            style:
                const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
      );
    }

    return ExpansionTile(
      dense: true,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(left: 8, bottom: 12),
      title: title,
      subtitle: Text(subtitle,
          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
      children: [
        if (entry.previousValue != null)
          _jsonBlock('Before', entry.previousValue),
        if (entry.newValue != null) _jsonBlock('After', entry.newValue),
      ],
    );
  }

  Widget _jsonBlock(String label, Object? value) {
    String pretty;
    try {
      pretty = const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      pretty = value.toString();
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal500)),
            const SizedBox(height: 2),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                pretty,
                style: const TextStyle(
                    fontSize: 11.5, fontFamily: 'monospace', height: 1.4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
