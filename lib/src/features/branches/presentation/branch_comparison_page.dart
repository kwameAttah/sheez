import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/json_utils.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../reports/data/reports_repository.dart';

/// Cross-branch comparison — revenue / orders / avg order / voids per branch for
/// the selected period. Port of
/// `client/src/features/reports/BranchComparisonPage.tsx`.
class BranchComparisonPage extends ConsumerWidget {
  const BranchComparisonPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(reportPeriodProvider);
    final rows = ref.watch(branchComparisonReportProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Branch comparison'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/reports'),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: SegmentedButton<ReportPeriod>(
              segments: const [
                ButtonSegment(value: ReportPeriod.day, label: Text('Today')),
                ButtonSegment(value: ReportPeriod.month, label: Text('Month')),
                ButtonSegment(value: ReportPeriod.year, label: Text('Year')),
                ButtonSegment(value: ReportPeriod.allTime, label: Text('All')),
              ],
              selected: {period},
              onSelectionChanged: (s) =>
                  ref.read(reportPeriodProvider.notifier).state = s.first,
              showSelectedIcon: false,
            ),
          ),
          Expanded(
            child: AsyncValueView<List<Map<String, dynamic>>>(
              value: rows,
              isEmpty: (d) => d.isEmpty,
              onRetry: () => ref.invalidate(branchComparisonReportProvider),
              data: (data) => ListView(
                padding: const EdgeInsets.all(16),
                children: [for (final r in data) _BranchRow(row: r)],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BranchRow extends StatelessWidget {
  const _BranchRow({required this.row});
  final Map<String, dynamic> row;

  @override
  Widget build(BuildContext context) {
    final name = (row['branchName'] ?? '').toString();
    final code = (row['branchCode'] ?? '').toString();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('$name  ·  $code',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                MoneyText(asDouble(row['revenue']), size: 16),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _metric('Orders', value: asInt(row['orders']).toString()),
                _metric('Avg order', money: asDouble(row['avgOrder'])),
                _metric('Voids', value: asInt(row['voids']).toString()),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, {String? value, double? money}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 11, color: AppColors.charcoal500)),
            const SizedBox(height: 2),
            if (money != null)
              MoneyText(money, size: 14)
            else
              Text(value ?? '',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );
}
