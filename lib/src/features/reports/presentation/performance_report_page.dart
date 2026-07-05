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
      refresh: [salesSummaryProvider, preOrderRevenueProvider, monthHeatmapProvider],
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
        const _MonthHeatmapSection(),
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

class _MonthHeatmapSection extends ConsumerStatefulWidget {
  const _MonthHeatmapSection();

  @override
  ConsumerState<_MonthHeatmapSection> createState() =>
      _MonthHeatmapSectionState();
}

class _MonthHeatmapSectionState extends ConsumerState<_MonthHeatmapSection> {
  static const _labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// Tapped day, remembered per month so paging resets the selection.
  int? _selectedDay;
  DateTime? _selectedMonth;

  void _page(MonthHeatmap h, int delta) {
    ref.read(heatmapMonthOverrideProvider.notifier).state =
        DateTime(h.month.year, h.month.month + delta, 1);
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(monthHeatmapProvider);
    return ReportBlock(
      title: 'Busiest days',
      child: AsyncValueView<MonthHeatmap>(
        value: data,
        onRetry: () => ref.invalidate(monthHeatmapProvider),
        loading: const SizedBox(height: 220, child: SkeletonLines(lines: 5)),
        data: (h) {
          // Selection is per month; fall back to the busiest day.
          final selected = _selectedMonth == h.month ? _selectedDay : null;
          final focusDay = selected ?? h.busiestDay;
          return AppCard(
            child: Column(
              children: [
                _MonthPager(
                  month: h.month,
                  canPrev: h.canPrev,
                  canNext: h.canNext,
                  onPage: (delta) => _page(h, delta),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    for (final label in _labels)
                      Expanded(
                        child: Text(label,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 11, color: AppColors.charcoal500)),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                for (final week in _weeks(h)) ...[
                  Row(
                    children: [
                      for (final day in week)
                        Expanded(
                          child: day == null
                              ? const SizedBox()
                              : _DayCell(
                                  day: day,
                                  value: h.values[day] ?? 0,
                                  intensity: _intensity(h, day),
                                  inRange: day >= h.firstInRangeDay &&
                                      day <= h.lastInRangeDay,
                                  focused: day == focusDay,
                                  onTap: () => setState(() {
                                    _selectedDay = day;
                                    _selectedMonth = h.month;
                                  }),
                                ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                ],
                const SizedBox(height: 8),
                _HeatmapFooter(heatmap: h, selectedDay: selected),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Square-root ease so mid-volume days stay visibly warm next to the peak
  /// (11 vs 66 orders is 17% linear but 41% eased).
  double _intensity(MonthHeatmap h, int day) {
    final v = h.values[day] ?? 0;
    if (h.max <= 0 || v <= 0) return 0;
    return math.sqrt(v / h.max);
  }

  /// The month laid out as Mon–Sun weeks; null = padding outside the month.
  List<List<int?>> _weeks(MonthHeatmap h) {
    final cells = <int?>[
      for (var i = 1; i < h.month.weekday; i++) null,
      for (var d = 1; d <= h.daysInMonth; d++) d,
    ];
    while (cells.length % 7 != 0) {
      cells.add(null);
    }
    return [
      for (var i = 0; i < cells.length; i += 7) cells.sublist(i, i + 7),
    ];
  }
}

class _MonthPager extends StatelessWidget {
  const _MonthPager({
    required this.month,
    required this.canPrev,
    required this.canNext,
    required this.onPage,
  });

  final DateTime month;
  final bool canPrev;
  final bool canNext;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
          onPressed: canPrev ? () => onPage(-1) : null,
          icon: const Icon(Icons.chevron_left_rounded),
          visualDensity: VisualDensity.compact,
        ),
        Expanded(
          child: Text(
            DateFormat('MMMM y').format(month),
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        IconButton(
          onPressed: canNext ? () => onPage(1) : null,
          icon: const Icon(Icons.chevron_right_rounded),
          visualDensity: VisualDensity.compact,
        ),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.value,
    required this.intensity,
    required this.inRange,
    required this.focused,
    required this.onTap,
  });

  final int day;
  final double value;
  final double intensity;
  final bool inRange;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fill = !inRange
        ? AppColors.cream100
        : Color.lerp(AppColors.cream200, AppColors.brand500, intensity)!;
    final textColor = !inRange
        ? AppColors.charcoal400
        : intensity > 0.55
            ? Colors.white
            : AppColors.charcoal700;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: AspectRatio(
        aspectRatio: 1,
        child: InkWell(
          onTap: inRange ? onTap : null,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(8),
              border: focused
                  ? Border.all(color: AppColors.charcoal700, width: 1.6)
                  : null,
            ),
            alignment: Alignment.center,
            child: Text(
              '$day',
              style: AppTypography.mono(
                  size: 11,
                  weight: focused ? FontWeight.w700 : FontWeight.w500,
                  color: textColor),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeatmapFooter extends StatelessWidget {
  const _HeatmapFooter({required this.heatmap, required this.selectedDay});

  final MonthHeatmap heatmap;
  final int? selectedDay;

  @override
  Widget build(BuildContext context) {
    final h = heatmap;
    final day = selectedDay ?? h.busiestDay;
    final String detail;
    if (day == null) {
      detail = 'No orders in ${DateFormat('MMMM').format(h.month)}';
    } else {
      final date = DateTime(h.month.year, h.month.month, day);
      final orders = Formatters.number(h.values[day] ?? 0);
      final label = DateFormat('EEE d MMM').format(date);
      detail = selectedDay == null
          ? 'Busiest: $label · $orders orders'
          : '$label · $orders orders';
    }
    return Row(
      children: [
        Expanded(
          child: Text(detail,
              style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.charcoal600,
                  fontWeight: FontWeight.w600)),
        ),
        const Text('Less',
            style: TextStyle(fontSize: 10, color: AppColors.charcoal400)),
        const SizedBox(width: 4),
        for (final t in const [0.0, 0.25, 0.5, 0.75, 1.0])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1.5),
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: Color.lerp(AppColors.cream200, AppColors.brand500, t),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        const SizedBox(width: 4),
        const Text('More',
            style: TextStyle(fontSize: 10, color: AppColors.charcoal400)),
      ],
    );
  }
}
