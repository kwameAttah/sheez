import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/json_utils.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Stock levels report: products at or below their minimum stock. Not
/// date-scoped — it reflects current inventory, so no period selector.
class StockReportPage extends ConsumerWidget {
  const StockReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Stock levels',
      subtitle: 'Current low-stock products',
      showRangeSelector: false,
      refresh: [lowStockReportProvider],
      children: [
        ReportSection(
          title: 'Low stock',
          provider: lowStockReportProvider,
          rowBuilder: (m) => ReportRow(
            label: (m['name'] ?? '').toString(),
            sub: 'min ${asInt(m['minStock'])}',
            value: asDouble(m['quantity']),
            valueIsMoney: false,
          ),
        ),
      ],
    );
  }
}
