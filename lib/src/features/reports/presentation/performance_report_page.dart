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

/// The calendar, in the unit the selected period implies.
///
/// A year of 365 day-squares is not a calendar anyone reads, so the grid shows
/// one step finer than the period and nothing finer: a year in months, a month
/// in days laid out as weeks, a week in days, a day in hours. That happens to
/// be exactly the granularity the chart already asked the server for, so the
/// same `buckets` drive both views and the per-source split of any cell is
/// already in hand — clicking one costs no request.
///
/// Width is capped rather than stretched. A month grid spread across a desktop
/// is seven columns of whitespace with a number lost in each; held to a
/// calendar's natural width it reads like a calendar.
class _CalendarView extends ConsumerStatefulWidget {
  const _CalendarView({required this.report, required this.metric, required this.source});
  final PerformanceReport report;
  final String metric;
  final PerfSource? source;

  @override
  ConsumerState<_CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends ConsumerState<_CalendarView> {
  String? _selected;

  static const _maxWidth = 460.0;
  static const _dayLabels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  double _value(PerfBucket b) =>
      widget.metric == 'orders' ? b.orders.toDouble() : b.revenue;

  @override
  Widget build(BuildContext context) {
    final p = widget.report;
    final buckets = widget.source?.buckets ?? p.buckets;
    final byKey = {for (final b in buckets) b.key: b};
    final max = buckets.fold<double>(0, (m, b) => math.max(m, _value(b)));
    final base = _sourceColor(widget.source?.id ?? 'pos');

    final Widget grid;
    switch (p.granularity) {
      case 'hourly':
        grid = _hours(byKey, max, base);
      case 'monthly':
        grid = _months(byKey, max, base);
      default:
        grid = _days(byKey, max, base);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxWidth),
        child: Column(
          children: [
            grid,
            if (_selected != null) _Detail(
              bucketKey: _selected!,
              report: p,
              metric: widget.metric,
              granularity: p.granularity,
              onClose: () => setState(() => _selected = null),
            ),
          ],
        ),
      ),
    );
  }

  /// One cell. Shared by all three layouts so a tap, a shade and a selected
  /// ring are described once.
  Widget _cell({
    required String label,
    required String? key,
    required Map<String, PerfBucket> byKey,
    required double max,
    required Color base,
    double height = 30,
  }) {
    final b = key == null ? null : byKey[key];
    final v = b == null ? 0.0 : _value(b);
    final fraction = max > 0 ? v / max : 0.0;
    final selected = key != null && key == _selected;
    return GestureDetector(
      onTap: key == null ? null : () => setState(() => _selected = selected ? null : key),
      child: Container(
        height: height,
        margin: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(
          color: _shade(fraction, base),
          borderRadius: BorderRadius.circular(5),
          border: selected ? Border.all(color: AppColors.charcoal900, width: 1.5) : null,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: v > 0 ? FontWeight.w700 : FontWeight.w400,
            color: fraction > 0.55 ? Colors.white : AppColors.charcoal600,
          ),
        ),
      ),
    );
  }

  /// A day, in hours. Six columns keeps the block square-ish rather than a
  /// 24-wide strip nobody can hit with a finger.
  Widget _hours(Map<String, PerfBucket> byKey, double max, Color base) {
    final day = byKey.keys.isEmpty ? null : byKey.keys.first.substring(0, 10);
    return Column(
      children: [
        for (var row = 0; row < 4; row++)
          Row(
            children: [
              for (var col = 0; col < 6; col++)
                Expanded(
                  child: Builder(builder: (_) {
                    final h = row * 6 + col;
                    return _cell(
                      label: '${h % 12 == 0 ? 12 : h % 12}${h < 12 ? 'a' : 'p'}',
                      key: day == null ? null : '${day}T${h.toString().padLeft(2, '0')}',
                      byKey: byKey,
                      max: max,
                      base: base,
                      height: 34,
                    );
                  }),
                ),
            ],
          ),
      ],
    );
  }

  /// A year, in months. Four columns, three rows.
  Widget _months(Map<String, PerfBucket> byKey, double max, Color base) {
    final year = byKey.keys.isEmpty
        ? DateTime.now().year
        : int.tryParse(byKey.keys.first.substring(0, 4)) ?? DateTime.now().year;
    return Column(
      children: [
        for (var row = 0; row < 3; row++)
          Row(
            children: [
              for (var col = 0; col < 4; col++)
                Expanded(
                  child: Builder(builder: (_) {
                    final m = row * 4 + col + 1;
                    return _cell(
                      label: DateFormat('MMM').format(DateTime(year, m)),
                      key: '$year-${m.toString().padLeft(2, '0')}',
                      byKey: byKey,
                      max: max,
                      base: base,
                      height: 42,
                    );
                  }),
                ),
            ],
          ),
      ],
    );
  }

  /// A week or a month, in days — the familiar grid, with each ROW being a week
  /// and carrying its own total on the right. That is what makes a month
  /// "show weeks" without giving up the days inside them.
  Widget _days(Map<String, PerfBucket> byKey, double max, Color base) {
    final dates = byKey.keys.map(DateTime.tryParse).whereType<DateTime>().toList()..sort();
    final period = ref.watch(reportPeriodProvider);

    // A week shows its own seven days; anything longer pages by month.
    late final DateTime firstDay, lastDay;
    if (period == ReportPeriod.week) {
      final r = rangeFor(period, ref.watch(reportCustomRangeProvider));
      firstDay = DateTime(r.start.year, r.start.month, r.start.day);
      lastDay = firstDay.add(const Duration(days: 6));
    } else {
      final anchor = ref.watch(performanceCalendarMonthProvider) ??
          (dates.isEmpty ? DateTime.now() : dates.last);
      firstDay = DateTime(anchor.year, anchor.month, 1);
      lastDay = DateTime(anchor.year, anchor.month + 1, 0);
    }

    final leading = firstDay.weekday - 1; // Mon = 0
    final cells = leading + lastDay.difference(firstDay).inDays + 1;
    final rows = (cells / 7).ceil();

    final first = dates.isEmpty ? firstDay : DateTime(dates.first.year, dates.first.month);
    final last = dates.isEmpty ? firstDay : DateTime(dates.last.year, dates.last.month);
    final month = DateTime(firstDay.year, firstDay.month);

    return Column(
      children: [
        if (period != ReportPeriod.week)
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
        Row(
          children: [
            for (final l in _dayLabels)
              Expanded(
                child: Text(l,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 10, color: AppColors.charcoal400)),
              ),
            const SizedBox(width: 44),
          ],
        ),
        const SizedBox(height: 2),
        for (var row = 0; row < rows; row++)
          Row(
            children: [
              for (var col = 0; col < 7; col++)
                Expanded(
                  child: Builder(builder: (_) {
                    final n = row * 7 + col - leading;
                    final date = firstDay.add(Duration(days: n));
                    if (n < 0 || date.isAfter(lastDay)) return const SizedBox(height: 30);
                    return _cell(
                      label: '${date.day}',
                      key: DateFormat('yyyy-MM-dd').format(date),
                      byKey: byKey,
                      max: max,
                      base: base,
                    );
                  }),
                ),
              // The week's own total: the "weeks" of a month, without giving up
              // the days that make them up.
              SizedBox(
                width: 44,
                child: Builder(builder: (_) {
                  var sum = 0.0;
                  for (var col = 0; col < 7; col++) {
                    final n = row * 7 + col - leading;
                    final date = firstDay.add(Duration(days: n));
                    if (n < 0 || date.isAfter(lastDay)) continue;
                    final b = byKey[DateFormat('yyyy-MM-dd').format(date)];
                    if (b != null) sum += _value(b);
                  }
                  return Text(
                    sum <= 0
                        ? ''
                        : widget.metric == 'orders'
                            ? Formatters.number(sum.round())
                            : sum >= 1000
                            ? '${(sum / 1000).toStringAsFixed(sum >= 10000 ? 0 : 1)}k'
                            : sum.round().toString(),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 10, color: AppColors.charcoal500),
                  );
                }),
              ),
            ],
          ),
      ],
    );
  }
}

/// What one cell actually contained — including which channel it came from,
/// which is the question the whole page is about and which a shaded square
/// cannot answer on its own.
class _Detail extends StatelessWidget {
  const _Detail({
    required this.bucketKey,
    required this.report,
    required this.metric,
    required this.granularity,
    required this.onClose,
  });

  final String bucketKey;
  final PerformanceReport report;
  final String metric;
  final String granularity;
  final VoidCallback onClose;

  String get _label {
    try {
      if (granularity == 'hourly') {
        final d = DateTime.parse('${bucketKey.substring(0, 10)}T00:00:00');
        final h = int.parse(bucketKey.substring(11, 13));
        return '${DateFormat('EEE d MMM').format(d)}, '
            '${h % 12 == 0 ? 12 : h % 12}${h < 12 ? 'am' : 'pm'}';
      }
      if (granularity == 'monthly') {
        return DateFormat('MMMM yyyy').format(DateTime.parse('$bucketKey-01'));
      }
      return DateFormat('EEEE d MMMM').format(DateTime.parse(bucketKey));
    } catch (_) {
      return bucketKey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = report.buckets.where((b) => b.key == bucketKey).firstOrNull;
    final split = [
      for (final s in report.sources)
        (s, s.buckets.where((b) => b.key == bucketKey).firstOrNull),
    ].where((e) => e.$2 != null && (e.$2!.orders > 0 || e.$2!.revenue > 0)).toList();

    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_label,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded, size: 16),
              ),
            ],
          ),
          if (total == null)
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 4),
              child: Text('Nothing came in.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
            )
          else ...[
            Row(
              children: [
                Text(Formatters.money(total.revenue),
                    style: AppTypography.mono(size: 16, weight: FontWeight.w700)),
                const SizedBox(width: 12),
                Text(
                  '${Formatters.number(total.orders)} order${total.orders == 1 ? '' : 's'}'
                  '${total.unpaid > 0 ? ' · ${total.unpaid} unpaid' : ''}',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
                ),
              ],
            ),
            for (final (s, b) in split) ...[
              const SizedBox(height: 7),
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration:
                        BoxDecoration(color: _sourceColor(s.id), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(s.label,
                        style: const TextStyle(fontSize: 12, color: AppColors.charcoal600)),
                  ),
                  Text(
                    metric == 'orders'
                        ? '${b!.orders} order${b.orders == 1 ? '' : 's'}'
                        : Formatters.money(b!.revenue),
                    style: AppTypography.mono(size: 12, weight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ],
          ],
        ],
      ),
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
