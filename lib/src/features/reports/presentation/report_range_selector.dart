import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/reports_repository.dart';

/// Period selector for the reports screens: Day / Month / Year / All time, plus
/// a **Custom** option that opens a date-range picker so a past day or window
/// can be pulled. Shared by the reports page and the branch-comparison page so
/// both keep one implementation (and a `custom` selection is always valid on
/// both SegmentedButtons). Mirrors the Sales page's custom-range UX.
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
              ButtonSegment(value: ReportPeriod.month, label: Text('Month')),
              ButtonSegment(value: ReportPeriod.year, label: Text('Year')),
              ButtonSegment(value: ReportPeriod.allTime, label: Text('All')),
              ButtonSegment(value: ReportPeriod.custom, label: Text('Custom')),
              ButtonSegment(
                  value: ReportPeriod.session, label: Text('Session')),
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
        if (period == ReportPeriod.session) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              avatar: const Icon(Icons.point_of_sale_rounded, size: 18),
              label: Text(
                  ref.watch(reportSelectedSessionProvider)?.label ??
                      'Pick a session'),
              onPressed: () => pickSession(context, ref),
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
    if (p == ReportPeriod.session) {
      // Switch straight to an already-picked session; otherwise open the
      // picker (committing the period only once a session is chosen).
      if (ref.read(reportSelectedSessionProvider) != null) {
        ref.read(reportPeriodProvider.notifier).state = ReportPeriod.session;
      } else {
        await pickSession(context, ref);
      }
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

  /// Opens the recent-sessions picker. Commits the selection and switches the
  /// report to session scope only if the user taps a session (dismiss is a
  /// no-op, leaving the current period untouched).
  static Future<void> pickSession(BuildContext context, WidgetRef ref) async {
    final picked = await showModalBottomSheet<SessionListItem>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _SessionPickerSheet(),
    );
    if (picked == null) return;
    ref.read(reportSelectedSessionProvider.notifier).state =
        (id: picked.id, label: 'Session ${picked.sessionNumber}');
    ref.read(reportPeriodProvider.notifier).state = ReportPeriod.session;
  }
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
