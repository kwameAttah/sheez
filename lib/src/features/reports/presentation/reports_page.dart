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
import '../data/reports_repository.dart';

class ReportsPage extends ConsumerWidget {
  const ReportsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(salesByProductReportProvider);
        ref.invalidate(salesByCategoryReportProvider);
        ref.invalidate(paymentMethodsReportProvider);
        ref.invalidate(lowStockReportProvider);
        ref.invalidate(topCustomersReportProvider);
        await ref.read(salesByProductReportProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Reports', style: AppTypography.display(size: 26)),
          const Text('Last 30 days',
              style: TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 20),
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
          _ReportSection(
            title: 'Payment methods',
            provider: paymentMethodsReportProvider,
            rowBuilder: (m) => _Row(
              label: (m['method'] ?? '').toString(),
              sub: '${asInt(m['count'])} txns',
              value: asDouble(m['total']),
            ),
          ),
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
            valueIsMoney: false,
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

class _ReportSection extends ConsumerWidget {
  const _ReportSection({
    required this.title,
    required this.provider,
    required this.rowBuilder,
    this.valueIsMoney = true,
  });

  final String title;
  final ProviderListenable<AsyncValue<List<Map<String, dynamic>>>> provider;
  final Widget Function(Map<String, dynamic>) rowBuilder;
  final bool valueIsMoney;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(provider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTypography.display(size: 18)),
          const SizedBox(height: 10),
          AsyncValueView<List<Map<String, dynamic>>>(
            value: data,
            loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
            isEmpty: (d) => d.isEmpty,
            empty: const _EmptyRow(),
            data: (rows) => AppCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < rows.length && i < 8; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                      child: rowBuilder(rows[i]),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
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
