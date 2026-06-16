import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/json_utils.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../branches/data/branches_repository.dart';
import '../data/reports_repository.dart';

class ReportsPage extends ConsumerWidget {
  const ReportsPage({super.key});

  static const _periodLabels = {
    ReportPeriod.day: 'Today',
    ReportPeriod.month: 'This month',
    ReportPeriod.year: 'This year',
    ReportPeriod.allTime: 'All time',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(reportPeriodProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(salesSummaryProvider);
        ref.invalidate(salesByProductReportProvider);
        ref.invalidate(salesByCategoryReportProvider);
        ref.invalidate(paymentMethodsReportProvider);
        ref.invalidate(weekdayHeatmapProvider);
        ref.invalidate(lowStockReportProvider);
        ref.invalidate(topCustomersReportProvider);
        await ref.read(salesByProductReportProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Reports', style: AppTypography.display(size: 26)),
          Text(_periodLabels[period]!,
              style: const TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 16),
          _PeriodSelector(period: period),
          const SizedBox(height: 20),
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
          _ReportSection(
            title: 'Top products',
            provider: salesByProductReportProvider,
            rowBuilder: (m) => _Row(
              label: (m['productName'] ?? '').toString(),
              sub: '${asInt(m['quantity'])} sold',
              value: asDouble(m['revenue']),
            ),
          ),
          _ReportSection(
            title: 'Sales by category',
            provider: salesByCategoryReportProvider,
            rowBuilder: (m) => _Row(
              label: (m['categoryName'] ?? 'Uncategorized').toString(),
              sub: '${asDouble(m['percentage']).toStringAsFixed(0)}%',
              value: asDouble(m['revenue']),
            ),
          ),
          const _WeekdayHeatmapSection(),
          const _PaymentMethodsSection(),
          _ReportSection(
            title: 'Top customers',
            provider: topCustomersReportProvider,
            rowBuilder: (m) => _Row(
              label: (m['name'] ?? '').toString(),
              sub: '${asInt(m['totalOrders'])} orders',
              value: asDouble(m['totalSpent']),
            ),
          ),
          _ReportSection(
            title: 'Low stock',
            provider: lowStockReportProvider,
            rowBuilder: (m) => _Row(
              label: (m['name'] ?? '').toString(),
              sub: 'min ${asInt(m['minStock'])}',
              value: asDouble(m['quantity']),
              valueIsMoney: false,
            ),
          ),
        ],
      ),
    );
  }
}

class _PeriodSelector extends ConsumerWidget {
  const _PeriodSelector({required this.period});

  final ReportPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<ReportPeriod>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: ReportPeriod.day, label: Text('Day')),
          ButtonSegment(value: ReportPeriod.month, label: Text('Month')),
          ButtonSegment(value: ReportPeriod.year, label: Text('Year')),
          ButtonSegment(value: ReportPeriod.allTime, label: Text('All time')),
        ],
        selected: {period},
        onSelectionChanged: (s) =>
            ref.read(reportPeriodProvider.notifier).state = s.first,
      ),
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
            _Stat(
              label: 'Revenue',
              child: MoneyText(s.revenue, size: 18),
            ),
            _divider(),
            _Stat(
              label: 'Orders',
              child: Text(Formatters.number(s.orders),
                  style: AppTypography.mono(size: 18, weight: FontWeight.w700)),
            ),
            _divider(),
            _Stat(
              label: 'Avg order',
              child: MoneyText(s.avgOrder, size: 18),
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Container(
        width: 1,
        height: 34,
        color: AppColors.cream200,
        margin: const EdgeInsets.symmetric(horizontal: 8),
      );
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 12, color: AppColors.charcoal500)),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

class _ReportSection extends ConsumerWidget {
  const _ReportSection({
    required this.title,
    required this.provider,
    required this.rowBuilder,
  });

  final String title;
  final AutoDisposeFutureProvider<List<Map<String, dynamic>>> provider;
  final Widget Function(Map<String, dynamic>) rowBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(provider);
    return _Section(
      title: title,
      child: AsyncValueView<List<Map<String, dynamic>>>(
        value: data,
        onRetry: () => ref.invalidate(provider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.isEmpty,
        empty: const _EmptyRow(),
        data: (rows) => _RowsCard(rows: rows, rowBuilder: rowBuilder),
      ),
    );
  }
}

/// Section header + bottom spacing, shared by every report block.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTypography.display(size: 18)),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _RowsCard extends StatelessWidget {
  const _RowsCard({required this.rows, required this.rowBuilder});

  final List<Map<String, dynamic>> rows;
  final Widget Function(Map<String, dynamic>) rowBuilder;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < rows.length && i < 8; i++) ...[
            if (i > 0) const Divider(height: 1),
            Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: rowBuilder(rows[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _PaymentMethodsSection extends ConsumerWidget {
  const _PaymentMethodsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(paymentMethodsReportProvider);
    return _Section(
      title: 'Payment methods',
      child: AsyncValueView<PaymentMethodsReport>(
        value: data,
        onRetry: () => ref.invalidate(paymentMethodsReportProvider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.summary.isEmpty,
        empty: const _EmptyRow(),
        data: (report) => Column(
          children: [
            _RowsCard(
              rows: report.summary,
              rowBuilder: (m) => _Row(
                label: (m['method'] ?? '').toString(),
                sub: '${asInt(m['count'])} txns',
                value: asDouble(m['total']),
              ),
            ),
            _PaymentTrend(trend: report.trend),
          ],
        ),
      ),
    );
  }
}

/// Compact bar row of total payments per period — uses the `trend` data the
/// endpoint already returns. No charting dependency: plain sized containers.
class _PaymentTrend extends StatelessWidget {
  const _PaymentTrend({required this.trend});

  final List<Map<String, dynamic>> trend;

  @override
  Widget build(BuildContext context) {
    if (trend.isEmpty) return const SizedBox.shrink();
    final totals = trend.map((row) {
      var sum = 0.0;
      for (final entry in row.entries) {
        if (entry.key == 'period') continue;
        sum += asDouble(entry.value);
      }
      return sum;
    }).toList();
    final max = totals.fold<double>(0, (m, v) => v > m ? v : m);
    if (max <= 0) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Trend',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final total in totals)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      child: Container(
                        height: (4 + 40 * (total / max)).clamp(4, 44),
                        decoration: BoxDecoration(
                          color: AppColors.brand400,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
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
    return _Section(
      title: 'Busiest days',
      child: AsyncValueView<WeekdayHeatmap>(
        value: data,
        onRetry: () => ref.invalidate(weekdayHeatmapProvider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.max <= 0,
        empty: const _EmptyRow(),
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

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.sub,
    required this.value,
    this.valueIsMoney = true,
  });

  final String label;
  final String sub;
  final double value;
  final bool valueIsMoney;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(sub,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
        valueIsMoney
            ? MoneyText(value, size: 14)
            : Text(Formatters.number(value),
                style: AppTypography.mono(size: 14, weight: FontWeight.w700)),
      ],
    );
  }
}

class _EmptyRow extends StatelessWidget {
  const _EmptyRow();

  @override
  Widget build(BuildContext context) {
    return const AppCard(
      child: Text('No data for this period.',
          style: TextStyle(color: AppColors.charcoal500)),
    );
  }
}
