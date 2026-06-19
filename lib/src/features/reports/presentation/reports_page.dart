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
import '../../../models/session.dart';
import '../../branches/data/branches_repository.dart';
import '../data/reports_repository.dart';
import 'report_range_selector.dart';

class ReportsPage extends ConsumerWidget {
  const ReportsPage({super.key});

  static const _periodLabels = {
    ReportPeriod.day: 'Today',
    ReportPeriod.month: 'This month',
    ReportPeriod.year: 'This year',
    ReportPeriod.allTime: 'All time',
    ReportPeriod.custom: 'Custom range',
    ReportPeriod.session: 'Session report',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(reportPeriodProvider);
    final selectedSession = ref.watch(reportSelectedSessionProvider);
    final isSession = period == ReportPeriod.session;
    final subtitle = isSession && selectedSession != null
        ? selectedSession.label
        : _periodLabels[period]!;
    return RefreshIndicator(
      onRefresh: () async {
        if (isSession) {
          ref.invalidate(recentSessionsProvider);
          ref.invalidate(sessionReportProvider);
          if (ref.read(reportSelectedSessionProvider) != null) {
            await ref.read(sessionReportProvider.future);
          }
          return;
        }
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
          Text(subtitle,
              style: const TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 16),
          const ReportRangeSelector(),
          const SizedBox(height: 20),
          if (isSession)
            const _SessionReportView()
          else ...[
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
        ],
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

// ==================== SESSION (shift) REPORT ====================

/// Body shown when the report period is [ReportPeriod.session]: a full shift /
/// Z-report for one POS session. Sales are scoped by sessionId on the server,
/// so a shift that runs past midnight stays a single report.
class _SessionReportView extends ConsumerWidget {
  const _SessionReportView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(reportSelectedSessionProvider);
    if (selected == null) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Sales by session', style: AppTypography.display(size: 18)),
            const SizedBox(height: 6),
            const Text(
              'View one register shift as a single report — even when it runs '
              'past midnight into the next day.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => ReportRangeSelector.pickSession(context, ref),
              icon: const Icon(Icons.point_of_sale_rounded, size: 18),
              label: const Text('Choose a session'),
            ),
          ],
        ),
      );
    }
    final report = ref.watch(sessionReportProvider);
    return AsyncValueView<SessionReport>(
      value: report,
      onRetry: () => ref.invalidate(sessionReportProvider),
      loading: const SizedBox(height: 240, child: SkeletonLines(lines: 6)),
      data: (r) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SessionHeaderCard(session: r.session),
          const SizedBox(height: 20),
          _SessionSummaryCard(report: r),
          const SizedBox(height: 20),
          _SessionCashCard(session: r.session),
          const SizedBox(height: 20),
          _SessionRowsSection(
            title: 'Top products',
            rows: r.topProducts,
            rowBuilder: (m) => _Row(
              label: (m['productName'] ?? '').toString(),
              sub: '${asInt(m['quantity'])} sold',
              value: asDouble(m['revenue']),
            ),
          ),
          _SessionRowsSection(
            title: 'Sales by category',
            rows: r.byCategory,
            rowBuilder: (m) => _Row(
              label: (m['categoryName'] ?? 'Uncategorized').toString(),
              sub: '${asDouble(m['percentage']).toStringAsFixed(0)}%',
              value: asDouble(m['revenue']),
            ),
          ),
          _SessionRowsSection(
            title: 'Payment methods',
            rows: r.paymentMethods,
            rowBuilder: (m) => _Row(
              label: (m['method'] ?? '').toString(),
              sub: '${asInt(m['count'])} txns',
              value: asDouble(m['total']),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionHeaderCard extends StatelessWidget {
  const _SessionHeaderCard({required this.session});
  final POSSession session;

  @override
  Widget build(BuildContext context) {
    final end = session.closedAt ?? DateTime.now();
    final dur = end.difference(session.openedAt);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Session ${session.sessionNumber}',
                    style: AppTypography.display(size: 18)),
              ),
              _SessionStatusPill(isOpen: session.isOpen),
            ],
          ),
          const SizedBox(height: 14),
          _MetaLine(
            icon: Icons.login_rounded,
            label: 'Opened',
            value: _stamp(session.openedAt, session.openedBy?.name),
          ),
          const SizedBox(height: 6),
          _MetaLine(
            icon: Icons.logout_rounded,
            label: session.isOpen ? 'Status' : 'Closed',
            value: session.isOpen
                ? 'Still open'
                : _stamp(session.closedAt, session.closedBy?.name),
          ),
          const SizedBox(height: 6),
          _MetaLine(
            icon: Icons.schedule_rounded,
            label: 'Duration',
            value: _formatDuration(dur),
          ),
        ],
      ),
    );
  }

  static String _stamp(DateTime? when, String? who) {
    if (when == null) return '—';
    final w = Formatters.dateTime(when);
    return (who != null && who.isNotEmpty) ? '$w · $who' : w;
  }

  /// Whole duration, days included — the point is that a shift may span days.
  static String _formatDuration(Duration d) {
    if (d.isNegative) return '—';
    final days = d.inDays;
    final hours = d.inHours % 24;
    final mins = d.inMinutes % 60;
    if (days > 0) return '${days}d ${hours}h ${mins}m';
    if (hours > 0) return '${hours}h ${mins}m';
    return '${mins}m';
  }
}

class _SessionStatusPill extends StatelessWidget {
  const _SessionStatusPill({required this.isOpen});
  final bool isOpen;

  @override
  Widget build(BuildContext context) {
    final color = isOpen ? AppColors.brand600 : AppColors.charcoal500;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(isOpen ? 'OPEN' : 'CLOSED',
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine(
      {required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.charcoal400),
        const SizedBox(width: 8),
        SizedBox(
          width: 64,
          child: Text(label,
              style: const TextStyle(
                  fontSize: 12, color: AppColors.charcoal500)),
        ),
        Expanded(
          child: Text(value,
              style:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ),
      ],
    );
  }
}

class _SessionSummaryCard extends StatelessWidget {
  const _SessionSummaryCard({required this.report});
  final SessionReport report;

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: 'Sales',
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _Stat(
                    label: 'Revenue',
                    child: MoneyText(report.revenue, size: 18)),
                _statDivider(),
                _Stat(
                  label: 'Orders',
                  child: Text(Formatters.number(report.orders),
                      style: AppTypography.mono(
                          size: 18, weight: FontWeight.w700)),
                ),
                _statDivider(),
                _Stat(
                    label: 'Avg order',
                    child: MoneyText(report.avgOrder, size: 18)),
              ],
            ),
            if (report.voidedCount > 0) ...[
              const SizedBox(height: 10),
              Text(
                  '${report.voidedCount} voided sale${report.voidedCount == 1 ? '' : 's'} excluded',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ],
        ),
      ),
    );
  }
}

class _SessionCashCard extends StatelessWidget {
  const _SessionCashCard({required this.session});
  final POSSession session;

  @override
  Widget build(BuildContext context) {
    final variance = session.cashDifference;
    return _Section(
      title: 'Cash reconciliation',
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _Stat(
                    label: 'Opening',
                    child: MoneyText(session.openingCash, size: 16)),
                _statDivider(),
                _Stat(
                  label: 'Expected',
                  child: session.expectedCash != null
                      ? MoneyText(session.expectedCash!, size: 16)
                      : const _Dash(),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _Stat(
                  label: 'Closing',
                  child: session.closingCash != null
                      ? MoneyText(session.closingCash!, size: 16)
                      : const _Dash(),
                ),
                _statDivider(),
                _Stat(
                  label: 'Over / short',
                  child: variance != null
                      ? MoneyText(variance, size: 16, color: _varColor(variance))
                      : const _Dash(),
                ),
              ],
            ),
            if (session.isOpen) ...[
              const SizedBox(height: 12),
              const Text(
                  'Session still open — closing & variance appear after it is '
                  'closed.',
                  style:
                      TextStyle(fontSize: 11, color: AppColors.charcoal500)),
            ],
          ],
        ),
      ),
    );
  }

  static Color _varColor(double v) {
    if (v < -0.005) return AppColors.danger;
    if (v > 0.005) return AppColors.warning;
    return AppColors.success;
  }
}

/// Like [_ReportSection] but renders an already-loaded list (the session report
/// returns all sections in one payload, so there's no per-section provider).
class _SessionRowsSection extends StatelessWidget {
  const _SessionRowsSection(
      {required this.title, required this.rows, required this.rowBuilder});
  final String title;
  final List<Map<String, dynamic>> rows;
  final Widget Function(Map<String, dynamic>) rowBuilder;

  @override
  Widget build(BuildContext context) {
    return _Section(
      title: title,
      child: rows.isEmpty
          ? const _EmptyRow()
          : _RowsCard(rows: rows, rowBuilder: rowBuilder),
    );
  }
}

class _Dash extends StatelessWidget {
  const _Dash();
  @override
  Widget build(BuildContext context) =>
      Text('—', style: AppTypography.mono(size: 16, weight: FontWeight.w700));
}

Widget _statDivider() => Container(
      width: 1,
      height: 34,
      color: AppColors.cream200,
      margin: const EdgeInsets.symmetric(horizontal: 8),
    );
