import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import '../system_update.dart';

/// Opens the managed "Check for updates" modal — running commentary instead of a
/// silent page reload.
///
/// It first asks the server whether a newer published release exists for this
/// tenant, so when you're already current it says "You're up to date" and
/// **never reloads for nothing** (the old button reloaded unconditionally — the
/// white-screen-then-splash-then-silence the user hit). Only when an update is
/// genuinely available does it hand off to the service worker and reload; the
/// next launch then confirms the result (see `takeUpdatePending`).
Future<void> showUpdateFlow(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _UpdateFlowDialog(),
  );
}

enum _Phase { checking, updating, latest, offline, syncing, unsupported, preparing }

class _UpdateFlowDialog extends ConsumerStatefulWidget {
  const _UpdateFlowDialog();

  @override
  ConsumerState<_UpdateFlowDialog> createState() => _UpdateFlowDialogState();
}

class _UpdateFlowDialogState extends ConsumerState<_UpdateFlowDialog> {
  _Phase _phase = _Phase.checking;
  String _latest = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _set(_Phase p) {
    if (mounted) setState(() => _phase = p);
  }

  Future<void> _run() async {
    if (!kIsWeb) return _set(_Phase.unsupported);

    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) return _set(_Phase.offline);
    // The update reloads the page — don't yank a cashier off unsynced work.
    if (sync.syncing || sync.hasPending) return _set(_Phase.syncing);

    // 1) Ask the server whether a newer *published* release exists for this
    //    tenant. This is what makes "already current" a no-op (no reload).
    UpdateStatus status;
    try {
      status = await ref
          .read(appUpdateRepositoryProvider)
          .fetch()
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      // Network error or timeout — don't leave the user stuck on the spinner.
      return _set(_Phase.offline);
    }
    if (!mounted) return;
    _latest = status.latestVersion;
    if (!status.updateAvailable) return _set(_Phase.latest);

    // 2) Apply: mark the from-version (for the next-launch confirmation), then
    //    hand off to the SW. On success the page reloads out from under us.
    _set(_Phase.updating);
    setUpdatePending(AppConfig.appVersion);
    final outcome = await performUpdate();
    if (!mounted) return;
    switch (outcome) {
      case UpdateOutcome.reloading:
        break; // reloading — keep the "Updating…" UI until the page goes
      case UpdateOutcome.notReady:
        clearUpdatePending();
        _set(_Phase.preparing);
      case UpdateOutcome.offline:
        clearUpdatePending();
        _set(_Phase.offline);
      case UpdateOutcome.unsupported:
        clearUpdatePending();
        _set(_Phase.unsupported);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _phase == _Phase.checking || _phase == _Phase.updating;
    final (IconData? icon, Color? color, String title, String body) = switch (_phase) {
      _Phase.checking => (null, null, 'Checking for updates…', 'Looking for a newer version.'),
      _Phase.updating => (
          null,
          null,
          'Updating…',
          _latest.isEmpty
              ? 'Getting the latest version. The app will reload.'
              : 'Getting version $_latest. The app will reload.'
        ),
      _Phase.latest => (
          Icons.check_circle_rounded,
          AppColors.success,
          "You're up to date",
          "You're on the latest version (v${AppConfig.appVersion}). Nothing to update."
        ),
      _Phase.offline => (
          Icons.wifi_off_rounded,
          AppColors.warning,
          "Can't check right now",
          'You appear to be offline. Reconnect and try again.'
        ),
      _Phase.syncing => (
          Icons.sync_rounded,
          AppColors.warning,
          'Finishing sync',
          'Your offline work is still syncing. Please try again in a moment.'
        ),
      _Phase.unsupported => (
          Icons.info_outline_rounded,
          AppColors.charcoal500,
          'Not supported here',
          "Updates aren't supported on this device."
        ),
      _Phase.preparing => (
          Icons.hourglass_top_rounded,
          AppColors.warning,
          'Almost ready',
          'The update is being prepared. Please try again shortly.'
        ),
    };

    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const Padding(
              padding: EdgeInsets.only(bottom: 16, top: 4),
              child: SizedBox(
                width: 40,
                height: 40,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            )
          else if (icon != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Icon(icon, size: 44, color: color),
            ),
          Text(title,
              style: AppTypography.display(size: 18), textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(body,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal500, height: 1.4)),
        ],
      ),
      actions: busy
          ? null
          : [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(_phase == _Phase.latest ? 'Done' : 'Close'),
              ),
            ],
    );
  }
}
