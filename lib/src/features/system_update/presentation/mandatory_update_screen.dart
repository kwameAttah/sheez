import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import '../system_update.dart';

/// Wraps a routed page: when a MANDATORY update is offered for this tenant, the
/// page content is replaced by [MandatoryUpdateScreen] on EVERY route (unlike
/// [OfflineGate], which whitelists POS/Sales). Keeps URL + nav chrome. Driven by
/// [updateMandatoryProvider], which is independent of the optional banner's
/// dismiss state, so a release escalated to mandatory still blocks.
class UpdateGate extends ConsumerWidget {
  const UpdateGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mandatory = ref.watch(updateMandatoryProvider);
    return mandatory ? const MandatoryUpdateScreen() : child;
  }
}

/// Full-screen "this update is required" block. The button updates the app; it's
/// disabled while offline (you can't fetch the new build), with a reconnect hint
/// — and auto-enables the moment connectivity returns.
class MandatoryUpdateScreen extends ConsumerStatefulWidget {
  const MandatoryUpdateScreen({super.key});

  @override
  ConsumerState<MandatoryUpdateScreen> createState() =>
      _MandatoryUpdateScreenState();
}

class _MandatoryUpdateScreenState extends ConsumerState<MandatoryUpdateScreen> {
  bool _busy = false;

  Future<void> _update() async {
    setState(() => _busy = true);
    final outcome = await performUpdate();
    if (!mounted) return;
    if (outcome == UpdateOutcome.reloading) return; // page reloads
    final msg = switch (outcome) {
      UpdateOutcome.offline => "Couldn't update — you appear to be offline.",
      UpdateOutcome.notReady => 'No update found yet. Please try again.',
      UpdateOutcome.unsupported =>
        'Updates are not supported on this device.',
      UpdateOutcome.reloading => '',
    };
    if (msg.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(appUpdateStatusProvider).valueOrNull;
    final online = ref.watch(syncControllerProvider.select((s) => s.isOnline));
    final notes = (status?.releaseNotes ?? '').trim();
    final latest = status?.latestVersion ?? '';

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(
                color: AppColors.sage100,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.system_update_rounded,
                  size: 44, color: AppColors.sage700),
            ),
            const SizedBox(height: 20),
            Text('Update required',
                style: AppTypography.display(size: 22),
                textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              latest.isEmpty
                  ? 'A required update must be installed to keep using the app.'
                  : 'Version $latest must be installed to keep using the app.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal500, height: 1.4),
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(notes,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: AppColors.charcoal500, height: 1.4)),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: (_busy || !online) ? null : _update,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.system_update_rounded),
              label: Text(_busy ? 'Updating…' : 'Update now'),
            ),
            if (!online) ...[
              const SizedBox(height: 12),
              const Text(
                'Reconnect to the internet to install the update.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.charcoal400, fontSize: 12.5),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
