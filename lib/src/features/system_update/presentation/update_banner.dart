import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import '../system_update.dart';
import '../system_update_actions.dart';

/// Slim, app-wide bar offering an OPTIONAL update. Mounted next to
/// [OfflineBanner] so it spans every route. Mandatory updates are NOT shown
/// here — they take over the page via the `UpdateGate` blocking screen.
///
/// The "Update now" button is disabled while offline or mid-sync (the update
/// reloads the page; we don't yank a cashier away from unsynced work).
class UpdateBanner extends ConsumerStatefulWidget {
  const UpdateBanner({super.key});

  @override
  ConsumerState<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends ConsumerState<UpdateBanner> {
  bool _busy = false;

  Future<void> _update() async {
    setState(() => _busy = true);
    final outcome = await runAppUpdate(context,
        notReadyMessage: 'No update found yet. Please try again in a moment.');
    // On `reloading` the page is about to reload — keep the spinner until it
    // does; every other outcome was already surfaced as a SnackBar.
    if (outcome == UpdateOutcome.reloading) return;
    if (mounted) setState(() => _busy = false);
  }

  /// Full release notes in a dialog — the bar itself truncates to two lines.
  void _showWhatsNew(String latest, String notes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(latest.isEmpty ? "What's new" : "What's new in v$latest"),
        content: SingleChildScrollView(
          child: Text(
            notes.trim().isEmpty
                ? 'A new version is available. Tap "Update now" to get it.'
                : notes.trim(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final available = ref.watch(updateAvailableProvider);
    final mandatory = ref.watch(updateMandatoryProvider);
    final status = ref.watch(appUpdateStatusProvider).valueOrNull;
    final dismissed = ref.watch(dismissedUpdateVersionProvider);
    final sync = ref.watch(syncControllerProvider);

    final latest = status?.latestVersion ?? '';
    final notes = status?.releaseNotes ?? '';
    final show = available &&
        !mandatory &&
        status != null &&
        dismissed != latest;

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: !show
          ? const SizedBox(width: double.infinity)
          : Material(
              color: AppColors.sage700,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.system_update_rounded,
                          size: 18, color: Colors.white),
                      const SizedBox(width: 10),
                      Expanded(
                        child: GestureDetector(
                          onTap: () => _showWhatsNew(latest, notes),
                          child: Text(
                            _message(latest, notes),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              decoration: TextDecoration.underline,
                              decorationColor: Colors.white54,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _buildButton(sync),
                      IconButton(
                        tooltip: 'Dismiss',
                        visualDensity: VisualDensity.compact,
                        onPressed: _busy
                            ? null
                            : () => ref
                                .read(dismissedUpdateVersionProvider.notifier)
                                .state = latest,
                        icon: const Icon(Icons.close_rounded,
                            size: 18, color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildButton(SyncStatus sync) {
    final blocked = !sync.isOnline || sync.syncing || sync.hasPending;
    final label = _busy
        ? 'Updating…'
        : (!sync.isOnline
            ? 'Offline'
            : (sync.syncing || sync.hasPending ? 'Finishing sync…' : 'Update now'));

    return FilledButton(
      onPressed: (_busy || blocked) ? null : _update,
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.sage700,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      child: _busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: AppColors.sage700),
            )
          : Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
    );
  }

  String _message(String latest, String notes) {
    final v = latest.isEmpty ? '' : ' (v$latest)';
    final n = notes.trim();
    return n.isEmpty
        ? 'A new version is available$v.'
        : 'A new version is available$v — $n';
  }
}
