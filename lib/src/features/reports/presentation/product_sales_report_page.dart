import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/json_utils.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Product sales report: best-selling products and revenue by category for the
/// selected period.
class ProductSalesReportPage extends ConsumerWidget {
  const ProductSalesReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Product sales',
      refresh: [
        salesByProductReportProvider,
        salesByCategoryReportProvider,
      ],
      children: [
        ReportSection(
          title: 'Top products',
          provider: salesByProductReportProvider,
          rowBuilder: (m) => ReportRow(
            label: (m['productName'] ?? '').toString(),
            sub: '${asInt(m['quantity'])} sold',
            value: asDouble(m['revenue']),
          ),
        ),
        ReportSection(
          title: 'Sales by category',
          provider: salesByCategoryReportProvider,
          rowBuilder: (m) => ReportRow(
            label: (m['categoryName'] ?? 'Uncategorized').toString(),
            sub: '${asDouble(m['percentage']).toStringAsFixed(0)}%',
            value: asDouble(m['revenue']),
          ),
        ),
      ],
    );
  }
}
