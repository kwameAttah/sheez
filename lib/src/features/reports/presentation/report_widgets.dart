import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/reports_repository.dart';
import 'report_range_selector.dart';

/// Shared building blocks for the report pages. Reports used to be one long
/// page; they are now split per topic (Performance, Product sales, Payments,
/// Top customers, Stock levels, Shift report) under the "Reports" menu group,
/// all sharing these widgets and the global period selector.

/// Subtitle labels for the calendar periods.
const kReportPeriodLabels = <ReportPeriod, String>{
  ReportPeriod.day: 'Today',
  ReportPeriod.week: 'This week',
  ReportPeriod.month: 'This month',
  ReportPeriod.year: 'This year',
  ReportPeriod.allTime: 'All time',
  ReportPeriod.custom: 'Custom range',
  ReportPeriod.session: 'Session',
};

/// Common scaffold for a report page: title, period subtitle, the shared
/// range selector, and pull-to-refresh that invalidates [refresh].
class ReportScaffold extends ConsumerWidget {
  const ReportScaffold({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.showRangeSelector = true,
    this.refresh = const [],
  });

  final String title;

  /// Overrides the period-derived subtitle (e.g. for non-date-scoped pages).
  final String? subtitle;
  final bool showRangeSelector;

  /// Providers invalidated by pull-to-refresh.
  final List<ProviderOrFamily> refresh;
  final List<Widget> children;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(reportPeriodProvider);
    final sub = subtitle ?? kReportPeriodLabels[period] ?? '';
    return RefreshIndicator(
      onRefresh: () async {
        for (final p in refresh) {
          ref.invalidate(p);
        }
        // Give the invalidated providers a beat so the spinner doesn't vanish
        // before the reload starts.
        await Future<void>.delayed(const Duration(milliseconds: 400));
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(title, style: AppTypography.display(size: 26)),
          Text(sub, style: const TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 16),
          if (showRangeSelector) ...[
            const ReportRangeSelector(),
            const SizedBox(height: 20),
          ],
          ...children,
        ],
      ),
    );
  }
}

/// One labelled stat in a summary row.
class ReportStat extends StatelessWidget {
  const ReportStat({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

/// Thin vertical divider between [ReportStat]s.
Widget reportStatDivider() => Container(
      width: 1,
      height: 34,
      color: AppColors.cream200,
      margin: const EdgeInsets.symmetric(horizontal: 8),
    );

/// Section header + bottom spacing, shared by every report block.
class ReportBlock extends StatelessWidget {
  const ReportBlock({super.key, required this.title, required this.child});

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

/// Provider-driven rows section (title + async list card).
class ReportSection extends ConsumerWidget {
  const ReportSection({
    super.key,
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
    return ReportBlock(
      title: title,
      child: AsyncValueView<List<Map<String, dynamic>>>(
        value: data,
        onRetry: () => ref.invalidate(provider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.isEmpty,
        empty: const ReportEmptyRow(),
        data: (rows) => ReportRowsCard(rows: rows, rowBuilder: rowBuilder),
      ),
    );
  }
}

class ReportRowsCard extends StatelessWidget {
  const ReportRowsCard({super.key, required this.rows, required this.rowBuilder});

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

class ReportRow extends StatelessWidget {
  const ReportRow({
    super.key,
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

class ReportEmptyRow extends StatelessWidget {
  const ReportEmptyRow({super.key});

  @override
  Widget build(BuildContext context) {
    return const AppCard(
      child: Text('No data for this period.',
          style: TextStyle(color: AppColors.charcoal500)),
    );
  }
}
