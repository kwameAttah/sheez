import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/feature_flags/feature_flags_provider.dart';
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
      refresh: [performanceProvider, preOrderRevenueProvider],
      children: [
        const _SummaryHeader(),
        const _PreOrderSection(),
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
        const _ActivitySection(),
        const _SourceSection(),
      ],
    );
  }
}

class _SummaryHeader extends ConsumerWidget {
  const _SummaryHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perf = ref.watch(performanceProvider);
    return AsyncValueView<PerformanceReport>(
      value: perf,
      onRetry: () => ref.invalidate(performanceProvider),
      loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
      data: (p) => AppCard(
        child: Column(
          children: [
            Row(
              children: [
                ReportStat(label: 'Revenue', child: MoneyText(p.revenue, size: 18)),
                reportStatDivider(),
                ReportStat(
                  label: 'Orders',
                  child: Text(Formatters.number(p.orders),
                      style: AppTypography.mono(size: 18, weight: FontWeight.w700)),
                ),
                reportStatDivider(),
                ReportStat(label: 'Avg order', child: MoneyText(p.avgOrder, size: 18)),
              ],
            ),
            // Orders that arrived but have not been paid for. Shown next to
            // revenue rather than folded into it: money taken and business won
            // are different numbers, and the gap between them is the thing worth
            // noticing. Hidden when there is no gap.
            if (p.unpaid > 0) ...[
              const Divider(height: 20),
              Row(
                children: [
                  const Icon(Icons.schedule_rounded, size: 16, color: AppColors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${Formatters.number(p.unpaid)} of ${Formatters.number(p.orders)} '
                      '${p.orders == 1 ? 'order is' : 'orders are'} still unpaid',
                      style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Pre-order (link-only) revenue for the period — shown only for tenants with
/// the Pre-Orders module. Pre-orders never become POS sales, so this is the P&L
/// line that folds them in (revenue by delivery date + a combined total).
class _PreOrderSection extends ConsumerWidget {
  const _PreOrderSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(privateOrderingEntitledProvider)) return const SizedBox.shrink();
    final po = ref.watch(preOrderRevenueProvider);
    final salesRevenue = ref.watch(salesSummaryProvider).valueOrNull?.revenue ?? 0;
    return AsyncValueView<PreOrderRevenue>(
      value: po,
      onRetry: () => ref.invalidate(preOrderRevenueProvider),
      loading: const Padding(
        padding: EdgeInsets.only(top: 20),
        child: SizedBox(height: 80, child: SkeletonLines(lines: 2)),
      ),
      data: (p) {
        // Entitled but no pre-order activity in this period → hide entirely, so
        // the P&L stays clean for tenants that don't use the module (or turned
        // it off). Historical periods with real pre-orders still show.
        if (p.orders == 0 && p.cancelled == 0 && p.revenue == 0) {
          return const SizedBox.shrink();
        }
        return Padding(
        padding: const EdgeInsets.only(top: 20),
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.event_note_rounded,
                      size: 18, color: AppColors.brand600),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Pre-order revenue',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  Text(
                    '${Formatters.number(p.orders)} order${p.orders == 1 ? '' : 's'}'
                    '${p.cancelled > 0 ? ' · ${Formatters.number(p.cancelled)} cancelled' : ''}',
                    style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              const Text(
                'Link-only pre-orders, by delivery date — not in the POS sales above.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
              const Divider(height: 20),
              Row(
                children: [
                  ReportStat(label: 'Revenue', child: MoneyText(p.revenue, size: 18)),
                  reportStatDivider(),
                  ReportStat(label: 'Collected', child: MoneyText(p.collected, size: 18)),
                  reportStatDivider(),
                  ReportStat(label: 'Outstanding', child: MoneyText(p.outstanding, size: 18)),
                ],
              ),
              const Divider(height: 20),
              Row(
                children: [
                  const Text('Total revenue (POS + pre-orders)',
                      style: TextStyle(fontSize: 13, color: AppColors.charcoal600)),
                  const Spacer(),
                  MoneyText(salesRevenue + p.revenue,
                      size: 16, weight: FontWeight.w700),
                ],
              ),
            ],
          ),
        ),
        );
      },
    );
  }
}

// ===========================================================================
// ACTIVITY — when the business came in.
//
// This replaces a month calendar that was the tallest thing on the page and
// always showed a month, whatever period was selected: picking "Today" still
// drew 31 squares, 30 of them outside the range and empty. A calendar is also
// the wrong instrument for the question. "Which hours are busy" and "which
// months are busy" are the same shape of question, and a row of bars answers
// both in a fraction of the height.
//
// The bars slice at whatever the period implies — hours for a day, days for a
// week or month, months for a year — so the axis is always readable and the
// chart always describes exactly the range in the header.
// ===========================================================================

/// One fixed colour per source, used by the chart, the chips and the table, so
/// a colour means the same thing everywhere on the page.
const _sourceColors = <String, Color>{
  'pos': AppColors.brand600,
  'storefront': AppColors.info,
  'agent': AppColors.sage700,
  'phone': AppColors.warning,
  'preorder': AppColors.charcoal400,
};
Color _sourceColor(String id) => _sourceColors[id] ?? AppColors.charcoal400;

/// Bucket key -> axis label, in the vocabulary of the period being shown.
/// Keys are `YYYY-MM-DDTHH`, `YYYY-MM-DD` or `YYYY-MM`.
String _bucketLabel(String key, String granularity) {
  try {
    if (granularity == 'hourly') {
      final h = int.parse(key.substring(11, 13));
      // 12-hour, because that is how a shop talks about its day.
      final suffix = h < 12 ? 'am' : 'pm';
      final hour = h % 12 == 0 ? 12 : h % 12;
      return '$hour$suffix';
    }
    if (granularity == 'monthly') {
      return DateFormat('MMM').format(DateTime.parse('$key-01'));
    }
    final d = DateTime.parse(key);
    return granularity == 'weekly'
        ? DateFormat('d MMM').format(d)
        : DateFormat('d').format(d);
  } catch (_) {
    return key;
  }
}

class _ActivitySection extends ConsumerWidget {
  const _ActivitySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perf = ref.watch(performanceProvider);
    final filter = ref.watch(performanceSourceFilterProvider);
    final metric = ref.watch(performanceMetricProvider);
    final view = ref.watch(performanceViewProvider);

    return ReportBlock(
      title: 'Activity',
      child: AsyncValueView<PerformanceReport>(
        value: perf,
        onRetry: () => ref.invalidate(performanceProvider),
        loading: const SizedBox(height: 150, child: SkeletonLines(lines: 4)),
        data: (p) {
          // Filtering reads the source's own buckets the server already sent,
          // so isolating a channel costs no round trip.
          final source = filter == null
              ? null
              : p.sources.where((s) => s.id == filter).firstOrNull;
          final buckets = source?.buckets ?? p.buckets;
          if (buckets.isEmpty && view == 'chart') {
            return AppCard(
              child: SizedBox(
                height: 92,
                child: Center(
                  child: Text(
                    'Nothing came in during this period.',
                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                ),
              ),
            );
          }
          double value(PerfBucket b) => metric == 'orders' ? b.orders.toDouble() : b.revenue;
          final max = buckets.fold<double>(0, (m, b) => math.max(m, value(b)));

          return AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _ViewTabs(
                      value: view,
                      onChanged: (v) =>
                          ref.read(performanceViewProvider.notifier).state = v,
                    ),
                    const Spacer(),
                    _MetricToggle(
                      value: metric,
                      onChanged: (v) =>
                          ref.read(performanceMetricProvider.notifier).state = v,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (view == 'calendar')
                  _CalendarView(report: p, metric: metric, source: source)
                else if (view == 'hours')
                  _HourGridView(report: p, metric: metric)
                else ...[
                Text(
                  _axisCaption(p.granularity),
                  style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 96,
                  child: LayoutBuilder(
                    builder: (context, c) {
                      // Every bar shares the width; a day of 24 gets thin bars,
                      // a week of 7 gets broad ones, and neither needs a scroll.
                      final gap = buckets.length > 20 ? 2.0 : 4.0;
                      final w = math.max(
                          2.0, (c.maxWidth - gap * (buckets.length - 1)) / buckets.length);
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < buckets.length; i++) ...[
                            if (i > 0) SizedBox(width: gap),
                            _Bar(
                              width: w,
                              fraction: max > 0 ? value(buckets[i]) / max : 0,
                              color: _sourceColor(filter ?? 'pos'),
                              tinted: filter == null,
                              tooltip: '${_bucketLabel(buckets[i].key, p.granularity)} · '
                                  '${metric == 'orders' ? '${buckets[i].orders} order${buckets[i].orders == 1 ? '' : 's'}' : Formatters.money(buckets[i].revenue)}',
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 6),
                _AxisLabels(buckets: buckets, granularity: p.granularity),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  static String _axisCaption(String g) => switch (g) {
        'hourly' => 'By hour',
        'weekly' => 'By week',
        'monthly' => 'By month',
        _ => 'By day',
      };
}

/// One bar. Kept as its own widget so the tooltip and the rounded cap are
/// described once rather than inside a loop.
class _Bar extends StatelessWidget {
  const _Bar({
    required this.width,
    required this.fraction,
    required this.color,
    required this.tinted,
    required this.tooltip,
  });

  final double width;
  final double fraction;
  final Color color;

  /// Unfiltered bars are drawn in the brand colour at a lighter weight, so an
  /// isolated source reads as a deliberate change of state rather than a
  /// different chart.
  final bool tinted;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    // An empty bucket still draws a hairline: a flat baseline says "we were
    // open and nothing happened", where a gap looks like missing data.
    final h = fraction <= 0 ? 2.0 : math.max(3.0, fraction * 96);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 200),
      child: Container(
        width: width,
        height: h,
        decoration: BoxDecoration(
          color: fraction <= 0
              ? AppColors.charcoal200
              : (tinted ? color.withValues(alpha: 0.85) : color),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        ),
      ),
    );
  }
}

/// Sparse axis labels: every bucket labelled is unreadable at 24 or 31 columns,
/// so this shows the first, the last and a few in between.
class _AxisLabels extends StatelessWidget {
  const _AxisLabels({required this.buckets, required this.granularity});
  final List<PerfBucket> buckets;
  final String granularity;

  @override
  Widget build(BuildContext context) {
    final step = (buckets.length / 6).ceil().clamp(1, buckets.length);
    return Row(
      children: [
        for (var i = 0; i < buckets.length; i++)
          Expanded(
            child: Text(
              i % step == 0 || i == buckets.length - 1
                  ? _bucketLabel(buckets[i].key, granularity)
                  : '',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: const TextStyle(fontSize: 10, color: AppColors.charcoal400),
            ),
          ),
      ],
    );
  }
}

class _MetricToggle extends StatelessWidget {
  const _MetricToggle({required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, label) in const [('revenue', 'Revenue'), ('orders', 'Orders')])
            GestureDetector(
              onTap: () => onChanged(id),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: value == id ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: value == id ? FontWeight.w700 : FontWeight.w500,
                    color: value == id ? AppColors.charcoal900 : AppColors.charcoal500,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ===========================================================================
// WHERE IT CAME FROM — the question the page could not previously answer.
//
// A shop running a counter, a storefront and a WhatsApp agent is running three
// businesses and paying for all of them. This says which one is worth it, in
// orders as well as money: a channel that brings ten orders and collects on
// three is a different problem from one that brings three and collects on three.
// ===========================================================================

class _SourceSection extends ConsumerWidget {
  const _SourceSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perf = ref.watch(performanceProvider);
    final filter = ref.watch(performanceSourceFilterProvider);
    final metric = ref.watch(performanceMetricProvider);

    return ReportBlock(
      title: 'Where it came from',
      child: AsyncValueView<PerformanceReport>(
        value: perf,
        onRetry: () => ref.invalidate(performanceProvider),
        loading: const SizedBox(height: 120, child: SkeletonLines(lines: 3)),
        data: (p) {
          if (p.sources.isEmpty) {
            return AppCard(
              child: SizedBox(
                height: 72,
                child: Center(
                  child: Text(
                    'No orders yet, so there is nothing to compare.',
                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                ),
              ),
            );
          }
          final total = metric == 'orders'
              ? p.orders.toDouble()
              : p.sources.fold<double>(0, (s, x) => s + x.revenue);
          return AppCard(
            child: Column(
              children: [
                for (var i = 0; i < p.sources.length; i++) ...[
                  if (i > 0) const Divider(height: 18),
                  _SourceRow(
                    source: p.sources[i],
                    share: total > 0
                        ? (metric == 'orders'
                                ? p.sources[i].orders / total
                                : p.sources[i].revenue / total)
                            .clamp(0.0, 1.0)
                        : 0,
                    metric: metric,
                    selected: filter == p.sources[i].id,
                    onTap: () => ref
                        .read(performanceSourceFilterProvider.notifier)
                        .state = filter == p.sources[i].id ? null : p.sources[i].id,
                  ),
                ],
                if (filter != null) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => ref
                          .read(performanceSourceFilterProvider.notifier)
                          .state = null,
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('Show every source'),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.source,
    required this.share,
    required this.metric,
    required this.selected,
    required this.onTap,
  });

  final PerfSource source;
  final double share;
  final String metric;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = _sourceColor(source.id);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    source.label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  metric == 'orders'
                      ? '${Formatters.number(source.orders)} order${source.orders == 1 ? '' : 's'}'
                      : Formatters.money(source.revenue),
                  style: AppTypography.mono(size: 13, weight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: share,
                minHeight: 6,
                backgroundColor: AppColors.cream100,
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                Text(
                  // The secondary number is always the OTHER one, so a glance
                  // never leaves you with money and no idea how many orders
                  // made it — or the reverse.
                  metric == 'orders'
                      ? Formatters.money(source.revenue)
                      : '${Formatters.number(source.orders)} order${source.orders == 1 ? '' : 's'}',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
                ),
                const Spacer(),
                if (source.unpaid > 0)
                  Text('${Formatters.number(source.unpaid)} unpaid',
                      style: const TextStyle(fontSize: 11.5, color: AppColors.warning)),
                if (source.unpaid > 0 && source.cancelled > 0)
                  const Text('  ·  ',
                      style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400)),
                if (source.cancelled > 0)
                  Text('${Formatters.number(source.cancelled)} cancelled',
                      style: const TextStyle(fontSize: 11.5, color: AppColors.charcoal400)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Chart / Calendar / Hours. Three shapes of the same numbers, because they
/// answer different questions: when across the period, which dates, and which
/// hours of which days.
class _ViewTabs extends StatelessWidget {
  const _ViewTabs({required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  static const _tabs = [
    ('chart', Icons.bar_chart_rounded, 'Chart'),
    ('calendar', Icons.calendar_month_rounded, 'Calendar'),
    ('hours', Icons.grid_on_rounded, 'Hours'),
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (id, icon, label) in _tabs)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Tooltip(
              message: label,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onChanged(id),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  decoration: BoxDecoration(
                    color: value == id ? AppColors.brand50 : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon,
                      size: 17,
                      color: value == id ? AppColors.brand700 : AppColors.charcoal400),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Shading for an intensity cell: cream at nothing, full source colour at the
/// busiest. One ramp, used by both the calendar and the hour grid, so "darker
/// is busier" means the same thing in both.
Color _shade(double fraction, Color base) => fraction <= 0
    ? AppColors.cream100
    : Color.lerp(AppColors.cream100, base, 0.18 + fraction * 0.82)!;

/// The month calendar, back by request — same information as before, at about a
/// third of the height. Cells are fixed at 30px rather than square, which is
/// what made the old one fill the screen: a 6-row month of square cells on a
/// wide window is 600px of mostly empty tiles.
class _CalendarView extends ConsumerWidget {
  const _CalendarView({required this.report, required this.metric, required this.source});
  final PerformanceReport report;
  final String metric;
  final PerfSource? source;

  static const _labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Daily buckets are always sent, so a year can be paged month by month
    // without another request.
    final rows = source?.buckets ?? report.days;
    final byDate = <DateTime, PerfBucket>{};
    for (final b in rows) {
      final d = DateTime.tryParse(b.key.length >= 10 ? b.key.substring(0, 10) : b.key);
      if (d != null) byDate[DateTime(d.year, d.month, d.day)] = b;
    }
    if (byDate.isEmpty) {
      return const SizedBox(
        height: 90,
        child: Center(
          child: Text('Nothing came in during this period.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal500)),
        ),
      );
    }

    final dates = byDate.keys.toList()..sort();
    final first = DateTime(dates.first.year, dates.first.month);
    final last = DateTime(dates.last.year, dates.last.month);
    var month = ref.watch(performanceCalendarMonthProvider) ?? last;
    if (month.isBefore(first)) month = first;
    if (month.isAfter(last)) month = last;

    double value(PerfBucket b) => metric == 'orders' ? b.orders.toDouble() : b.revenue;
    final max = byDate.values.fold<double>(0, (m, b) => math.max(m, value(b)));
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = DateTime(month.year, month.month, 1).weekday - 1; // Mon = 0
    final base = _sourceColor(source?.id ?? 'pos');

    return Column(
      children: [
        Row(
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: month.isAfter(first)
                  ? () => ref.read(performanceCalendarMonthProvider.notifier).state =
                      DateTime(month.year, month.month - 1)
                  : null,
              icon: const Icon(Icons.chevron_left_rounded, size: 20),
            ),
            Expanded(
              child: Text(DateFormat('MMMM yyyy').format(month),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: month.isBefore(last)
                  ? () => ref.read(performanceCalendarMonthProvider.notifier).state =
                      DateTime(month.year, month.month + 1)
                  : null,
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            for (final l in _labels)
              Expanded(
                child: Text(l,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 10, color: AppColors.charcoal400)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var week = 0; week < ((leading + daysInMonth) / 7).ceil(); week++)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Builder(builder: (context) {
                      final dayNum = week * 7 + i - leading + 1;
                      if (dayNum < 1 || dayNum > daysInMonth) {
                        return const SizedBox(height: 30);
                      }
                      final date = DateTime(month.year, month.month, dayNum);
                      final b = byDate[date];
                      final v = b == null ? 0.0 : value(b);
                      return Tooltip(
                        message: b == null
                            ? '${DateFormat('EEE d MMM').format(date)} · nothing'
                            : '${DateFormat('EEE d MMM').format(date)} · '
                                '${metric == 'orders' ? '${b.orders} order${b.orders == 1 ? '' : 's'}' : Formatters.money(b.revenue)}',
                        child: Container(
                          height: 30,
                          margin: const EdgeInsets.symmetric(horizontal: 1.5),
                          decoration: BoxDecoration(
                            color: _shade(max > 0 ? v / max : 0, base),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '$dayNum',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: v > 0 ? FontWeight.w700 : FontWeight.w400,
                              color: max > 0 && v / max > 0.55
                                  ? Colors.white
                                  : AppColors.charcoal600,
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Weekday x hour. The view neither of the others can give: a restaurant's
/// week has shapes in it — a Friday dinner rush, a dead Monday lunch — and they
/// only appear when the two axes are crossed.
class _HourGridView extends StatelessWidget {
  const _HourGridView({required this.report, required this.metric});
  final PerformanceReport report;
  final String metric;

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    if (report.hourGrid.isEmpty) {
      return const SizedBox(
        height: 90,
        child: Center(
          child: Text('Nothing came in during this period.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal500)),
        ),
      );
    }
    double value(PerfHourCell c) => metric == 'orders' ? c.orders.toDouble() : c.revenue;
    final grid = <int, Map<int, PerfHourCell>>{};
    var max = 0.0;
    for (final c in report.hourGrid) {
      (grid[c.weekday] ??= {})[c.hour] = c;
      max = math.max(max, value(c));
    }

    // Only the hours the shop actually trades, so a 24-column grid does not
    // spend two thirds of its width on the middle of the night.
    var from = 23, to = 0;
    for (final c in report.hourGrid) {
      if (value(c) <= 0) continue;
      from = math.min(from, c.hour);
      to = math.max(to, c.hour);
    }
    if (from > to) {
      from = 8;
      to = 20;
    }
    final hours = [for (var h = from; h <= to; h++) h];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Busiest hours of the week',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        const SizedBox(height: 10),
        for (var d = 0; d < 7; d++)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              children: [
                SizedBox(
                  width: 30,
                  child: Text(_days[d],
                      style: const TextStyle(fontSize: 10, color: AppColors.charcoal500)),
                ),
                for (final h in hours)
                  Expanded(
                    child: Builder(builder: (context) {
                      final c = grid[d]?[h];
                      final v = c == null ? 0.0 : value(c);
                      return Tooltip(
                        message: '${_days[d]} ${h % 12 == 0 ? 12 : h % 12}${h < 12 ? 'am' : 'pm'} · '
                            '${c == null ? 'nothing' : (metric == 'orders' ? '${c.orders} order${c.orders == 1 ? '' : 's'}' : Formatters.money(c.revenue))}',
                        child: Container(
                          height: 18,
                          margin: const EdgeInsets.symmetric(horizontal: 1),
                          decoration: BoxDecoration(
                            color: _shade(max > 0 ? v / max : 0, AppColors.brand600),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      );
                    }),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Row(
          children: [
            const SizedBox(width: 30),
            for (final h in hours)
              Expanded(
                child: Text(
                  hours.length <= 14 || h % 2 == 0
                      ? '${h % 12 == 0 ? 12 : h % 12}${h < 12 ? 'a' : 'p'}'
                      : '',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: const TextStyle(fontSize: 9, color: AppColors.charcoal400),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
