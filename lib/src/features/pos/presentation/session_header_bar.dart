import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/session.dart';
import '../../branches/data/branches_repository.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/online_order_alert_controller.dart';
import 'close_session_sheet.dart';

/// Slim bar pinned to the top of the POS register (both wide and narrow
/// layouts). Surfaces the active session — number, who opened it, live totals —
/// and, gated by the `pos.sessions.manage` privilege, a Close action that opens
/// the [CloseSessionSheet].
class SessionHeaderBar extends ConsumerWidget {
  const SessionHeaderBar({super.key, required this.session});

  final POSSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage = ref.watch(permissionsProvider).can('pos.sessions.manage');
    final settings = ref.watch(storeSettingsProvider).valueOrNull;
    final soundFeatureOn = settings?.posOnlineOrderSound ?? true;
    // Tenant toggle: hide the running session takings from the POS header so
    // cashiers don't see the accumulated total. Default shown.
    final showHeaderTotal = settings?.posShowSalesTotal ?? true;
    final alert = ref.watch(onlineOrderAlertControllerProvider);
    // Which branch this register's sales land in (multi-branch tenants only).
    final showBranch = ref.watch(isMultiBranchActiveProvider);
    final branch = ref.watch(currentBranchProvider);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: AppColors.cream200)),
      ),
      child: Row(
        children: [
          const Icon(Icons.point_of_sale_rounded,
              size: 18, color: AppColors.brand600),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Session ${session.sessionNumber}',
                  style: AppTypography.display(size: 15),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${session.openedBy?.name ?? '—'} · '
                  '${session.totalTransactions} sales',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (showBranch && branch != null) ...[
            const SizedBox(width: 8),
            StatusChip(branch.name,
                tone: StatusTone.brand, icon: Icons.storefront_rounded),
          ],
          if (showHeaderTotal) ...[
            const SizedBox(width: 8),
            MoneyText(session.totalSales, size: 15),
          ],
          if (soundFeatureOn) ...[
            const SizedBox(width: 4),
            IconButton(
              onPressed: () =>
                  ref.read(onlineOrderAlertControllerProvider.notifier).toggle(),
              icon: Icon(alert.enabled
                  ? Icons.volume_up_rounded
                  : Icons.volume_off_rounded),
              color: alert.enabled ? AppColors.brand600 : null,
              tooltip: alert.enabled
                  ? 'Order sound on — tap to mute'
                  : 'Order sound muted — tap to enable',
            ),
          ],
          if (canManage) ...[
            const SizedBox(width: 12),
            OutlinedButton.icon(
              onPressed: () => _openCloseSheet(context),
              icon: const Icon(Icons.lock_outline_rounded, size: 16),
              label: const Text('Close'),
            ),
          ],
        ],
      ),
    );
  }

  void _openCloseSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => CloseSessionSheet(session: session),
    );
  }
}
