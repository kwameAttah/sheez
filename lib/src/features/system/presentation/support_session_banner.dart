import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';

/// Persistent app-wide bar shown while a platform operator is inside a store's
/// app on a SUPPORT (impersonation) session. Styled after the reference
/// portal's banner — a dark bar with a gold lifebuoy, so it reads as system
/// chrome over the warm tenant app and can't be mistaken for a store banner.
/// Every request below it hits that store's live data, so the bar must be
/// unmissable and the exit one tap. Renders nothing for everyone else (the
/// controller resolves to null for non-SYSTEM_ADMIN users without a network
/// call), and never for a mere console pick (mode CONSOLE — the picker chip
/// covers that).
class SupportSessionBanner extends ConsumerStatefulWidget {
  const SupportSessionBanner({super.key});

  @override
  ConsumerState<SupportSessionBanner> createState() =>
      _SupportSessionBannerState();
}

class _SupportSessionBannerState extends ConsumerState<SupportSessionBanner> {
  bool _exiting = false;

  Future<void> _exit() async {
    setState(() => _exiting = true);
    await ref.read(actingTenantControllerProvider.notifier).stop();
    if (!mounted) return;
    setState(() => _exiting = false);
    // Mirror the reference: exiting a support session returns you to the
    // Support-login page (the router would otherwise land on the console home).
    context.go('/system/support');
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('Support session ended')));
  }

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    final inSupport = acting != null && acting.mode == 'SUPPORT';
    // Atomic RBAC support tier: support.read without support.edit = the
    // server 403s every write in this session, so say so up front.
    final access = ref.watch(myStaffAccessProvider).valueOrNull;
    final readOnly = inSupport &&
        access != null &&
        !access.superuser &&
        access.grants['support']?['edit'] != true;

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: !inSupport
          ? const SizedBox(width: double.infinity)
          : Material(
              color: AppColors.charcoal950,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                  child: Row(
                    children: [
                      const Icon(Icons.support,
                          size: 16, color: AppColors.warning),
                      const SizedBox(width: 10),
                      if (readOnly) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.warning,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text('READ-ONLY',
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.4,
                                  color: AppColors.charcoal950)),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            text: 'Support session — you are signed in as an '
                                'admin of ',
                            children: [
                              TextSpan(
                                text: acting.name,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700),
                              ),
                              TextSpan(
                                  text: readOnly
                                      ? '. You can view everything but not '
                                          'change anything (no support edit '
                                          'grant).'
                                      : '. Actions are logged to your account.'),
                            ],
                          ),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Exit is the ONLY way back to the console — it ends the
                      // session, which flips the app back to the platform-only
                      // shell.
                      FilledButton(
                        onPressed: _exiting ? null : _exit,
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              Colors.white.withValues(alpha: 0.15),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              Colors.white.withValues(alpha: 0.08),
                          disabledForegroundColor: Colors.white70,
                          minimumSize: const Size(0, 30),
                          padding:
                              const EdgeInsets.symmetric(horizontal: 12),
                          visualDensity: VisualDensity.compact,
                          textStyle: const TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                        child: _exiting
                            ? const SizedBox(
                                height: 14,
                                width: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white70))
                            : const Text('Exit support'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
