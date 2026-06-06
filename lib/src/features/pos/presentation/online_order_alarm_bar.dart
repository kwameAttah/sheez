import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../auth/application/auth_controller.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/online_order_alert_controller.dart';
import '../data/online_orders_repository.dart';
import 'online_orders_view.dart';

/// App-wide host for the new-online-order alarm. Mounted in [AppShell] so it
/// rides on every authenticated screen, it does two jobs:
///
///  - **Keeps the order poller alive everywhere.** While the user is signed in,
///    has `pos.access`, and the store's `posOnlineOrderSound` is on, it watches
///    [onlineOrdersProvider] (the same instance the POS screen uses) so new
///    orders are detected even when the cashier is away from the register.
///  - **Shows the ringing banner.** When the alarm is active it renders a red
///    "New online order" bar; tapping it jumps to the POS Online Orders tab
///    (which silences the alarm), and "Stop" silences it in place.
///
/// Renders nothing (and does not poll) when the feature is off or the user lacks
/// POS access.
class OnlineOrderAlarmBar extends ConsumerWidget {
  const OnlineOrderAlarmBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loggedIn =
        ref.watch(authControllerProvider).valueOrNull?.isAuthenticated ?? false;
    final canPos = ref.watch(permissionsProvider).can('pos.access');
    final soundOn =
        ref.watch(storeSettingsProvider).valueOrNull?.posOnlineOrderSound ??
            true;
    final active = loggedIn && canPos && soundOn;

    // Keep the poller alive app-wide (only while the feature is usable).
    if (active) {
      ref.watch(onlineOrdersProvider);
    }

    final ringing = ref.watch(onlineOrderAlertControllerProvider).alarmActive;
    if (!active || !ringing) return const SizedBox.shrink();

    void stop() =>
        ref.read(onlineOrderAlertControllerProvider.notifier).acknowledge();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          stop();
          ref.read(posViewProvider.notifier).state = PosView.onlineOrders;
          context.go('/pos');
        },
        child: Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.danger.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              const Icon(Icons.notifications_active_rounded,
                  color: AppColors.danger),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('New online order — tap to view',
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: AppColors.danger)),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                onPressed: stop,
                child: const Text('Stop'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
