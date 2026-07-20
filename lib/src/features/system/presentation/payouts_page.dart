import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../payouts/presentation/payout_settings_page.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

/// Payouts — a master-detail: list every store, tap to configure its automatic
/// momo payouts + platform fee. Same shape as Subscription; the editor
/// (`PayoutSettingsView`) is store-scoped, so opening a store starts a CONSOLE
/// session for it and "All stores" returns to the list.
class PayoutsPage extends ConsumerStatefulWidget {
  const PayoutsPage({super.key});

  @override
  ConsumerState<PayoutsPage> createState() => _PayoutsPageState();
}

class _PayoutsPageState extends ConsumerState<PayoutsPage> {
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

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    if (acting != null) {
      return ConsolePage(
        title: 'Payouts',
        subtitle: 'Automatic momo payouts and the platform fee.',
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
            const Expanded(
                child: PayoutSettingsView(showPlatformControls: true)),
          ],
        ),
      );
    }

    final stats = ref.watch(systemStatsProvider).valueOrNull;
    return ConsolePage(
      title: 'Payouts',
      subtitle: 'Pick a store to set up its automatic momo payouts.',
      child: Column(
        children: [
          if (stats != null)
            ConsoleStatRow([
              ConsoleStat(
                  label: 'Pending',
                  value: Formatters.money(stats.payoutPending),
                  accent: AppColors.warning),
              ConsoleStat(
                  label: 'Paid out',
                  value: Formatters.money(stats.payoutLifetimePaid),
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'Awaiting payout',
                  value: '${stats.storesWithPending} '
                      '${stats.storesWithPending == 1 ? 'store' : 'stores'}'),
            ]),
          Expanded(
            child: ConsoleStoreList(
              onSelect: _busy ? (_) {} : _open,
              subtitle: (t) =>
                  'Pending ${Formatters.money(t.payoutPending)} · '
                  'Paid ${Formatters.money(t.payoutLifetimePaid)}',
            ),
          ),
        ],
      ),
    );
  }
}
