import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../branches/data/branches_repository.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Performance report: revenue / orders / average order for the selected
/// period, plus the busiest-days heatmap. The landing page of the Reports
/// menu (`/reports` redirects here).
class PerformanceReportPage extends ConsumerWidget {
  const PerformanceReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Performance',
      refresh: [salesSummaryProvider, weekdayHeatmapProvider],
      children: [
        const _SummaryHeader(),
        const SizedBox(height: 20),
        if (ref.watch(isMultiBranchActiveProvider)) ...[
          InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => context.go('/reports/branch-comparison'),
            child: AppCard(
              child: Row(
                children: [
                  const Icon(Icons.compare_arrows_rounded,
                      color: AppColors.brand600),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Branch comparison',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        SizedBox(height: 2),
                        Text('Revenue & orders by branch, side by side',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.charcoal500)),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded,
                      color: AppColors.charcoal400),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
        const _WeekdayHeatmapSection(),
      ],
    );
  }
}

class _SummaryHeader extends ConsumerWidget {
  const _SummaryHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(salesSummaryProvider);
    return AsyncValueView<SalesSummary>(
      value: summary,
      onRetry: () => ref.invalidate(salesSummaryProvider),
      loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
      data: (s) => AppCard(
        child: Row(
          children: [
            ReportStat(
              label: 'Revenue',
              child: MoneyText(s.revenue, size: 18),
            ),
            reportStatDivider(),
            ReportStat(
              label: 'Orders',
              child: Text(Formatters.number(s.orders),
                  style: AppTypography.mono(size: 18, weight: FontWeight.w700)),
            ),
            reportStatDivider(),
            ReportStat(
              label: 'Avg order',
              child: MoneyText(s.avgOrder, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekdayHeatmapSection extends ConsumerWidget {
  const _WeekdayHeatmapSection();

  static const _labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(weekdayHeatmapProvider);
    return ReportBlock(
      title: 'Busiest days',
      child: AsyncValueView<WeekdayHeatmap>(
        value: data,
        onRetry: () => ref.invalidate(weekdayHeatmapProvider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.max <= 0,
        empty: const ReportEmptyRow(),
        data: (h) => AppCard(
          child: Row(
            children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _HeatCell(
                      label: _labels[i],
                      value: h.totals[i],
                      intensity: h.max > 0 ? h.totals[i] / h.max : 0,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeatCell extends StatelessWidget {
  const _HeatCell({
    required this.label,
    required this.value,
    required this.intensity,
  });

  final String label;
  final double value;
  final double intensity;

  @override
  Widget build(BuildContext context) {
    final fill = Color.lerp(
      AppColors.cream200,
      AppColors.brand500,
      intensity,
    )!;
    // Keep the count readable against the fill.
    final textColor =
        intensity > 0.5 ? Colors.white : AppColors.charcoal700;
    return Column(
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: Container(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Text(
              Formatters.number(value),
              style: AppTypography.mono(
                  size: 12, weight: FontWeight.w700, color: textColor),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(label,
            style: const TextStyle(
                fontSize: 11, color: AppColors.charcoal500)),
      ],
    );
  }
}
