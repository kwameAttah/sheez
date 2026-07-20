import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';
import '../data/kds_repository.dart';

/// The Kitchen Display "Scheduled" view: pre-orders for a chosen delivery day,
/// with a day navigator + month calendar, a per-order ticket board, and an
/// aggregated production ("prep sheet") view for batch cooking. Kitchen staff
/// can Start / Mark ready straight from here (routed through `kds.access`).
class KdsScheduledView extends ConsumerWidget {
  const KdsScheduledView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(kdsScheduledDateProvider);
    final sub = ref.watch(_subViewProvider);
    final dayOrders = ref.watch(kdsScheduledDayProvider(day));

    return Column(
      children: [
        _DayStrip(selected: day),
        _ScheduledControls(sub: sub, orders: dayOrders.valueOrNull ?? const []),
        Expanded(
          child: AsyncValueView<List<KdsOrder>>(
            value: dayOrders,
            onRetry: () => ref.invalidate(kdsScheduledDayProvider(day)),
            isEmpty: (d) => d.isEmpty,
            empty: EmptyState(
              title: 'No pre-orders',
              message:
                  'Nothing is scheduled for ${DateFormat('EEEE d MMMM').format(day)}.',
              icon: Icons.event_available_rounded,
            ),
            data: (items) => sub == _SubView.tickets
                ? _ScheduledTicketGrid(orders: items)
                : _PrepSheet(orders: items),
          ),
        ),
      ],
    );
  }
}

enum _SubView { tickets, prep }

final _subViewProvider =
    StateProvider.autoDispose<_SubView>((ref) => _SubView.tickets);

// ==================== Day navigator ====================

/// Day stepper (◀ / tap-to-pick / ▶ + calendar) above a horizontal week strip of
/// day chips with per-day pre-order counts.
class _DayStrip extends ConsumerWidget {
  const _DayStrip({required this.selected});
  final DateTime selected;

  bool get _isToday {
    final n = DateTime.now();
    return selected.year == n.year &&
        selected.month == n.month &&
        selected.day == n.day;
  }

  void _setDay(WidgetRef ref, DateTime d) {
    final day = DateTime(d.year, d.month, d.day);
    ref.read(kdsScheduledDateProvider.notifier).state = day;
    ref.read(kdsScheduledMonthProvider.notifier).state =
        DateTime(day.year, day.month);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Counts for the selected day's month (adjacent-month days in the strip
    // simply show no badge — good enough, and keeps this to one fetch).
    final counts = ref
            .watch(kdsScheduledCalendarProvider(DateTime(selected.year, selected.month)))
            .valueOrNull ??
        const <String, int>{};

    // Sunday-first week containing the selected day.
    final weekStart = selected.subtract(Duration(days: selected.weekday % 7));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Row(
            children: [
              IconButton(
                onPressed: () =>
                    _setDay(ref, selected.subtract(const Duration(days: 1))),
                icon: const Icon(Icons.chevron_left_rounded),
                tooltip: 'Previous day',
              ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: selected,
                      firstDate: DateTime(2020),
                      lastDate: DateTime.now().add(const Duration(days: 400)),
                    );
                    if (picked != null) _setDay(ref, picked);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _isToday
                          ? 'Today · ${DateFormat('d MMM').format(selected)}'
                          : DateFormat('EEEE d MMMM').format(selected),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: () =>
                    _setDay(ref, selected.add(const Duration(days: 1))),
                icon: const Icon(Icons.chevron_right_rounded),
                tooltip: 'Next day',
              ),
              IconButton(
                onPressed: () => _openCalendar(context, ref),
                icon: const Icon(Icons.calendar_month_rounded),
                tooltip: 'Open calendar',
                color: AppColors.brand600,
              ),
            ],
          ),
        ),
        SizedBox(
          height: 62,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            children: [
              for (var i = 0; i < 7; i++)
                _DayChip(
                  date: weekStart.add(Duration(days: i)),
                  selected: selected,
                  count: counts[
                      _ymd(weekStart.add(Duration(days: i)))],
                  onTap: (d) => _setDay(ref, d),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void _openCalendar(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => _CalendarSheet(selected: selected),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.date,
    required this.selected,
    required this.count,
    required this.onTap,
  });
  final DateTime date;
  final DateTime selected;
  final int? count;
  final void Function(DateTime) onTap;

  @override
  Widget build(BuildContext context) {
    final isSel = date.year == selected.year &&
        date.month == selected.month &&
        date.day == selected.day;
    final now = DateTime.now();
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => onTap(date),
        child: Container(
          width: 52,
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: isSel ? AppColors.brand500 : AppColors.cream100,
            borderRadius: BorderRadius.circular(12),
            border: isToday && !isSel
                ? Border.all(color: AppColors.brand500, width: 1.5)
                : null,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                DateFormat('E').format(date).substring(0, 2),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: isSel ? Colors.white : AppColors.charcoal500),
              ),
              Text(
                '${date.day}',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: isSel ? Colors.white : AppColors.charcoal900),
              ),
              if ((count ?? 0) > 0)
                Container(
                  margin: const EdgeInsets.only(top: 1),
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                    color: isSel ? Colors.white : AppColors.brand500,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('$count',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: isSel ? AppColors.brand600 : Colors.white)),
                )
              else
                const SizedBox(height: 14),
            ],
          ),
        ),
      ),
    );
  }
}

// ==================== Controls: summary + Tickets|Prep toggle ====================

class _ScheduledControls extends ConsumerWidget {
  const _ScheduledControls({required this.sub, required this.orders});
  final _SubView sub;
  final List<KdsOrder> orders;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final delivery =
        orders.where((o) => o.orderType == OrderType.delivery).length;
    final pickup = orders.length - delivery;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              orders.isEmpty
                  ? ''
                  : '${orders.length} ${orders.length == 1 ? 'order' : 'orders'}'
                      '${delivery > 0 ? ' · $delivery delivery' : ''}'
                      '${pickup > 0 ? ' · $pickup pickup' : ''}',
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal500),
            ),
          ),
          SegmentedButton<_SubView>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(
                value: _SubView.tickets,
                icon: Icon(Icons.receipt_long_rounded, size: 16),
                label: Text('Tickets'),
              ),
              ButtonSegment(
                value: _SubView.prep,
                icon: Icon(Icons.summarize_rounded, size: 16),
                label: Text('Prep sheet'),
              ),
            ],
            selected: {sub},
            onSelectionChanged: (s) =>
                ref.read(_subViewProvider.notifier).state = s.first,
          ),
        ],
      ),
    );
  }
}

// ==================== Tickets ====================

class _ScheduledTicketGrid extends StatelessWidget {
  const _ScheduledTicketGrid({required this.orders});
  final List<KdsOrder> orders;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 320).floor().clamp(1, 4);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.82,
          ),
          itemCount: orders.length,
          itemBuilder: (_, i) => _ScheduledTicket(order: orders[i]),
        );
      },
    );
  }
}

class _ScheduledTicket extends ConsumerWidget {
  const _ScheduledTicket({required this.order});
  final KdsOrder order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = order.deliveryStatus ?? DeliveryOrderStatus.pending;
    final overdue = _isOverdue(status);
    final accent = overdue ? AppColors.danger : _accentFor(status);
    final next = _kitchenNext(status);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: overdue ? AppColors.danger.withValues(alpha: 0.5) : AppColors.cream100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(order.orderNumber,
                      style: AppTypography.mono(
                          size: 14, weight: FontWeight.w700, color: accent)),
                ),
                _pill(_fulfillmentLabel(order.orderType), accent),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: Row(
              children: [
                _pill(overdue ? 'OVERDUE' : status.label,
                    overdue ? AppColors.danger : accent),
                const Spacer(),
                if (order.customerName != null)
                  Flexible(
                    child: Text(order.customerName!,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            color: AppColors.charcoal700)),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
              children: [
                for (final item in order.items) _itemRow(item),
                for (final r in order.formResponses)
                  if (r.value.trim().isNotEmpty) _formRow(r),
                if (order.kitchenNotes != null &&
                    order.kitchenNotes!.isNotEmpty)
                  _noteBox('Note: ${order.kitchenNotes}'),
              ],
            ),
          ),
          if (_footerLabel(status) != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: Row(
                children: [
                  if (order.kitchenSentAt != null &&
                      (status == DeliveryOrderStatus.pending ||
                          status == DeliveryOrderStatus.confirmed))
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Icon(Icons.notifications_active_rounded,
                          size: 12, color: AppColors.charcoal400),
                    ),
                  Text(
                    _footerLabel(status)!,
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400),
                  ),
                ],
              ),
            ),
          if (next != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: () => _advance(context, ref, next),
                child: Text(next == KitchenStatus.preparing
                    ? 'Start preparing'
                    : 'Mark ready'),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Text(status.label,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: accent)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Small status line under the items. Distinguishes "being cooked" from
  /// "auto-fired onto the live board but not started yet" so the two never blur.
  String? _footerLabel(DeliveryOrderStatus s) {
    if ((s == DeliveryOrderStatus.preparing || s == DeliveryOrderStatus.ready) &&
        order.kitchenSentAt != null) {
      return 'Started ${Formatters.time(order.kitchenSentAt!)}';
    }
    if (order.kitchenSentAt != null &&
        (s == DeliveryOrderStatus.pending ||
            s == DeliveryOrderStatus.confirmed)) {
      return 'On the live board';
    }
    if (order.isUnfiredPreOrder) return 'Not started';
    return null;
  }

  bool _isOverdue(DeliveryOrderStatus s) {
    final d = order.deliveryDate;
    if (d == null) return false;
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    return d.compareTo(today) < 0 &&
        s != DeliveryOrderStatus.delivered &&
        s != DeliveryOrderStatus.dispatched &&
        s != DeliveryOrderStatus.cancelled;
  }

  KitchenStatus? _kitchenNext(DeliveryOrderStatus s) => switch (s) {
        DeliveryOrderStatus.pending ||
        DeliveryOrderStatus.confirmed =>
          KitchenStatus.preparing,
        DeliveryOrderStatus.preparing => KitchenStatus.ready,
        _ => null,
      };

  Color _accentFor(DeliveryOrderStatus s) => switch (s) {
        DeliveryOrderStatus.pending => AppColors.charcoal400,
        DeliveryOrderStatus.confirmed => AppColors.info,
        DeliveryOrderStatus.preparing => AppColors.warning,
        DeliveryOrderStatus.ready => AppColors.sage600,
        DeliveryOrderStatus.dispatched => AppColors.sage600,
        DeliveryOrderStatus.delivered => AppColors.charcoal400,
        DeliveryOrderStatus.cancelled => AppColors.danger,
      };

  String _fulfillmentLabel(OrderType t) => switch (t) {
        OrderType.delivery => 'Delivery',
        OrderType.takeAway => 'Pickup',
        OrderType.dineIn => 'Dine-in',
      };

  Widget _itemRow(KdsItem item) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item.quantity.toStringAsFixed(0)}× ',
                    style:
                        AppTypography.mono(size: 14, weight: FontWeight.w700)),
                Expanded(
                  child: Text(item.productName,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            for (final m in item.modifiers)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text('· $m',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
              ),
            if (item.notes != null && item.notes!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text(item.notes!,
                    style: const TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        color: AppColors.charcoal500)),
              ),
          ],
        ),
      );

  Widget _formRow(KdsFormResponse r) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text('${r.label}: ${r.value}',
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal600)),
      );

  Widget _noteBox(String text) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xFFFBF1DD),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(text,
            style: const TextStyle(fontSize: 12, color: Color(0xFF9A6B14))),
      );

  Future<void> _advance(
      BuildContext context, WidgetRef ref, KitchenStatus next) async {
    try {
      await ref
          .read(kdsRepositoryProvider)
          .setStatus(order.id, next, source: 'online');
      final day = ref.read(kdsScheduledDateProvider);
      ref.invalidate(kdsScheduledDayProvider(day));
      ref.invalidate(
          kdsScheduledCalendarProvider(ref.read(kdsScheduledMonthProvider)));
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

Widget _pill(String label, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700, color: color)),
    );

// ==================== Prep sheet (production aggregate) ====================

class _PrepSheet extends StatelessWidget {
  const _PrepSheet({required this.orders});
  final List<KdsOrder> orders;

  @override
  Widget build(BuildContext context) {
    // Sum quantities per dish across the day's orders, and count how many
    // distinct orders each dish appears in.
    final agg = <String, ({double qty, int orders})>{};
    for (final o in orders) {
      final seen = <String>{};
      for (final it in o.items) {
        final key = it.productName;
        final cur = agg[key];
        agg[key] = (
          qty: (cur?.qty ?? 0) + it.quantity,
          orders: (cur?.orders ?? 0) + (seen.add(key) ? 1 : 0),
        );
      }
    }
    final rows = agg.entries.toList()
      ..sort((a, b) => b.value.qty.compareTo(a.value.qty));

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              const Icon(Icons.outdoor_grill_rounded,
                  color: AppColors.brand600),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Cook ${rows.length} ${rows.length == 1 ? 'dish' : 'dishes'} for '
                  '${orders.length} ${orders.length == 1 ? 'order' : 'orders'}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.charcoal900),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final e in rows)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cream100),
            ),
            child: Row(
              children: [
                Container(
                  constraints: const BoxConstraints(minWidth: 44),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.brand50,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('${e.value.qty.toStringAsFixed(0)}×',
                      textAlign: TextAlign.center,
                      style: AppTypography.mono(
                          size: 16,
                          weight: FontWeight.w700,
                          color: AppColors.brand700)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(e.key,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
                Text('in ${e.value.orders} ${e.value.orders == 1 ? 'order' : 'orders'}',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal400)),
              ],
            ),
          ),
      ],
    );
  }
}

// ==================== Month calendar sheet ====================

class _CalendarSheet extends ConsumerStatefulWidget {
  const _CalendarSheet({required this.selected});
  final DateTime selected;

  @override
  ConsumerState<_CalendarSheet> createState() => _CalendarSheetState();
}

class _CalendarSheetState extends ConsumerState<_CalendarSheet> {
  late DateTime _month =
      DateTime(widget.selected.year, widget.selected.month);

  @override
  Widget build(BuildContext context) {
    final counts =
        ref.watch(kdsScheduledCalendarProvider(_month)).valueOrNull ??
            const <String, int>{};
    final firstOfMonth = DateTime(_month.year, _month.month, 1);
    final leadingBlanks = firstOfMonth.weekday % 7; // Sunday-first
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final now = DateTime.now();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: () => setState(() =>
                      _month = DateTime(_month.year, _month.month - 1)),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                Expanded(
                  child: Text(DateFormat('MMMM y').format(_month),
                      textAlign: TextAlign.center,
                      style: AppTypography.display(size: 18)),
                ),
                IconButton(
                  onPressed: () => setState(() =>
                      _month = DateTime(_month.year, _month.month + 1)),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
            const _WeekdayHeader(),
            const SizedBox(height: 4),
            GridView.count(
              crossAxisCount: 7,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              children: [
                for (var i = 0; i < leadingBlanks; i++) const SizedBox.shrink(),
                for (var d = 1; d <= daysInMonth; d++)
                  _CalendarCell(
                    date: DateTime(_month.year, _month.month, d),
                    selected: widget.selected,
                    today: now,
                    count: counts[_ymd(DateTime(_month.year, _month.month, d))],
                    onTap: (day) {
                      ref.read(kdsScheduledDateProvider.notifier).state = day;
                      ref.read(kdsScheduledMonthProvider.notifier).state =
                          DateTime(day.year, day.month);
                      Navigator.of(context).pop();
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekdayHeader extends StatelessWidget {
  const _WeekdayHeader();
  @override
  Widget build(BuildContext context) {
    const labels = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
    return Row(
      children: [
        for (final l in labels)
          Expanded(
            child: Text(l,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal400)),
          ),
      ],
    );
  }
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({
    required this.date,
    required this.selected,
    required this.today,
    required this.count,
    required this.onTap,
  });
  final DateTime date;
  final DateTime selected;
  final DateTime today;
  final int? count;
  final void Function(DateTime) onTap;

  @override
  Widget build(BuildContext context) {
    final isSel = date.year == selected.year &&
        date.month == selected.month &&
        date.day == selected.day;
    final isToday = date.year == today.year &&
        date.month == today.month &&
        date.day == today.day;
    final has = (count ?? 0) > 0;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onTap(date),
      child: Container(
        decoration: BoxDecoration(
          color: isSel
              ? AppColors.brand500
              : has
                  ? AppColors.brand50
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: isToday && !isSel
              ? Border.all(color: AppColors.brand500, width: 1.5)
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('${date.day}',
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: isSel ? Colors.white : AppColors.charcoal900)),
            if (has)
              Text('$count',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isSel ? Colors.white : AppColors.brand600)),
          ],
        ),
      ),
    );
  }
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
