import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../application/sync_controller.dart';

/// Compact connectivity/sync chip shown in the app chrome. Tapping it opens a
/// sheet with the pending count, last sync time, and a manual "Sync now".
class SyncStatusChip extends ConsumerWidget {
  const SyncStatusChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncControllerProvider);

    // Fully online and nothing queued → stay out of the way.
    if (s.isOnline && !s.syncing && !s.hasPending) {
      return const SizedBox.shrink();
    }

    final (icon, color, label) = !s.isOnline
        ? (Icons.cloud_off_rounded, AppColors.charcoal500, 'Offline')
        : s.syncing
            ? (Icons.sync_rounded, AppColors.brand600, 'Syncing…')
            : (Icons.cloud_upload_outlined, AppColors.warning,
                '${s.pendingCount} to sync');

    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => _showSheet(context, ref),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600, color: color)),
          ],
        ),
      ),
    );
  }

  void _showSheet(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _SyncSheet(),
    );
  }
}

class _SyncSheet extends ConsumerWidget {
  const _SyncSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncControllerProvider);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(s.isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                    color: s.isOnline ? AppColors.sage600 : AppColors.charcoal500),
                const SizedBox(width: 10),
                Text(s.isOnline ? 'Online' : 'Offline',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 12),
            _row('Pending to sync', s.pendingCount.toString()),
            if (s.lastSyncedAt != null)
              _row('Last synced', Formatters.dateTime(s.lastSyncedAt!)),
            if (s.lastError != null)
              _row('Last error', s.lastError!, color: AppColors.danger),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: s.isOnline && !s.syncing
                    ? () => ref.read(syncControllerProvider.notifier).flush()
                    : null,
                icon: s.syncing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.2, color: Colors.white))
                    : const Icon(Icons.sync_rounded),
                label: Text(s.syncing ? 'Syncing…' : 'Sync now'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(color: AppColors.charcoal500)),
            Flexible(
              child: Text(value,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: color ?? AppColors.charcoal900)),
            ),
          ],
        ),
      );
}
