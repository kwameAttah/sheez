import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/formatters.dart';
import '../data/reports_repository.dart';

/// Period selector for the reports screens: Day / Month / Year / All time, plus
/// a **Custom** option that opens a date-range picker so a past day or window
/// can be pulled. Shared by every report page and the branch-comparison page so
/// they keep one implementation (and a `custom` selection is always valid on
/// every SegmentedButton). The period lives in the global
/// [reportPeriodProvider], so switching pages keeps the selection.
///
/// The session (shift) report is its own page now — see `ShiftReportPage` —
/// so there is no Session segment here.
class ReportRangeSelector extends ConsumerWidget {
  const ReportRangeSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(reportPeriodProvider);
    final custom = ref.watch(reportCustomRangeProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ReportPeriod>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: ReportPeriod.day, label: Text('Day')),
              ButtonSegment(value: ReportPeriod.week, label: Text('Week')),
              ButtonSegment(value: ReportPeriod.month, label: Text('Month')),
              ButtonSegment(value: ReportPeriod.year, label: Text('Year')),
              ButtonSegment(value: ReportPeriod.allTime, label: Text('All')),
              ButtonSegment(value: ReportPeriod.custom, label: Text('Custom')),
            ],
            selected: {period},
            onSelectionChanged: (s) => _onSelect(context, ref, s.first),
          ),
        ),
        if (period == ReportPeriod.custom) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              avatar: const Icon(Icons.date_range_rounded, size: 18),
              label: Text(_rangeLabel(custom)),
              onPressed: () => _pickCustom(context, ref),
            ),
          ),
        ],
      ],
    );
  }

  /// Human label for the chip: a single day shows one date, a span shows both.
  static String _rangeLabel(({DateTime start, DateTime end})? r) {
    if (r == null) return 'Pick dates';
    final sameDay = r.start.year == r.end.year &&
        r.start.month == r.end.month &&
        r.start.day == r.end.day;
    return sameDay
        ? Formatters.date(r.start)
        : '${Formatters.date(r.start)} – ${Formatters.date(r.end)}';
  }

  Future<void> _onSelect(
      BuildContext context, WidgetRef ref, ReportPeriod p) async {
    if (p == ReportPeriod.custom) {
      await _pickCustom(context, ref);
      return;
    }
    ref.read(reportPeriodProvider.notifier).state = p;
  }

  /// Opens the range picker; commits `custom` only if the user picks a window
  /// (cancel leaves the current period untouched). Pick the same day twice for
  /// a single-day report (e.g. yesterday).
  Future<void> _pickCustom(BuildContext context, WidgetRef ref) async {
    final now = DateTime.now();
    final existing = ref.read(reportCustomRangeProvider);
    final initial = existing != null
        ? DateTimeRange(start: existing.start, end: existing.end)
        : DateTimeRange(start: now.subtract(const Duration(days: 6)), end: now);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange: initial,
    );
    if (picked == null) return;
    ref.read(reportCustomRangeProvider.notifier).state =
        (start: picked.start, end: picked.end);
    ref.read(reportPeriodProvider.notifier).state = ReportPeriod.custom;
  }
}
