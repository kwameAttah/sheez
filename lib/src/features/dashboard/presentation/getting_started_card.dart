import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../models/setup_status.dart';
import '../data/dashboard_repository.dart';

/// First-run guidance for a fresh store's admin: the owner-visible slice of
/// the same server-computed setup checklist the System Console (and the BYA
/// onboarding agent) work against. Every row deep-links to the page where the
/// step happens. Renders NOTHING while loading, on error, when dismissed, or
/// once all required items are done — the dashboard must never depend on it.
class GettingStartedCard extends ConsumerWidget {
  const GettingStartedCard({super.key});

  String? _routeFor(String key) => switch (key) {
        'categories' => '/categories',
        'products' => '/products',
        'product_photos' => '/products',
        'store_details' => '/settings',
        'logo' => '/settings',
        'receipt' => '/settings/receipt',
        'staff' => '/users',
        'first_sale' => '/pos',
        _ => null,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dismissed = ref.watch(gettingStartedDismissedProvider);
    if (dismissed) return const SizedBox.shrink();

    final setup = ref.watch(setupStatusProvider).valueOrNull;
    if (setup == null || setup.complete) return const SizedBox.shrink();

    final items = [...setup.items]..sort((a, b) =>
        (b.isRequired ? 1 : 0).compareTo(a.isRequired ? 1 : 0));

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.rocket_launch_outlined,
                    size: 20, color: AppColors.brand600),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Finish setting up your store',
                      style: AppTypography.display(size: 18)),
                ),
                IconButton(
                  tooltip: 'Hide for now',
                  icon: const Icon(Icons.close_rounded,
                      size: 18, color: AppColors.charcoal400),
                  onPressed: () => ref
                      .read(gettingStartedDismissedProvider.notifier)
                      .state = true,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${setup.requiredDone} of ${setup.requiredTotal} essential steps '
              'done. Tap a step to jump straight to it.',
              style:
                  const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: setup.requiredTotal == 0
                    ? 0
                    : setup.requiredDone / setup.requiredTotal,
                minHeight: 6,
                backgroundColor: AppColors.cream100,
              ),
            ),
            const SizedBox(height: 8),
            for (final item in items) _StepRow(item: item, route: _routeFor(item.key)),
          ],
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.item, required this.route});

  final SetupItem item;
  final String? route;

  @override
  Widget build(BuildContext context) {
    final tappable = !item.done && route != null;
    return InkWell(
      onTap: tappable ? () => context.go(route!) : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          children: [
            Icon(
              item.done
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 18,
              color: item.done ? AppColors.success : AppColors.charcoal400,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                item.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: item.done
                      ? AppColors.charcoal400
                      : AppColors.charcoal900,
                  decoration: item.done ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
            if (tappable)
              const Icon(Icons.chevron_right_rounded,
                  size: 18, color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }
}
