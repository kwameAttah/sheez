import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import '../system_update.dart';
import 'updating_screen.dart';

/// Opens the fullscreen update experience — the single entry point for every
/// "Update now" / "Check for updates" in the app (the banner, the mandatory gate,
/// the account menu, Settings).
///
/// It takes over the whole window on purpose. The update ends in a page reload:
/// the app is being rebuilt underneath the user, nothing they could click would
/// mean anything, and a small modal floating over a live POS invites them to keep
/// tapping at a screen that is about to vanish. So it stands where the splash
/// stands, and narrates the real service-worker handshake while it runs.
///
/// It asks the server FIRST whether a newer published release exists for this
/// tenant, so "already current" is a no-op that says so — it never reloads for
/// nothing (the old button reloaded unconditionally: white screen, splash, then
/// silence).
Future<void> showUpdateFlow(BuildContext context) {
  return showGeneralDialog<void>(
    context: context,
    useRootNavigator: true, // cover the shell chrome too, not just the page
    barrierDismissible: false,
    barrierColor: Colors.white, // opaque: this IS the screen, not a scrim
    barrierLabel: 'Updating',
    transitionDuration: const Duration(milliseconds: 420),
    pageBuilder: (_, __, ___) => const _UpdateFlow(),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          // Settles in rather than snapping.
          scale: Tween<double>(begin: 1.04, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _UpdateFlow extends ConsumerStatefulWidget {
  const _UpdateFlow();

  @override
  ConsumerState<_UpdateFlow> createState() => _UpdateFlowState();
}

class _UpdateFlowState extends ConsumerState<_UpdateFlow> {
  UpdatePhase _phase = UpdatePhase.checking;
  UpdateProgress? _progress;
  String _latest = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _set(UpdatePhase phase) {
    if (mounted) setState(() => _phase = phase);
  }

  /// Real service-worker transitions, piped straight to the UI.
  void _onProgress(UpdateProgress p) {
    if (!mounted) return;
    setState(() {
      _progress = p;
      _phase = switch (p.stage) {
        UpdateStage.checking => UpdatePhase.checking,
        UpdateStage.downloading => UpdatePhase.downloading,
        UpdateStage.installing => UpdatePhase.installing,
        UpdateStage.applying => UpdatePhase.applying,
        UpdateStage.restarting => UpdatePhase.restarting,
      };
    });
  }

  Future<void> _run() async {
    if (!kIsWeb) return _set(UpdatePhase.unsupported);

    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) return _set(UpdatePhase.offline);
    // The update reloads the page — don't yank a cashier off unsynced work.
    if (sync.syncing || sync.hasPending) return _set(UpdatePhase.syncing);

    // 1) Is there actually a newer published release for this tenant? This is
    //    what makes "already current" a no-op instead of a pointless reload.
    UpdateStatus status;
    try {
      status = await ref
          .read(appUpdateRepositoryProvider)
          .fetch()
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      return _set(UpdatePhase.offline); // network error or timeout
    }
    if (!mounted) return;
    _latest = status.latestVersion;
    if (!status.updateAvailable) return _set(UpdatePhase.upToDate);

    // 2) Apply. Mark the from-version first so the next launch can confirm the
    //    result — the reload tears this screen down mid-sentence.
    setUpdatePending(AppConfig.appVersion);
    final outcome = await performUpdate(onProgress: _onProgress);
    if (!mounted) return;
    switch (outcome) {
      case UpdateOutcome.reloading:
        break; // hold the "Restarting…" screen until the page actually goes
      case UpdateOutcome.notReady:
        clearUpdatePending();
        _set(UpdatePhase.notReady);
      case UpdateOutcome.offline:
        clearUpdatePending();
        _set(UpdatePhase.offline);
      case UpdateOutcome.unsupported:
        clearUpdatePending();
        _set(UpdatePhase.unsupported);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // No backing out of a half-applied update: once the worker is swapping,
      // dismissing this would leave the user staring at a build being replaced.
      canPop: !_phase.isBusy,
      child: UpdatingScreen(
        phase: _phase,
        progress: _progress,
        currentVersion: AppConfig.appVersion,
        latestVersion: _latest,
        onClose: () => Navigator.of(context).pop(),
      ),
    );
  }
}
