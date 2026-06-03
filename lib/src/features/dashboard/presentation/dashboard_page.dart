import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/dashboard.dart';
import '../../auth/application/auth_controller.dart';
import '../data/dashboard_repository.dart';

class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(dashboardStatsProvider);
    final user = ref.watch(authControllerProvider).valueOrNull?.user;

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(dashboardStatsProvider);
        ref.invalidate(topProductsProvider);
        await ref.read(dashboardStatsProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Good day${user != null ? ', ${user.name.split(' ').first}' : ''}',
              style: AppTypography.display(size: 28)),
          const SizedBox(height: 2),
          const Text('Here is how your store is doing today.',
              style: TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 24),
          AsyncValueView<DashboardStats>(
            value: stats,
            onRetry: () => ref.invalidate(dashboardStatsProvider),
            loading: const _StatsLoading(),
            data: (s) => _StatsContent(stats: s),
          ),
          const SizedBox(height: 28),
          Text('Top products', style: AppTypography.display(size: 20)),
          const SizedBox(height: 12),
          _TopProducts(),
        ],
      ),
    );
  }
}

class _StatsContent extends StatelessWidget {
  const _StatsContent({required this.stats});
  final DashboardStats stats;

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      _StatCard(
        label: "Today's sales",
        value: Formatters.money(stats.todaySales),
        icon: Icons.payments_rounded,
        tone: AppColors.brand500,
      ),
      _StatCard(
        label: 'Transactions',
        value: Formatters.number(stats.todayTransactions),
        icon: Icons.receipt_long_rounded,
        tone: AppColors.sage500,
      ),
      _StatCard(
        label: 'This week',
        value: Formatters.money(stats.weekSales),
        icon: Icons.calendar_view_week_rounded,
        tone: AppColors.info,
      ),
      _StatCard(
        label: 'Low stock',
        value: Formatters.number(stats.lowStockCount),
        icon: Icons.warning_amber_rounded,
        tone: AppColors.warning,
      ),
    ];
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, c) {
            // Mobile: horizontal carousel of stat cards.
            if (c.maxWidth <= 560) {
              return SizedBox(
                height: 140,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.zero,
                  physics: const BouncingScrollPhysics(),
                  itemCount: cards.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => SizedBox(width: 150, child: cards[i]),
                ),
              );
            }
            // Tablet / desktop: responsive grid.
            final cols = c.maxWidth > 900 ? 4 : 2;
            return GridView.count(
              crossAxisCount: cols,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: 1.6,
              children: cards,
            );
          },
        ),
        const SizedBox(height: 16),
        _SessionCard(session: stats.activeSession),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.tone,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: tone, size: 20),
          ),
          const SizedBox(height: 12),
          Text(value, style: AppTypography.display(size: 24)),
          Text(label,
              style: const TextStyle(color: AppColors.charcoal500, fontSize: 13)),
        ],
      ),
    );
  }
}

class _SessionCard extends ConsumerWidget {
  const _SessionCard({required this.session});
  final DashboardActiveSession? session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (session == null) {
      return AppCard(
        child: Row(
          children: [
            const Icon(Icons.lock_clock_rounded, color: AppColors.charcoal400),
            const SizedBox(width: 12),
            const Expanded(
              child: Text('No open POS session. Open one to start selling.'),
            ),
            FilledButton(
              onPressed: () => context.go('/pos'),
              child: const Text('Open POS'),
            ),
          ],
        ),
      );
    }
    return AppCard(
      onTap: () => context.go('/pos'),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text('Session ${session!.sessionNumber}',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  const StatusChip('OPEN', tone: StatusTone.success),
                ]),
                const SizedBox(height: 4),
                Text(
                  'by ${session!.openedBy} · ${session!.totalTransactions} sales',
                  style:
                      const TextStyle(color: AppColors.charcoal500, fontSize: 13),
                ),
              ],
            ),
          ),
          MoneyText(session!.totalSales, size: 18),
        ],
      ),
    );
  }
}

class _TopProducts extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final top = ref.watch(topProductsProvider);
    return AsyncValueView<List<TopProduct>>(
      value: top,
      onRetry: () => ref.invalidate(topProductsProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'No sales yet',
        message: 'Top sellers appear here once you start ringing up sales.',
        icon: Icons.local_fire_department_rounded,
      ),
      data: (items) => AppCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.brand50,
                  child: Text('${i + 1}',
                      style: const TextStyle(
                          color: AppColors.brand700, fontWeight: FontWeight.w700)),
                ),
                title: Text(items[i].productName),
                subtitle: Text('${Formatters.number(items[i].quantitySold)} sold'),
                trailing: MoneyText(items[i].totalRevenue, size: 14),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatsLoading extends StatelessWidget {
  const _StatsLoading();

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        childAspectRatio: 1.7,
        children: List.generate(
          4,
          (_) => Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.cream100),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Metric label'),
                Text('1,234', style: TextStyle(fontSize: 26)),
                Text('+12% vs last week'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
