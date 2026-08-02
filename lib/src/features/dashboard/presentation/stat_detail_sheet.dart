import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/dashboard.dart';
import '../../../models/enums.dart';
import '../../roles/data/roles_repository.dart';
import '../data/dashboard_repository.dart';

/// Which dashboard stat card was tapped.
///
/// [todaySales] and [transactions] deliberately open the same sheet: they are
/// the money and the count of one and the same set of sales, and the header
/// shows both. Splitting them would mean two screens explaining one figure.
enum DashboardStatDetail { todaySales, transactions, thisWeek, lowStock }

/// Open the detail behind a dashboard stat card.
///
/// Every card on the dashboard is a summary of something the store can act on,
/// and the number alone rarely answers the next question ("₵0 today — has
/// nothing sold, or is the session not open?", "147 low — which ones?"). These
/// sheets carry that answer, decomposed from the very same server query that
/// produced the card, so the parts always add up to the figure that was tapped.
Future<void> showStatDetailSheet(
  BuildContext context,
  DashboardStatDetail detail,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    // On a wide desktop window an edge-to-edge sheet reads as a broken page;
    // cap it and let the modal centre it.
    constraints: const BoxConstraints(maxWidth: 640),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => StatDetailSheet(detail: detail),
  );
}

class StatDetailSheet extends ConsumerWidget {
  const StatDetailSheet({super.key, required this.detail});

  final DashboardStatDetail detail;

  ({String title, IconData icon, Color tone}) get _chrome => switch (detail) {
        DashboardStatDetail.todaySales => (
            title: "Today's sales",
            icon: Icons.payments_rounded,
            tone: AppColors.brand500,
          ),
        DashboardStatDetail.transactions => (
            title: 'Transactions today',
            icon: Icons.receipt_long_rounded,
            tone: AppColors.sage500,
          ),
        DashboardStatDetail.thisWeek => (
            title: 'This week',
            icon: Icons.calendar_view_week_rounded,
            tone: AppColors.info,
          ),
        DashboardStatDetail.lowStock => (
            title: 'Low stock',
            icon: Icons.warning_amber_rounded,
            tone: AppColors.warning,
          ),
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chrome = _chrome;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, controller) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.cream300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 14),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: chrome.tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(chrome.icon, color: chrome.tone, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(chrome.title,
                      style: AppTypography.display(size: 20)),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded,
                      color: AppColors.charcoal400),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
              children: [
                switch (detail) {
                  DashboardStatDetail.todaySales ||
                  DashboardStatDetail.transactions =>
                    const _TodayDetail(),
                  DashboardStatDetail.thisWeek => const _WeekDetail(),
                  DashboardStatDetail.lowStock => const _LowStockDetail(),
                },
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Today ─────────────────────────────

class _TodayDetail extends ConsumerWidget {
  const _TodayDetail();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    return AsyncValueView<DashboardTodayBreakdown>(
      value: ref.watch(todayBreakdownProvider),
      onRetry: () => ref.invalidate(todayBreakdownProvider),
      loading: const SkeletonLines(lines: 6, padding: EdgeInsets.zero),
      data: (d) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Figures(items: [
            (label: 'Sales', child: MoneyText(d.total, size: 22)),
            (label: 'Transactions', child: _Count(d.count)),
            (label: 'Average sale', child: MoneyText(d.average, size: 22)),
          ]),
          if (d.count == 0)
            const _Note(
              icon: Icons.hourglass_empty_rounded,
              text: 'No sales rung up yet today. They appear here as they '
                  'happen — open the POS to take the first one.',
            )
          else ...[
            _SliceSection(
              title: 'By payment method',
              slices: d.byPaymentMethod,
              total: d.total,
              tone: AppColors.brand500,
              labelOf: _paymentLabel,
            ),
            if (d.byOrderType.length > 1)
              _SliceSection(
                title: 'By order type',
                slices: d.byOrderType,
                total: d.total,
                tone: AppColors.sage500,
                labelOf: _orderTypeLabel,
              ),
            if (d.receiptScope == 'none')
              const _Note(
                icon: Icons.lock_outline_rounded,
                text: 'Individual receipts need the Sales permission. The '
                    "totals above cover the whole store's day.",
              )
            else
              _ReceiptsSection(breakdown: d),
          ],
          if (perms.can('sales.view'))
            _FooterLink(
              icon: Icons.receipt_long_rounded,
              label: 'Open Sales',
              route: '/sales',
            ),
        ],
      ),
    );
  }
}

class _ReceiptsSection extends StatelessWidget {
  const _ReceiptsSection({required this.breakdown});

  final DashboardTodayBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    final own = breakdown.receiptScope == 'own';
    final shown = breakdown.receipts;
    if (shown.isEmpty) {
      return _Note(
        icon: Icons.person_outline_rounded,
        text: own
            ? "You haven't rung up a sale today. The totals above are the "
                "whole store's."
            : 'No receipts to show.',
      );
    }
    final hidden = breakdown.receiptCount - shown.length;
    return _Section(
      title: own ? 'Your sales today' : 'Sales today',
      trailing: own
          ? const StatusChip('Yours only', tone: StatusTone.neutral)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0) const Divider(height: 18),
            _ReceiptRow(receipt: shown[i], showCashier: !own),
          ],
          if (hidden > 0) ...[
            const SizedBox(height: 14),
            Text(
              '+ $hidden more ${hidden == 1 ? 'sale' : 'sales'} today',
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReceiptRow extends StatelessWidget {
  const _ReceiptRow({required this.receipt, required this.showCashier});

  final DashboardReceipt receipt;
  final bool showCashier;

  @override
  Widget build(BuildContext context) {
    final sub = [
      Formatters.time(receipt.createdAt),
      _paymentLabel(receipt.paymentMethod),
      if (showCashier && (receipt.cashier?.isNotEmpty ?? false)) receipt.cashier!,
    ].join(' · ');

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                receipt.receiptNumber.isEmpty ? 'Sale' : receipt.receiptNumber,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.mono(size: 13, weight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
        MoneyText(receipt.total, size: 14),
      ],
    );
  }
}

// ───────────────────────────── This week ─────────────────────────────

class _WeekDetail extends ConsumerWidget {
  const _WeekDetail();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    return AsyncValueView<DashboardWeekBreakdown>(
      value: ref.watch(weekBreakdownProvider),
      onRetry: () => ref.invalidate(weekBreakdownProvider),
      loading: const SkeletonLines(lines: 6, padding: EdgeInsets.zero),
      data: (d) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Figures(items: [
            (label: 'Week to date', child: MoneyText(d.total, size: 22)),
            (label: 'Sales', child: _Count(d.count)),
            (label: 'Average sale', child: MoneyText(d.average, size: 22)),
          ]),
          _WeekComparison(current: d.total, previous: d.previousTotal),
          if (d.count == 0)
            const _Note(
              icon: Icons.hourglass_empty_rounded,
              text: 'No sales yet this week. The week runs Sunday to today.',
            )
          else ...[
            _Section(
              title: 'Day by day',
              child: Column(
                children: [
                  _WeekBars(days: d.days),
                  const SizedBox(height: 18),
                  for (var i = 0; i < d.days.length; i++) ...[
                    if (i > 0) const Divider(height: 18),
                    _DayRow(day: d.days[i]),
                  ],
                ],
              ),
            ),
            if (d.byPaymentMethod.length > 1)
              _SliceSection(
                title: 'By payment method',
                slices: d.byPaymentMethod,
                total: d.total,
                tone: AppColors.info,
                labelOf: _paymentLabel,
              ),
          ],
          if (perms.can('reports.view'))
            _FooterLink(
              icon: Icons.insights_rounded,
              label: 'Open Performance report',
              route: '/reports/performance',
            ),
        ],
      ),
    );
  }
}

/// "18% ahead of the same point last week" — the comparison people actually
/// make. Deliberately measured against the SAME elapsed slice of last week
/// (server-side), so a Tuesday morning isn't judged against a full seven days.
class _WeekComparison extends StatelessWidget {
  const _WeekComparison({required this.current, required this.previous});

  final double current;
  final double previous;

  @override
  Widget build(BuildContext context) {
    if (current == 0 && previous == 0) return const SizedBox.shrink();

    final (String text, Color tone, IconData icon) = switch (previous) {
      0 => (
          'Nothing had sold by this point last week',
          AppColors.sage600,
          Icons.trending_up_rounded,
        ),
      _ => () {
          final delta = (current - previous) / previous;
          final pct = (delta.abs() * 100).round();
          final ahead = delta >= 0;
          return (
            '$pct% ${ahead ? 'ahead of' : 'behind'} the same point last week '
                '(${Formatters.money(previous)})',
            ahead ? AppColors.sage600 : AppColors.danger,
            ahead ? Icons.trending_up_rounded : Icons.trending_down_rounded,
          );
        }(),
    };

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13, color: tone, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// A bar per day of the week so far — the shape of the week at a glance, with
/// the exact figures in the rows underneath.
class _WeekBars extends StatelessWidget {
  const _WeekBars({required this.days});

  final List<DashboardDayTotal> days;

  @override
  Widget build(BuildContext context) {
    if (days.isEmpty) return const SizedBox.shrink();
    final max = days.map((d) => d.total).reduce((a, b) => a > b ? a : b);
    final today = DateTime.now();

    return SizedBox(
      height: 116,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final day in days)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Column(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message:
                            '${Formatters.date(day.date)}\n${Formatters.money(day.total)} · ${day.count} sales',
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            // A stub for an empty day, so the column still
                            // reads as "a day that happened and sold nothing".
                            heightFactor: max <= 0
                                ? 0.03
                                : (day.total / max).clamp(0.03, 1.0),
                            child: Container(
                              decoration: BoxDecoration(
                                color: _isSameDay(day.date, today)
                                    ? AppColors.info
                                    : AppColors.info.withValues(alpha: 0.28),
                                borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(6)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      DateFormat('E').format(day.date).substring(0, 1),
                      style: TextStyle(
                        fontSize: 11,
                        color: _isSameDay(day.date, today)
                            ? AppColors.charcoal900
                            : AppColors.charcoal400,
                        fontWeight: _isSameDay(day.date, today)
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({required this.day});

  final DashboardDayTotal day;

  @override
  Widget build(BuildContext context) {
    final isToday = _isSameDay(day.date, DateTime.now());
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isToday ? 'Today' : DateFormat('EEEE').format(day.date),
                style: TextStyle(
                    fontWeight: isToday ? FontWeight.w700 : FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                '${Formatters.date(day.date)} · ${day.count} ${day.count == 1 ? 'sale' : 'sales'}',
                style:
                    const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
        MoneyText(
          day.total,
          size: 14,
          color: day.total > 0 ? AppColors.charcoal900 : AppColors.charcoal400,
        ),
      ],
    );
  }
}

// ───────────────────────────── Low stock ─────────────────────────────

class _LowStockDetail extends ConsumerWidget {
  const _LowStockDetail();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    return AsyncValueView<DashboardLowStock>(
      value: ref.watch(lowStockDetailProvider),
      onRetry: () => ref.invalidate(lowStockDetailProvider),
      loading: const SkeletonLines(lines: 6, padding: EdgeInsets.zero),
      data: (d) {
        if (d.count == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _Note(
                icon: Icons.check_circle_outline_rounded,
                text: 'Nothing is running low. Every tracked product is above '
                    'its minimum stock.',
                tone: AppColors.sage600,
              ),
              if (perms.can('inventory.view'))
                _FooterLink(
                  icon: Icons.warehouse_rounded,
                  label: 'Open Inventory',
                  route: '/inventory',
                ),
            ],
          );
        }
        final hidden = d.count - d.items.length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${Formatters.number(d.count)} ${d.count == 1 ? 'product is' : 'products are'} at or below the minimum '
              'stock level. Worst first.',
              style: const TextStyle(color: AppColors.charcoal500),
            ),
            const SizedBox(height: 18),
            for (var i = 0; i < d.items.length; i++) ...[
              if (i > 0) const Divider(height: 18),
              _LowStockRow(item: d.items[i]),
            ],
            if (hidden > 0) ...[
              const SizedBox(height: 14),
              Text('+ $hidden more running low',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
            if (perms.can('inventory.view'))
              _FooterLink(
                icon: Icons.warehouse_rounded,
                label: 'Open Inventory',
                route: '/inventory',
              ),
          ],
        );
      },
    );
  }
}

class _LowStockRow extends StatelessWidget {
  const _LowStockRow({required this.item});

  final DashboardLowStockItem item;

  @override
  Widget build(BuildContext context) {
    final out = item.quantity <= 0;
    final sub = [
      if (item.sku?.isNotEmpty ?? false) item.sku!,
      if (item.categoryName?.isNotEmpty ?? false) item.categoryName!,
    ].join(' · ');

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(
                sub.isEmpty
                    ? 'Minimum ${Formatters.number(item.minStock)}'
                    : '$sub · min ${Formatters.number(item.minStock)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        StatusChip(
          out ? 'Out of stock' : '${Formatters.number(item.quantity)} left',
          tone: out ? StatusTone.danger : StatusTone.warning,
        ),
      ],
    );
  }
}

// ───────────────────────────── Shared pieces ─────────────────────────────

/// The headline row: two or three labelled figures under the sheet title.
class _Figures extends StatelessWidget {
  const _Figures({required this.items});

  final List<({String label, Widget child})> items;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0)
            Container(
              width: 1,
              height: 34,
              color: AppColors.cream200,
              margin: const EdgeInsets.symmetric(horizontal: 10),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(items[i].label,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
                const SizedBox(height: 4),
                // Three figures across a phone leaves ~100pt each, and a
                // four-figure total ("₵1,284.50") wraps mid-number — which
                // reads as a different amount for a beat. Shrink to fit
                // instead; the row stays one line at any width or currency.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: items[i].child,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.value);

  final int value;

  @override
  Widget build(BuildContext context) => Text(
        Formatters.number(value),
        style: AppTypography.mono(size: 22, weight: FontWeight.w700),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14)),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

/// A breakdown section: one share bar per slice, biggest first.
class _SliceSection extends StatelessWidget {
  const _SliceSection({
    required this.title,
    required this.slices,
    required this.total,
    required this.tone,
    required this.labelOf,
  });

  final String title;
  final List<DashboardSlice> slices;
  final double total;
  final Color tone;
  final String Function(String wire) labelOf;

  @override
  Widget build(BuildContext context) {
    if (slices.isEmpty) return const SizedBox.shrink();
    return _Section(
      title: title,
      child: Column(
        children: [
          for (var i = 0; i < slices.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            _ShareRow(
              label: labelOf(slices[i].key),
              slice: slices[i],
              fraction: total > 0 ? (slices[i].total / total).clamp(0.0, 1.0) : 0,
              tone: tone,
            ),
          ],
        ],
      ),
    );
  }
}

class _ShareRow extends StatelessWidget {
  const _ShareRow({
    required this.label,
    required this.slice,
    required this.fraction,
    required this.tone,
  });

  final String label;
  final DashboardSlice slice;
  final double fraction;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            MoneyText(slice.total, size: 14),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: fraction,
            minHeight: 6,
            backgroundColor: AppColors.cream200,
            valueColor: AlwaysStoppedAnimation<Color>(tone),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${(fraction * 100).round()}% · ${slice.count} ${slice.count == 1 ? 'sale' : 'sales'}',
          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
      ],
    );
  }
}

/// An inline explanatory line — used for empty days and withheld detail, both
/// of which deserve a sentence rather than a blank space.
class _Note extends StatelessWidget {
  const _Note({
    required this.icon,
    required this.text,
    this.tone = AppColors.charcoal500,
  });

  final IconData icon;
  final String text;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 22),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: tone),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: tone, height: 1.35)),
          ),
        ],
      ),
    );
  }
}

/// Bottom action that closes the sheet and lands on the full page for this
/// stat. Only rendered when the viewer can actually open that page.
class _FooterLink extends StatelessWidget {
  const _FooterLink({
    required this.icon,
    required this.label,
    required this.route,
  });

  final IconData icon;
  final String label;
  final String route;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () {
            // Grab the router before popping — `context` belongs to the sheet.
            final router = GoRouter.of(context);
            Navigator.of(context).pop();
            router.go(route);
          },
          icon: Icon(icon, size: 18),
          label: Text(label),
        ),
      ),
    );
  }
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Wire enum → label, falling back to a readable form of an unknown value
/// rather than silently mislabelling it as the enum's default.
String _paymentLabel(String wire) {
  for (final m in PaymentMethod.values) {
    if (m.wire == wire) return m.label;
  }
  return _humanize(wire);
}

String _orderTypeLabel(String wire) {
  for (final t in OrderType.values) {
    if (t.wire == wire) return t.label;
  }
  return _humanize(wire);
}

String _humanize(String wire) {
  if (wire.isEmpty) return 'Other';
  final words = wire.toLowerCase().replaceAll('_', ' ');
  return words[0].toUpperCase() + words.substring(1);
}
