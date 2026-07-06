import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../storefront/presentation/storefront_theme.dart';
import '../data/pre_order_models.dart';

/// The customer's month-view pre-order calendar. A net-new widget mirroring the
/// React `client/src/features/private-order/MonthCalendar.tsx`:
///
/// * paged by month (prev disabled before the current UTC month),
/// * Sunday-first 7-column grid with correct leading blanks (UTC weekday of the
///   1st of the month),
/// * a day is tappable only when [DayAvailability.orderable],
/// * selected → brand fill · orderable → light brand · disabled → muted grey ·
///   today → brand ring,
/// * a legend, and a footer chip showing the selected day's cutoffs.
///
/// All dates are treated as UTC `YYYY-MM-DD` (matching the API + the web page).
/// Reads the tenant [BrandPalette] from the enclosing [BrandScope].
class MonthAvailabilityCalendar extends StatelessWidget {
  const MonthAvailabilityCalendar({
    super.key,
    required this.days,
    required this.month,
    required this.selected,
    required this.onSelectDate,
    required this.onMonthChange,
    this.badges = const {},
    this.isLoading = false,
  });

  /// The visible month's availability (one entry per day of [month]).
  final List<DayAvailability> days;

  /// The visible month as `YYYY-MM`.
  final String month;

  /// The chosen day, compared by its calendar Y-M-D fields (pass a date whose
  /// year/month/day are the intended UTC date — e.g. `DateTime.utc(y, m, d)`).
  final DateTime? selected;

  /// Fires the tapped day as a plain `YYYY-MM-DD` string.
  final ValueChanged<String> onSelectDate;

  /// Fires the new visible month as a `YYYY-MM` string.
  final ValueChanged<String> onMonthChange;

  /// `YYYY-MM-DD` → item count in that day's basket; shown as a count pill so
  /// the customer sees which days they've already built (multi-day ordering).
  final Map<String, int> badges;

  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final palette = BrandScope.of(context);
    final (y, m) = _parseMonth(month);
    final firstOfMonth = DateTime.utc(y, m, 1);
    final leadingBlanks = firstOfMonth.weekday % 7; // Sunday-first
    final monthLabel = DateFormat('MMMM yyyy').format(firstOfMonth);
    final canGoBack =
        _shiftMonth(month, -1).compareTo(_currentUtcMonth()) >= 0;

    final selectedYmd = selected == null ? null : _ymd(selected!);
    final todayYmd = _ymd(DateTime.now().toUtc());
    final selectedDay = _dayFor(selectedYmd);

    return Container(
      decoration: BoxDecoration(
        color: Sf.surface,
        borderRadius: BorderRadius.circular(Sf.radiusCard),
        boxShadow: Sf.warmShadow,
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(monthLabel, canGoBack),
          const SizedBox(height: 12),
          const _WeekdayHeaderRow(),
          const SizedBox(height: 8),
          if (isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 44),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            _grid(palette, leadingBlanks, selectedYmd, todayYmd),
          const SizedBox(height: 14),
          _legend(palette),
          if (selectedDay != null) ...[
            const SizedBox(height: 12),
            _CutoffChip(day: selectedDay),
          ],
        ],
      ),
    );
  }

  DayAvailability? _dayFor(String? ymd) {
    if (ymd == null) return null;
    for (final d in days) {
      if (d.date == ymd) return d;
    }
    return null;
  }

  Widget _header(String monthLabel, bool canGoBack) {
    return Row(
      children: [
        IconButton(
          onPressed:
              canGoBack ? () => onMonthChange(_shiftMonth(month, -1)) : null,
          icon: const Icon(Icons.chevron_left_rounded),
          color: Sf.ink700,
          disabledColor: Sf.ink400.withValues(alpha: 0.4),
          tooltip: 'Previous month',
        ),
        Expanded(
          child: Center(child: Text(monthLabel, style: Sf.display(18))),
        ),
        IconButton(
          onPressed: () => onMonthChange(_shiftMonth(month, 1)),
          icon: const Icon(Icons.chevron_right_rounded),
          color: Sf.ink700,
          tooltip: 'Next month',
        ),
      ],
    );
  }

  Widget _grid(
    BrandPalette palette,
    int leadingBlanks,
    String? selectedYmd,
    String todayYmd,
  ) {
    final cells = <Widget>[
      for (var i = 0; i < leadingBlanks; i++) const SizedBox.shrink(),
      for (final day in days)
        _DayTile(
          day: day,
          palette: palette,
          isSelected: day.date == selectedYmd,
          isToday: day.date == todayYmd,
          badgeCount: badges[day.date] ?? 0,
          onTap: day.orderable ? () => onSelectDate(day.date) : null,
        ),
    ];
    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 6,
      crossAxisSpacing: 6,
      children: cells,
    );
  }

  Widget _legend(BrandPalette palette) {
    return Wrap(
      spacing: 16,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _LegendSwatch(color: palette.brand50, label: 'Open for pre-order'),
        const _LegendSwatch(color: Sf.cream200, label: 'Closed / past deadline'),
      ],
    );
  }
}

// ---- date helpers (pure UTC calendar math, all `YYYY-MM(-DD)` strings) ----

String _pad2(int n) => n.toString().padLeft(2, '0');

/// `YYYY-MM-DD` from a DateTime's own calendar fields (no timezone shift).
String _ymd(DateTime d) => '${d.year}-${_pad2(d.month)}-${_pad2(d.day)}';

String _currentUtcMonth() {
  final now = DateTime.now().toUtc();
  return '${now.year}-${_pad2(now.month)}';
}

(int, int) _parseMonth(String month) {
  final parts = month.split('-');
  final now = DateTime.now().toUtc();
  final y = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? now.year;
  final m = int.tryParse(parts.length > 1 ? parts[1] : '') ?? now.month;
  return (y, m);
}

/// Shift a `YYYY-MM` string by [delta] months (Dart normalises the overflow).
String _shiftMonth(String month, int delta) {
  final (y, m) = _parseMonth(month);
  final d = DateTime.utc(y, m + delta, 1);
  return '${d.year}-${_pad2(d.month)}';
}

/// A single tappable day cell.
class _DayTile extends StatelessWidget {
  const _DayTile({
    required this.day,
    required this.palette,
    required this.isSelected,
    required this.isToday,
    required this.badgeCount,
    required this.onTap,
  });

  final DayAvailability day;
  final BrandPalette palette;
  final bool isSelected;
  final bool isToday;

  /// Item count in this day's basket (0 = no pill).
  final int badgeCount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dayNum = int.tryParse(day.date.split('-').last) ?? 0;

    final Color bg;
    final Color fg;
    if (isSelected) {
      bg = palette.brand500;
      fg = Colors.white;
    } else if (day.orderable) {
      bg = palette.brand50;
      fg = palette.brand700;
    } else {
      bg = Colors.transparent;
      fg = Sf.ink400;
    }

    final cell = DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: isToday && !isSelected
            ? Border.all(color: palette.brand400, width: 1.5)
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Center(
            child: Text('$dayNum',
                style: Sf.body(15, weight: FontWeight.w600, color: fg)),
          ),
        ),
      ),
    );

    if (badgeCount <= 0) return cell;
    return Stack(
      children: [
        Positioned.fill(child: cell),
        Positioned(
          top: 2,
          right: 2,
          child: Container(
            constraints: const BoxConstraints(minWidth: 16),
            height: 16,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isSelected ? Colors.white : palette.brand500,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '$badgeCount',
              style: Sf.body(9.5,
                  weight: FontWeight.w700,
                  color: isSelected ? palette.brand700 : Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}

class _WeekdayHeaderRow extends StatelessWidget {
  const _WeekdayHeaderRow();

  static const _labels = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (final l in _labels)
          Expanded(child: Center(child: Text(l, style: Sf.label(11)))),
      ],
    );
  }
}

class _LegendSwatch extends StatelessWidget {
  const _LegendSwatch({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 14,
          decoration:
              BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
        ),
        const SizedBox(width: 6),
        Text(label, style: Sf.body(12, color: Sf.ink600)),
      ],
    );
  }
}

/// Footer chip: "Order by … · cancel by …" for the selected day (UTC).
class _CutoffChip extends StatelessWidget {
  const _CutoffChip({required this.day});

  final DayAvailability day;

  static String _fmt(String iso) {
    final dt = DateTime.tryParse(iso)?.toUtc();
    if (dt == null) return iso;
    return DateFormat('EEE d MMM, HH:mm').format(dt);
  }

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (day.orderCutoffAt != null) 'Order by ${_fmt(day.orderCutoffAt!)}',
      if (day.cancelCutoffAt != null) 'cancel by ${_fmt(day.cancelCutoffAt!)}',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Sf.cream100,
        borderRadius: BorderRadius.circular(Sf.radiusInput),
      ),
      child: Text(parts.join('  ·  '), style: Sf.body(12, color: Sf.ink700)),
    );
  }
}
