import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';

/// The console's home: every store on the platform with its billing state —
/// the cross-tenant subscription overview (chips derive from the SAME pure
/// state function as enforcement, so they can never disagree).
///
///  - tap a row → manage that store (console pick; per-store tabs light up)
///  - "Log in as" → full support session inside their app
class StoresTab extends ConsumerStatefulWidget {
  const StoresTab({super.key});

  @override
  ConsumerState<StoresTab> createState() => _StoresTabState();
}

class _StoresTabState extends ConsumerState<StoresTab> {
  String _search = '';
  Timer? _debounce;
  bool _busy = false;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _search = value.trim());
    });
  }

  StatusTone _toneFor(SystemTenant t) => switch (t.billingStateLabel) {
        'Blocked' => StatusTone.danger,
        'In grace' => StatusTone.warning,
        'Renewal due' => StatusTone.warning,
        'Active' => StatusTone.success,
        _ => StatusTone.neutral,
      };

  Future<void> _runAction(
    SystemTenant t,
    Future<void> Function() action,
    String doneMessage,
  ) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(systemTenantsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(doneMessage)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$e'), backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Suspension locks the store's staff out, so it wants a reason on record.
  Future<void> _suspend(SystemTenant t) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Suspend ${t.name}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Staff of this store will no longer be able to sign in, and its '
              'app is blocked until it is reactivated. The reason is stored on '
              'the store and in the platform audit.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Reason',
                hintText: 'e.g. Repeated chargebacks — pending review',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Suspend store'),
          ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    if (reason.length < 3) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('A short reason is required to suspend a store'),
          backgroundColor: AppColors.danger));
      return;
    }
    await _runAction(
      t,
      () => ref.read(systemRepositoryProvider).suspendTenant(t.id, reason),
      '${t.name} suspended',
    );
  }

  Future<void> _confirmAnd(
    SystemTenant t, {
    required String title,
    required String message,
    required String confirmLabel,
    required Future<void> Function() action,
    required String doneMessage,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message,
            style:
                const TextStyle(fontSize: 13.5, color: AppColors.charcoal600)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _runAction(t, action, doneMessage);
  }

  Future<void> _manage(SystemTenant t) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(t, mode: 'CONSOLE');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
            SnackBar(content: Text('Now managing ${t.name}')));
      // Land the operator on the store's Subscription editor — the most
      // common reason to drill into a store from this list.
      context.go('/system/subscription');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not select store: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    final results = ref.watch(systemTenantsProvider(_search));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: _onSearch,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                    hintText: 'Search stores by name, slug or owner email',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () => ref.invalidate(systemTenantsProvider),
              ),
            ],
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
                    itemBuilder: (context, i) {
                      final t = page.tenants[i];
                      final isCurrent = acting?.tenantId == t.id;
                      final expiry = t.billingExpiresAt;
                      final identityBits = [
                        t.slug,
                        t.ownerEmail,
                        if (t.billingMode != null && expiry != null)
                          '${t.billingMode == 'TRIAL' ? 'Trial ends' : 'Subscription ends'} '
                              '${Formatters.date(expiry)}'
                              '${t.billingDaysLeft != null ? ' (${t.billingDaysLeft}d)' : ''}'
                        else if (!t.billingConfigured)
                          'No billing line set',
                      ];
                      final statBits = [
                        '${t.userCount} ${t.userCount == 1 ? 'user' : 'users'}',
                        '${t.productCount} ${t.productCount == 1 ? 'product' : 'products'}',
                        '${t.branchCount} ${t.branchCount == 1 ? 'branch' : 'branches'}',
                        t.lastActivityAt != null
                            ? 'Last active ${Formatters.smartDate(t.lastActivityAt!)}'
                            : 'Never active',
                      ];
                      return ListTile(
                        dense: false,
                        isThreeLine: true,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 4),
                        enabled: !_busy,
                        selected: isCurrent,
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
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(t.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            const SizedBox(width: 8),
                            StatusChip(t.billingStateLabel,
                                tone: _toneFor(t)),
                            if (t.status != 'ACTIVE') ...[
                              const SizedBox(width: 6),
                              StatusChip(t.status,
                                  tone: t.status == 'TRIAL'
                                      ? StatusTone.info
                                      : StatusTone.danger),
                            ],
                            if (isCurrent) ...[
                              const SizedBox(width: 6),
                              const StatusChip('MANAGING',
                                  tone: StatusTone.brand),
                            ],
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 2),
                            Text(
                              identityBits.join(' · '),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              statBits.join('  ·  '),
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.mono(
                                  size: 11, color: AppColors.charcoal500),
                            ),
                          ],
                        ),
                        // Lifecycle actions (support login lives on its own
                        // page — Console → Support login).
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Store actions',
                          enabled: !_busy,
                          icon: const Icon(Icons.more_vert_rounded,
                              size: 20, color: AppColors.charcoal500),
                          onSelected: (action) => switch (action) {
                            'manage' => _manage(t),
                            'suspend' => _suspend(t),
                            'reactivate' => _confirmAnd(
                                t,
                                title: 'Reactivate ${t.name}?',
                                message:
                                    'Staff can sign in again and the store\'s '
                                    'app comes back immediately.',
                                confirmLabel: 'Reactivate',
                                action: () => ref
                                    .read(systemRepositoryProvider)
                                    .reactivateTenant(t.id),
                                doneMessage: '${t.name} reactivated',
                              ),
                            'activate' => _confirmAnd(
                                t,
                                title: 'End trial for ${t.name}?',
                                message:
                                    'The store\'s status becomes ACTIVE and '
                                    'the trial marker is cleared. Billing '
                                    'dates are managed on the Subscription '
                                    'page.',
                                confirmLabel: 'End trial',
                                action: () => ref
                                    .read(systemRepositoryProvider)
                                    .activateTenant(t.id),
                                doneMessage: '${t.name} is now ACTIVE',
                              ),
                            _ => null,
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: 'manage',
                              child: ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(Icons.tune_rounded, size: 19),
                                title: Text('Manage store'),
                              ),
                            ),
                            if (t.status == 'TRIAL')
                              const PopupMenuItem(
                                value: 'activate',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.verified_outlined,
                                      size: 19),
                                  title: Text('End trial (activate)'),
                                ),
                              ),
                            if (t.status == 'ACTIVE' || t.status == 'TRIAL')
                              const PopupMenuItem(
                                value: 'suspend',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.pause_circle_outlined,
                                      size: 19, color: AppColors.danger),
                                  title: Text('Suspend…',
                                      style: TextStyle(
                                          color: AppColors.danger)),
                                ),
                              ),
                            if (t.status == 'SUSPENDED')
                              const PopupMenuItem(
                                value: 'reactivate',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                      Icons.play_circle_outline_rounded,
                                      size: 19,
                                      color: AppColors.success),
                                  title: Text('Reactivate'),
                                ),
                              ),
                          ],
                        ),
                        onTap:
                            _busy || isCurrent ? null : () => _manage(t),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
