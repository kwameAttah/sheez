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
import 'report_widgets.dart';

/// Kitchen report: what the sold dishes cost in ingredients versus what they
/// sold for (food-cost %), the ingredients used, and the value of waste.
class KitchenReportPage extends ConsumerWidget {
  const KitchenReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Kitchen',
      refresh: [foodCostReportProvider, wasteReportProvider],
      children: const [
        _FoodCostSection(),
        _WasteSection(),
      ],
    );
  }
}

class _FoodCostSection extends ConsumerWidget {
  const _FoodCostSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(foodCostReportProvider);
    return ReportBlock(
      title: 'Food cost',
      child: AsyncValueView<FoodCostReport>(
        value: data,
        onRetry: () => ref.invalidate(foodCostReportProvider),
        loading: const SizedBox(height: 90, child: SkeletonLines(lines: 3)),
        isEmpty: (d) => d.isEmpty,
        empty: const ReportEmptyRow(),
        data: (report) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppCard(
              child: Row(
                children: [
                  ReportStat(
                    label: 'Ingredient cost',
                    child: MoneyText(report.totalIngredientCost, size: 18),
                  ),
                  reportStatDivider(),
                  ReportStat(
                    label: 'Sales revenue',
                    child: MoneyText(report.totalSalesRevenue, size: 18),
                  ),
                  reportStatDivider(),
                  ReportStat(
                    label: 'Food cost %',
                    child: Text(
                      '${report.foodCostPercent.toStringAsFixed(1)}%',
                      style: AppTypography.mono(
                        size: 18,
                        weight: FontWeight.w700,
                        color: report.foodCostPercent > 40
                            ? AppColors.danger
                            : AppColors.charcoal800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Food cost % is what your ingredients cost as a share of sales. '
              'Lower is better — most kitchens aim for 30–35%.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            if (report.byIngredient.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('Ingredient usage',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal600)),
              const SizedBox(height: 8),
              ReportRowsCard(
                rows: report.byIngredient,
                rowBuilder: (m) => ReportRow(
                  label: (m['ingredientName'] ?? 'Ingredient').toString(),
                  sub:
                      '${Formatters.number(asDouble(m['usageQuantity']))} ${(m['unit'] ?? '').toString()} used',
                  value: asDouble(m['totalCost']),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WasteSection extends ConsumerWidget {
  const _WasteSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(wasteReportProvider);
    return ReportBlock(
      title: 'Waste',
      child: AsyncValueView<WasteReport>(
        value: data,
        onRetry: () => ref.invalidate(wasteReportProvider),
        loading: const SizedBox(height: 80, child: SkeletonLines(lines: 2)),
        isEmpty: (d) => d.isEmpty,
        empty: const ReportEmptyRow(),
        data: (report) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppCard(
              child: Row(
                children: [
                  ReportStat(
                    label: 'Value lost',
                    child: MoneyText(report.totalCost,
                        size: 18, color: AppColors.danger),
                  ),
                  reportStatDivider(),
                  ReportStat(
                    label: 'Waste entries',
                    child: Text(Formatters.number(report.totalLogs.toDouble()),
                        style: AppTypography.mono(
                            size: 18, weight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
            if (report.byReason.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('By reason',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal600)),
              const SizedBox(height: 8),
              ReportRowsCard(
                rows: report.byReason,
                rowBuilder: (m) => ReportRow(
                  label: _prettyReason((m['reason'] ?? '').toString()),
                  sub: '${asInt(m['count'])} entries',
                  value: asDouble(m['totalCost']),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// SPOILAGE → Spoilage, OVER_PREP → Over prep, etc.
  static String _prettyReason(String raw) {
    if (raw.isEmpty) return 'Other';
    final words = raw.toLowerCase().split('_');
    return words
        .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }
}
