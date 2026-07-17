import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../data/subscription_repository.dart';

/// Slim app-wide bar prompting the tenant to renew or convert their trial.
/// Shown above the shell body (alongside the offline/update banners) whenever
/// the subscription needs attention; tapping opens the Subscription page. The
/// message and the timing are what the SYSTEM_ADMIN configured in the System
/// console. Fails safe: if the API can't be reached, nothing shows.
class SubscriptionBanner extends ConsumerWidget {
  const SubscriptionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sub = ref.watch(subscriptionSummaryProvider).valueOrNull;
    final show = sub != null && sub.needsAttention;
    final danger = sub != null && (sub.inGrace || sub.blocked);
    final message = sub?.bannerMessage ?? '';

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: !show
          ? const SizedBox(width: double.infinity)
          : Material(
              color: danger ? AppColors.danger : AppColors.brand600,
              child: InkWell(
                onTap: () => context.go('/settings/subscription'),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.workspace_premium_rounded,
                            size: 16, color: Colors.white),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            message,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.chevron_right_rounded,
                            size: 16, color: Colors.white),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
