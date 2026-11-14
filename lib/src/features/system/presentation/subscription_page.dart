import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'grace_reminders_view.dart';
import 'store_picker_list.dart';
import 'subscription_admin_view.dart';
import 'subscription_payments_view.dart';
import 'subscription_reports_view.dart';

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

  /// Stores (the per-store billing lines) | Payments (every subscription
  /// payment across every store, with proof attached) | Reminders (the
  /// platform-wide grace-period SMS). All three are "subscription", so they
  /// live behind one nav item rather than adding a console section — and the
  /// RBAC catalog already maps /system/subscription/* to the `subscription`
  /// staff grant.
  int _tab = 0;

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
        'On extension' => StatusTone.warning,
        'In grace' => StatusTone.warning,
        'Renewal due' => StatusTone.warning,
        'Active' => StatusTone.success,
        _ => StatusTone.neutral,
      };

  String _subtitle(SystemTenant t) {
    if (!t.billingConfigured) return 'No billing line set';
    // On credit: what matters is how long they have, and what they owe.
    if (t.billingOnExtension) {
      final parts = <String>['Unpaid'];
      if (t.billingOwedFrom != null) {
        parts.add('since ${Formatters.date(t.billingOwedFrom!)}');
      }
      if (t.billingOwed != null && t.billingOwed! > 0) {
        parts.add('owes ${Formatters.money(t.billingOwed!)}');
      }
      if (t.billingExtensionUntil != null) {
        parts.add('extended to ${Formatters.date(t.billingExtensionUntil!)}');
      }
      return parts.join(' · ');
    }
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
      subtitle: switch (_tab) {
        0 => 'Every store and its plan. Pick one to set its billing line.',
        1 => 'Every subscription payment, from every store — with the proof '
            'behind it and the subscription it extended.',
        2 => 'MRR, ARR, what is at risk, and what was actually collected — by '
            'month, by store, by method.',
        _ => 'Chase the stores whose plan has ended, before their access pauses.',
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                      value: 0,
                      label: Text('Stores'),
                      icon: Icon(Icons.storefront_outlined, size: 16)),
                  ButtonSegment(
                      value: 1,
                      label: Text('Payments'),
                      icon: Icon(Icons.payments_outlined, size: 16)),
                  ButtonSegment(
                      value: 2,
                      label: Text('Reports'),
                      icon: Icon(Icons.insights_outlined, size: 16)),
                  ButtonSegment(
                      value: 3,
                      label: Text('Reminders'),
                      icon: Icon(Icons.sms_outlined, size: 16)),
                ],
                selected: {_tab},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() => _tab = v.first),
                style: const ButtonStyle(
                    visualDensity: VisualDensity.compact),
              ),
            ),
          ),
          if (_tab == 1) const Expanded(child: SubscriptionPaymentsView()),
          if (_tab == 2) const Expanded(child: SubscriptionReportsView()),
          if (_tab == 3) const Expanded(child: GraceRemindersView()),
          if (_tab == 0) ...
          [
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
              // Stores working on credit — and the money that has not come in.
              if (stats.onExtension > 0)
                ConsoleStat(
                    label: 'On extension',
                    value: stats.owedOnExtension > 0
                        ? '${stats.onExtension} · ${Formatters.money(stats.owedOnExtension)}'
                        : '${stats.onExtension}',
                    accent: AppColors.warning),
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
        ],
      ),
    );
  }
}
