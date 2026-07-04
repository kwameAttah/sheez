import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/json_utils.dart';
import '../data/reports_repository.dart';
import 'report_widgets.dart';

/// Top-customers report: who spent the most in the selected period.
class CustomersReportPage extends ConsumerWidget {
  const CustomersReportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReportScaffold(
      title: 'Top customers',
      refresh: [topCustomersReportProvider],
      children: [
        ReportSection(
          title: 'Top customers',
          provider: topCustomersReportProvider,
          rowBuilder: (m) => ReportRow(
            label: (m['name'] ?? '').toString(),
            sub: '${asInt(m['totalOrders'])} orders',
            value: asDouble(m['totalSpent']),
          ),
        ),
      ],
    );
  }
}
