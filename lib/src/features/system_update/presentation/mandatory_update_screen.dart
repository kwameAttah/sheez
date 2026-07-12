import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../offline/application/sync_controller.dart';
import '../application/app_update_provider.dart';
import 'update_flow.dart';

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

/// "This update is required" — the dead end you reach on every route until you
/// take it. The button hands off to [showUpdateFlow], the same fullscreen every
/// other entry point uses, so the run itself looks identical wherever it started.
///
/// Disabled while offline (you cannot fetch a build you cannot reach), with a
/// reconnect hint — and it re-enables the moment connectivity returns.
class MandatoryUpdateScreen extends ConsumerStatefulWidget {
  const MandatoryUpdateScreen({super.key});

  @override
  ConsumerState<MandatoryUpdateScreen> createState() =>
      _MandatoryUpdateScreenState();
}

class _MandatoryUpdateScreenState extends ConsumerState<MandatoryUpdateScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(appUpdateStatusProvider).valueOrNull;
    final online = ref.watch(syncControllerProvider.select((s) => s.isOnline));
    final notes = (status?.releaseNotes ?? '').trim();
    final latest = status?.latestVersion ?? '';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Breathing halo — the same motion as the updating screen's mark,
              // so the two read as one moment rather than two screens.
              AnimatedBuilder(
                animation: _pulse,
                builder: (context, child) {
                  final t = Curves.easeInOut.transform(_pulse.value);
                  return Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.sage100,
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.sage400.withValues(alpha: 0.16 * t),
                          blurRadius: 22 + 12 * t,
                          spreadRadius: 2 + 3 * t,
                        ),
                      ],
                    ),
                    child: child,
                  );
                },
                child: const Icon(
                  Icons.system_update_rounded,
                  size: 42,
                  color: AppColors.sage700,
                ),
              ),
              const SizedBox(height: 22),
              Text(
                'Update required',
                style: AppTypography.display(size: 24),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              if (latest.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.sage50,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.sage200),
                  ),
                  child: Text(
                    'v$latest',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.sage700,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Text(
                latest.isEmpty
                    ? 'A required update must be installed to keep using the app.'
                    : 'Version $latest must be installed to keep using the app. '
                          'It takes a few seconds.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.charcoal500,
                  height: 1.45,
                  fontSize: 13.5,
                ),
              ),
              if (notes.isNotEmpty) ...[
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.cream100,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.cream300),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.auto_awesome_rounded,
                            size: 15,
                            color: AppColors.brand500,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            "What's new",
                            style: AppTypography.display(size: 14),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        notes,
                        style: const TextStyle(
                          color: AppColors.charcoal600,
                          height: 1.5,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 26),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: online ? () => showUpdateFlow(context) : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 50),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: const Icon(Icons.system_update_rounded, size: 19),
                  label: const Text(
                    'Update now',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (!online) ...[
                const SizedBox(height: 12),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 14,
                      color: AppColors.charcoal400,
                    ),
                    SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Reconnect to the internet to install the update.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.charcoal400,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
