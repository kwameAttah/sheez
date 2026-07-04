import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/json_utils.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/session.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Shift (session / Z-) report: one POS register shift as a single report —
/// even when it runs past midnight. Standalone page with its own session
/// picker; independent of the calendar period the other report pages share.
class ShiftReportPage extends ConsumerWidget {
  const ShiftReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(reportSelectedSessionProvider);
    return ReportScaffold(
      title: 'Shift report',
      subtitle: selected?.label ?? 'Pick a register session',
      showRangeSelector: false,
      refresh: [recentSessionsProvider, sessionReportProvider],
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: ActionChip(
            avatar: const Icon(Icons.point_of_sale_rounded, size: 18),
            label: Text(selected?.label ?? 'Choose a session'),
            onPressed: () => pickShiftSession(context, ref),
          ),
        ),
        const SizedBox(height: 20),
        if (selected == null)
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Sales by session', style: AppTypography.display(size: 18)),
                const SizedBox(height: 6),
                const Text(
                  'View one register shift as a single report — even when it '
                  'runs past midnight into the next day.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: () => pickShiftSession(context, ref),
                  icon: const Icon(Icons.point_of_sale_rounded, size: 18),
                  label: const Text('Choose a session'),
                ),
              ],
            ),
          )
        else
          const _SessionReportBody(),
      ],
    );
  }
}

/// Opens the recent-sessions picker and commits the selection. Dismiss is a
/// no-op. (Unlike the old single-page report, this does NOT touch the global
/// report period — the shift report is its own page now.)
Future<void> pickShiftSession(BuildContext context, WidgetRef ref) async {
  final picked = await showModalBottomSheet<SessionListItem>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _SessionPickerSheet(),
  );
  if (picked == null) return;
  ref.read(reportSelectedSessionProvider.notifier).state =
      (id: picked.id, label: 'Session ${picked.sessionNumber}');
}

class _SessionReportBody extends ConsumerWidget {
  const _SessionReportBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
            rowBuilder: (m) => ReportRow(
              label: (m['productName'] ?? '').toString(),
              sub: '${asInt(m['quantity'])} sold',
              value: asDouble(m['revenue']),
            ),
          ),
          _SessionRowsSection(
            title: 'Sales by category',
            rows: r.byCategory,
            rowBuilder: (m) => ReportRow(
              label: (m['categoryName'] ?? 'Uncategorized').toString(),
              sub: '${asDouble(m['percentage']).toStringAsFixed(0)}%',
              value: asDouble(m['revenue']),
            ),
          ),
          _SessionRowsSection(
            title: 'Payment methods',
            rows: r.paymentMethods,
            rowBuilder: (m) => ReportRow(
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
    return ReportBlock(
      title: 'Sales',
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ReportStat(
                    label: 'Revenue',
                    child: MoneyText(report.revenue, size: 18)),
                reportStatDivider(),
                ReportStat(
                  label: 'Orders',
                  child: Text(Formatters.number(report.orders),
                      style: AppTypography.mono(
                          size: 18, weight: FontWeight.w700)),
                ),
                reportStatDivider(),
                ReportStat(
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
    return ReportBlock(
      title: 'Cash reconciliation',
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ReportStat(
                    label: 'Opening',
                    child: MoneyText(session.openingCash, size: 16)),
                reportStatDivider(),
                ReportStat(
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
                ReportStat(
                  label: 'Closing',
                  child: session.closingCash != null
                      ? MoneyText(session.closingCash!, size: 16)
                      : const _Dash(),
                ),
                reportStatDivider(),
                ReportStat(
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

/// Like [ReportSection] but renders an already-loaded list (the session report
/// returns all sections in one payload, so there's no per-section provider).
class _SessionRowsSection extends StatelessWidget {
  const _SessionRowsSection(
      {required this.title, required this.rows, required this.rowBuilder});
  final String title;
  final List<Map<String, dynamic>> rows;
  final Widget Function(Map<String, dynamic>) rowBuilder;

  @override
  Widget build(BuildContext context) {
    return ReportBlock(
      title: title,
      child: rows.isEmpty
          ? const ReportEmptyRow()
          : ReportRowsCard(rows: rows, rowBuilder: rowBuilder),
    );
  }
}

class _Dash extends StatelessWidget {
  const _Dash();
  @override
  Widget build(BuildContext context) =>
      Text('—', style: AppTypography.mono(size: 16, weight: FontWeight.w700));
}

/// Bottom sheet listing recent sessions to scope the report to. Pops the chosen
/// [SessionListItem] (or null on dismiss).
class _SessionPickerSheet extends ConsumerWidget {
  const _SessionPickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(recentSessionsProvider);
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text('Choose a session',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            Flexible(
              child: AsyncValueView<List<SessionListItem>>(
                value: sessions,
                onRetry: () => ref.invalidate(recentSessionsProvider),
                loading: const Padding(
                    padding: EdgeInsets.all(20),
                    child: SkeletonLines(lines: 4)),
                isEmpty: (d) => d.isEmpty,
                empty: const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('No sessions in the last 60 days.',
                      style: TextStyle(color: AppColors.charcoal500)),
                ),
                data: (list) => ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final s = list[i];
                    return ListTile(
                      title: Text('Session ${s.sessionNumber}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(_subtitle(s)),
                      trailing: MoneyText(s.totalSales, size: 14),
                      onTap: () => Navigator.of(context).pop(s),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _subtitle(SessionListItem s) {
    final opened = Formatters.dateTime(s.openedAt);
    final who = s.openedBy.isNotEmpty ? ' · ${s.openedBy}' : '';
    final status = s.isOpen ? ' · OPEN' : '';
    return '$opened$who$status';
  }
}
