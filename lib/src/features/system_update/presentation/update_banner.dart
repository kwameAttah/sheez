import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import 'update_flow.dart';

/// Slim, app-wide bar offering an OPTIONAL update. Mounted next to
/// [OfflineBanner] so it spans every route. Mandatory updates are NOT shown here
/// — they take over the page via the `UpdateGate` blocking screen.
///
/// Tapping "Update now" hands straight off to [showUpdateFlow]: the fullscreen
/// owns the whole run from there, so there is no inline spinner and no SnackBar
/// to miss. The button still refuses while offline or mid-sync — the update
/// reloads the page, and we don't yank a cashier away from unsynced work.
class UpdateBanner extends ConsumerStatefulWidget {
  const UpdateBanner({super.key});

  @override
  ConsumerState<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends ConsumerState<UpdateBanner>
    with SingleTickerProviderStateMixin {
  /// A slow breath on the badge. A new release is the one piece of app chrome
  /// that WANTS to be noticed — but it sits above a live POS all day, so it
  /// glows rather than flashes.
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  /// Full release notes — the bar itself truncates to two lines.
  void _showWhatsNew(String latest, String notes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(
          Icons.auto_awesome_rounded,
          color: AppColors.sage500,
          size: 28,
        ),
        title: Text(
          latest.isEmpty ? "What's new" : "What's new in v$latest",
          style: AppTypography.display(size: 20),
          textAlign: TextAlign.center,
        ),
        content: SingleChildScrollView(
          child: Text(
            notes.trim().isEmpty
                ? 'A new version is available. Tap "Update now" to get it.'
                : notes.trim(),
            style: const TextStyle(color: AppColors.charcoal600, height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              showUpdateFlow(context);
            },
            child: const Text('Update now'),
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
    final notes = (status?.releaseNotes ?? '').trim();
    final show =
        available && !mandatory && status != null && dismissed != latest;

    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !show
          ? const SizedBox(width: double.infinity)
          : _Bar(
              pulse: _pulse,
              latest: latest,
              notes: notes,
              sync: sync,
              onUpdate: () => showUpdateFlow(context),
              onWhatsNew: () => _showWhatsNew(latest, notes),
              onDismiss: () =>
                  ref.read(dismissedUpdateVersionProvider.notifier).state =
                      latest,
            ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.pulse,
    required this.latest,
    required this.notes,
    required this.sync,
    required this.onUpdate,
    required this.onWhatsNew,
    required this.onDismiss,
  });

  final Animation<double> pulse;
  final String latest;
  final String notes;
  final SyncStatus sync;
  final VoidCallback onUpdate;
  final VoidCallback onWhatsNew;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final blocked = !sync.isOnline || sync.syncing || sync.hasPending;
    final label = !sync.isOnline
        ? 'Offline'
        : (sync.syncing || sync.hasPending ? 'Finishing sync…' : 'Update now');

    return Material(
      color: AppColors.sage700,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [AppColors.sage800, AppColors.sage600],
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
            child: Row(
              children: [
                _GlowBadge(pulse: pulse),
                const SizedBox(width: 11),
                Expanded(
                  child: InkWell(
                    onTap: onWhatsNew,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              notes.isEmpty
                                  ? 'A new version is ready to install'
                                  : notes,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                height: 1.3,
                              ),
                            ),
                          ),
                          if (latest.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            _versionPill(latest),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: blocked ? null : onUpdate,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: AppColors.sage700,
                    disabledBackgroundColor: Colors.white24,
                    disabledForegroundColor: Colors.white60,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Dismiss',
                  visualDensity: VisualDensity.compact,
                  onPressed: onDismiss,
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _versionPill(String v) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      'v$v',
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
      ),
    ),
  );
}

/// The update mark: a breathing halo behind a sparkle.
class _GlowBadge extends StatelessWidget {
  const _GlowBadge({required this.pulse});

  final Animation<double> pulse;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(pulse.value);
        return Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.10 + 0.10 * t),
            boxShadow: [
              BoxShadow(
                color: Colors.white.withValues(alpha: 0.10 * t),
                blurRadius: 10 + 6 * t,
                spreadRadius: 1 + t,
              ),
            ],
          ),
          child: child,
        );
      },
      child: const Icon(
        Icons.arrow_upward_rounded,
        size: 15,
        color: Colors.white,
      ),
    );
  }
}
