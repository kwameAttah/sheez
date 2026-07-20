import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';
import 'subscription_admin_view.dart';

/// Subscriptions — a master-detail: every store with its plan at a glance
/// (trial/subscription, end date, days left, renewal amount, state), then tap
/// to open the editor for that store.
///
/// The editor (`SubscriptionAdminView`) is store-scoped and reads the ACTING
/// tenant, so selecting a store starts a CONSOLE session for it (the picker
/// chip reflects the choice); "All stores" returns to the list.
class SubscriptionPage extends ConsumerStatefulWidget {
  const SubscriptionPage({super.key});

  @override
  ConsumerState<SubscriptionPage> createState() => _SubscriptionPageState();
}

class _SubscriptionPageState extends ConsumerState<SubscriptionPage> {
  bool _busy = false;

  Future<void> _open(SystemTenant t) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(t, mode: 'CONSOLE');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not open $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  StatusTone _tone(SystemTenant t) => switch (t.billingStateLabel) {
        'Blocked' => StatusTone.danger,
        'In grace' => StatusTone.warning,
        'Renewal due' => StatusTone.warning,
        'Active' => StatusTone.success,
        _ => StatusTone.neutral,
      };

  String _subtitle(SystemTenant t) {
    if (!t.billingConfigured) return 'No billing line set';
    final mode = t.billingMode == 'TRIAL' ? 'Trial' : 'Subscription';
    final parts = <String>[mode];
    if (t.billingExpiresAt != null) {
      parts.add('ends ${Formatters.date(t.billingExpiresAt!)}'
          '${t.billingDaysLeft != null ? ' (${t.billingDaysLeft}d)' : ''}');
    }
    final amount = t.billingRenewalAmount;
    if (amount != null && amount > 0) {
      parts.add('${Formatters.money(amount)}/'
          '${t.billingMinMonths ?? 1}mo');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    // A store is "open" for editing when a CONSOLE session is active. Show the
    // editor; otherwise the list.
    if (acting != null) {
      return ConsolePage(
        title: 'Subscription',
        subtitle: 'Set the trial or subscription line, and record payments.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      ref.read(actingTenantControllerProvider.notifier).stop(),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('All stores'),
                  style: TextButton.styleFrom(
                      foregroundColor: AppColors.charcoal600,
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                ),
              ),
            ),
            const Expanded(child: SubscriptionAdminView()),
          ],
        ),
      );
    }

    final stats = ref.watch(systemStatsProvider).valueOrNull;
    return ConsolePage(
      title: 'Subscription',
      subtitle: 'Every store and its plan. Pick one to set its billing line.',
      child: Column(
        children: [
          if (stats != null)
            ConsoleStatRow([
              ConsoleStat(
                  label: 'On subscription',
                  value: '${stats.onSubscription}',
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'On trial',
                  value: '${stats.onTrial}',
                  accent: AppColors.info),
              ConsoleStat(
                  label: 'Need attention',
                  value: '${stats.needsAttention}',
                  accent: stats.needsAttention > 0
                      ? AppColors.danger
                      : AppColors.charcoal500),
              ConsoleStat(
                  label: 'Monthly value',
                  value: Formatters.money(stats.monthlyValue),
                  accent: AppColors.brand600),
            ]),
          Expanded(
            child: ConsoleStoreList(
              onSelect: _busy ? (_) {} : _open,
              subtitle: _subtitle,
              trailing: (t) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatusChip(t.billingStateLabel, tone: _tone(t)),
                  const SizedBox(width: 6),
                  const Icon(Icons.chevron_right_rounded,
                      color: AppColors.charcoal400),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
