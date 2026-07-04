import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/json_utils.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Payments report: takings per payment method plus a compact trend of total
/// payments over the selected period.
class PaymentsReportPage extends ConsumerWidget {
  const PaymentsReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Payments',
      refresh: [paymentMethodsReportProvider],
      children: const [_PaymentMethodsSection()],
    );
  }
}

class _PaymentMethodsSection extends ConsumerWidget {
  const _PaymentMethodsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(paymentMethodsReportProvider);
    return ReportBlock(
      title: 'Payment methods',
      child: AsyncValueView<PaymentMethodsReport>(
        value: data,
        onRetry: () => ref.invalidate(paymentMethodsReportProvider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.summary.isEmpty,
        empty: const ReportEmptyRow(),
        data: (report) => Column(
          children: [
            ReportRowsCard(
              rows: report.summary,
              rowBuilder: (m) => ReportRow(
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
