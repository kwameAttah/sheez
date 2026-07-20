import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';

/// Console header chip showing which tenant the console is targeting —
/// "This store" (the operator's own) or the acting tenant — and opening the
/// cross-tenant picker on tap. Every per-tenant console tab (flags,
/// subscription, wallet, payouts…) follows the selection automatically because
/// the acting tenant rides the `x-acting-tenant` header on the shared ApiClient.
class TenantPickerChip extends ConsumerWidget {
  const TenantPickerChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    return ActionChip(
      avatar: Icon(
        acting == null ? Icons.storefront_outlined : Icons.support_agent_rounded,
        size: 16,
        color: acting == null ? AppColors.charcoal500 : Colors.white,
      ),
      backgroundColor:
          acting == null ? null : const Color(0xFFB45309), // matches the banner
      label: Text(
        // Platform staff belong to no store — until one is picked there is
        // nothing to show but the invitation.
        acting == null ? 'Choose store' : acting.name,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: acting == null ? AppColors.charcoal700 : Colors.white,
        ),
      ),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (_) => const TenantPickerDialog(),
      ),
    );
  }
}

/// Starts a full SUPPORT (impersonation) session on [tenant] and navigates
/// into their app. One click, no prompt — the Support-login page's standing
/// warning covers that everything is recorded, and every start/stop lands in
/// the platform audit regardless (mirrors the reference portal). Shared by the
/// Support-login page, the Stores rows and the picker dialog. Returns true
/// when a session was started.
Future<bool> startSupportSession(
  BuildContext context,
  WidgetRef ref,
  SystemTenant tenant,
) async {
  try {
    await ref
        .read(actingTenantControllerProvider.notifier)
        .start(tenant, mode: 'SUPPORT', reason: 'Support login from console');
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
            content:
                Text('Support session started — acting on ${tenant.name}')));
      GoRouter.of(context).go('/dashboard');
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not start support session: $e'),
          backgroundColor: AppColors.danger));
    }
    return false;
  }
}

class TenantPickerDialog extends ConsumerStatefulWidget {
  const TenantPickerDialog({super.key});

  @override
  ConsumerState<TenantPickerDialog> createState() =>
      _TenantPickerDialogState();
}

class _TenantPickerDialogState extends ConsumerState<TenantPickerDialog> {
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

  Future<void> _act(SystemTenant tenant,
      {required String mode, String? reason}) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(tenant, mode: mode, reason: reason);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
            content: Text(mode == 'SUPPORT'
                ? 'Support session started — acting on ${tenant.name}'
                : 'Console now targeting ${tenant.name}')));
      if (mode == 'SUPPORT') GoRouter.of(context).go('/dashboard');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not start session: $e'),
          backgroundColor: AppColors.danger));
    }
  }

  /// Full support session ("see what they see") — one click; the shared flow
  /// starts the session and navigates into the store's app.
  Future<void> _startSupport(SystemTenant tenant) async {
    setState(() => _busy = true);
    final ok = await startSupportSession(context, ref, tenant);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    final results = ref.watch(systemTenantsProvider(_search));

    return AlertDialog(
      title: const Text('Choose a store'),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      content: SizedBox(
        width: 480,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              autofocus: true,
              onChanged: _onSearch,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                hintText: 'Search by name, slug or owner email',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            if (acting != null)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.logout_rounded,
                    size: 20, color: AppColors.danger),
                title: const Text('Clear selected store',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('Stop managing ${acting.name}'),
                onTap: _busy
                    ? null
                    : () {
                        // Dismiss first, then end the session — stop() clears
                        // the client state even if the server call fails.
                        Navigator.of(context).pop();
                        ref
                            .read(actingTenantControllerProvider.notifier)
                            .stop();
                      },
              ),
            const Divider(height: 1),
            Expanded(
              child: results.when(
                loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(
                  child: Text('Could not load stores: $e',
                      style: const TextStyle(color: AppColors.danger)),
                ),
                data: (page) => page.tenants.isEmpty
                    ? const Center(
                        child: Text('No stores match',
                            style:
                                TextStyle(color: AppColors.charcoal500)))
                    : ListView.builder(
                        itemCount: page.tenants.length,
                        itemBuilder: (context, i) {
                          final t = page.tenants[i];
                          final isCurrent = acting?.tenantId == t.id;
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            enabled: !_busy,
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(t.name,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600)),
                                ),
                                const SizedBox(width: 8),
                                StatusChip(
                                  t.status,
                                  tone: switch (t.status) {
                                    'ACTIVE' => StatusTone.success,
                                    'TRIAL' => StatusTone.info,
                                    _ => StatusTone.danger,
                                  },
                                ),
                              ],
                            ),
                            subtitle: Text(
                              '${t.slug} · ${t.ownerEmail} · ${t.userCount} users',
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: IconButton(
                              tooltip: 'Open their app (support session)',
                              icon: const Icon(Icons.open_in_new_rounded,
                                  size: 18),
                              onPressed:
                                  _busy ? null : () => _startSupport(t),
                            ),
                            selected: isCurrent,
                            // Tap = target the CONSOLE at this tenant (stay here).
                            onTap: isCurrent
                                ? null
                                : () => _act(t, mode: 'CONSOLE'),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
