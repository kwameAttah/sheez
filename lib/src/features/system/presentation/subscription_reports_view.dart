import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

/// Console → Subscription → Reports: MRR/ARR and what is at risk (from the
/// billing lines staff configured), and what was actually collected and when
/// (from successful payments) — by month, by store, by method.
///
/// Two families of number, kept visibly apart because they answer different
/// questions: CONTRACTED is what the book is worth per month whether or not
/// this month's money has arrived; REALIZED is cash. "Recognized" is the
/// deferred-revenue view of that cash — a 6-month renewal counted 1/6 in each
/// month it covers — so one annual payment does not make a month look like a
/// windfall and the next eleven look dead.
class SubscriptionReportsView extends ConsumerStatefulWidget {
  const SubscriptionReportsView({super.key});

  @override
  ConsumerState<SubscriptionReportsView> createState() =>
      _SubscriptionReportsViewState();
}

class _SubscriptionReportsViewState
    extends ConsumerState<SubscriptionReportsView> {
  int _months = 12;

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copyMonthly(SubscriptionReport r) async {
    final b = StringBuffer('month,collected,recognized,payments,paystack,offline\n');
    for (final m in r.monthly) {
      b.writeln('${m.month},${m.collected.toStringAsFixed(2)},'
          '${m.recognized.toStringAsFixed(2)},${m.payments},'
          '${m.paystack.toStringAsFixed(2)},${m.manual.toStringAsFixed(2)}');
    }
    await Clipboard.setData(ClipboardData(text: b.toString()));
    _snack('Monthly table copied as CSV');
  }

  Future<void> _copyStores(SubscriptionReport r) async {
    final b = StringBuffer(
        'store,slug,state,mode,monthly_price,mrr,expires,days_left,lifetime_paid,paid_in_window,payments,last_paid\n');
    String q(String? s) => '"${(s ?? '').replaceAll('"', '""')}"';
    for (final s in r.stores) {
      b.writeln([
        q(s.name),
        q(s.slug),
        s.state,
        s.mode ?? '',
        s.monthlyPrice.toStringAsFixed(2),
        s.mrr.toStringAsFixed(2),
        s.expiresAt?.toIso8601String().substring(0, 10) ?? '',
        s.daysLeft?.toString() ?? '',
        s.lifetimePaid.toStringAsFixed(2),
        s.paidInWindow.toStringAsFixed(2),
        s.payments.toString(),
        s.lastPaidAt?.toIso8601String().substring(0, 10) ?? '',
      ].join(','));
    }
    await Clipboard.setData(ClipboardData(text: b.toString()));
    _snack('Store table copied as CSV');
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(subscriptionReportProvider(_months));
    return AsyncValueView<SubscriptionReport>(
      value: async,
      onRetry: () => ref.invalidate(subscriptionReportProvider(_months)),
      data: (r) {
        final c = r.contracted;
        final z = r.realized;
        return ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            ConsoleStatRow([
              ConsoleStat(
                  label: 'MRR',
                  value: Formatters.money(c.mrr),
                  accent: AppColors.brand600),
              ConsoleStat(
                  label: 'ARR',
                  value: Formatters.money(c.arr),
                  accent: AppColors.brand600),
              ConsoleStat(
                  label: 'MRR at risk (in grace)',
                  value: Formatters.money(c.mrrAtRisk),
                  accent: c.mrrAtRisk > 0 ? AppColors.warning : AppColors.charcoal500),
              ConsoleStat(
                  label: 'Lost MRR (blocked)',
                  value: Formatters.money(c.lostMrr),
                  accent: c.lostMrr > 0 ? AppColors.danger : AppColors.charcoal500),
            ]),
            ConsoleStatRow([
              ConsoleStat(
                  label: 'Collected this month',
                  value: Formatters.money(z.thisMonth),
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'Collected last 30 days',
                  value: Formatters.money(z.last30Days),
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'Collected this year',
                  value: Formatters.money(z.ytd),
                  accent: AppColors.info),
              ConsoleStat(
                  label: 'Lifetime collected',
                  value: Formatters.money(z.lifetime),
                  accent: AppColors.charcoal500),
            ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _bookCard(c),
                  const SizedBox(height: 12),
                  _monthlyCard(r),
                  const SizedBox(height: 12),
                  _mixCard(z),
                  const SizedBox(height: 12),
                  _storesCard(r),
                  const SizedBox(height: 10),
                  Text(
                    'Generated ${r.generatedAt != null ? Formatters.dateTime(r.generatedAt!) : 'now'}. '
                    'Test-mode payments are excluded everywhere.',
                    style: const TextStyle(
                        fontSize: 11.5, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _title(String text, {String? subtitle, Widget? trailing}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text, style: AppTypography.display(size: 16)),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(subtitle,
                      style: const TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: AppColors.charcoal500)),
                ),
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _kv(String k, String v, {Color? color, String? hint}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(k,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal600)),
                if (hint != null)
                  Text(hint,
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.charcoal400)),
              ],
            ),
          ),
          Text(v,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: color ?? AppColors.charcoal800)),
        ],
      ),
    );
  }

  /// The book of business — every contracted figure in one place, with the
  /// definition under each so the number is never a mystery.
  Widget _bookCard(ContractedRevenue c) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('Book of business',
              subtitle: 'From the billing lines set on each store — what the '
                  'platform is worth per month, whether or not this month\'s '
                  'money has arrived. ${c.storeCount} stores, ${c.lineCount} '
                  'billing line${c.lineCount == 1 ? '' : 's'}.'),
          const SizedBox(height: 8),
          _kv('Monthly recurring revenue (MRR)', Formatters.money(c.mrr),
              hint: 'Subscribed lines that are current, due, or in grace'),
          _kv('Annual recurring revenue (ARR)', Formatters.money(c.arr),
              hint: 'MRR × 12'),
          _kv('Paying stores', '${c.payingStores}',
              hint: 'Stores contributing to MRR'),
          _kv('Average revenue per store (ARPA)', Formatters.money(c.arpa),
              hint: 'MRR ÷ paying stores'),
          const Divider(height: 18),
          _kv('MRR at risk', Formatters.money(c.mrrAtRisk),
              color: c.mrrAtRisk > 0 ? AppColors.warning : null,
              hint: '${c.inGrace} line${c.inGrace == 1 ? '' : 's'} past expiry, '
                  'still in grace — chase these first'),
          _kv('Lost MRR', Formatters.money(c.lostMrr),
              color: c.lostMrr > 0 ? AppColors.danger : null,
              hint: '${c.blocked} blocked line${c.blocked == 1 ? '' : 's'} — '
                  'not in MRR until they pay'),
          _kv('Due in the next 30 days', Formatters.money(c.dueIn30Days),
              hint: '${c.dueIn30DaysStores} store${c.dueIn30DaysStores == 1 ? '' : 's'} '
                  'renewing (price × minimum term)'),
          _kv('Trial pipeline', Formatters.money(c.trialPipeline),
              color: AppColors.info,
              hint: '${c.trial} priced trial${c.trial == 1 ? '' : 's'} — MRR '
                  'grows by this if every trial converts'),
          const Divider(height: 18),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusChip('${c.subscribed} subscribed', tone: StatusTone.success),
              StatusChip('${c.trial} on trial', tone: StatusTone.info),
              StatusChip('${c.inGrace} in grace',
                  tone: c.inGrace > 0 ? StatusTone.warning : StatusTone.neutral),
              StatusChip('${c.blocked} blocked',
                  tone: c.blocked > 0 ? StatusTone.danger : StatusTone.neutral),
              StatusChip('${c.unconfigured} unconfigured'),
              if (c.unpriced > 0)
                StatusChip('${c.unpriced} without a price', tone: StatusTone.warning),
            ],
          ),
          if (c.unconfigured > 0 || c.unpriced > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'A line with no billing set, or no monthly price, counts for '
                'nothing here — set them on the Stores tab and MRR will include them.',
                style: const TextStyle(
                    fontSize: 11.5, height: 1.35, color: AppColors.charcoal500),
              ),
            ),
        ],
      ),
    );
  }

  Widget _monthlyCard(SubscriptionReport r) {
    final months = r.monthly;
    final maxV = months.fold<double>(
        0, (m, x) => [m, x.collected, x.recognized].reduce((a, b) => a > b ? a : b));
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title(
            'Revenue by month',
            subtitle: 'Collected is cash by the month it was paid. Recognized '
                'spreads each payment evenly across the months its term covers.',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 6, label: Text('6m')),
                    ButtonSegment(value: 12, label: Text('12m')),
                    ButtonSegment(value: 24, label: Text('24m')),
                  ],
                  selected: {_months},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => _months = v.first),
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                ),
                IconButton(
                  tooltip: 'Copy as CSV',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () => _copyMonthly(r),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _legend(AppColors.brand600, 'Collected'),
              const SizedBox(width: 14),
              _legend(AppColors.sage400, 'Recognized'),
              const Spacer(),
              Text(
                'Window total ${Formatters.money(r.realized.inWindow)}',
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600,
                    color: AppColors.charcoal600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 150,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final m in months)
                  Expanded(
                    child: Tooltip(
                      message: '${m.label}\nCollected ${Formatters.money(m.collected)} '
                          '(${m.payments} payment${m.payments == 1 ? '' : 's'})\n'
                          'Recognized ${Formatters.money(m.recognized)}',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Expanded(child: _bar(m.collected, maxV, AppColors.brand600)),
                                  const SizedBox(width: 2),
                                  Expanded(child: _bar(m.recognized, maxV, AppColors.sage400)),
                                ],
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              months.length > 12
                                  ? m.month.substring(5)
                                  : m.label.substring(0, 3),
                              style: const TextStyle(
                                  fontSize: 9.5, color: AppColors.charcoal500),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _table(
            header: const ['Month', 'Collected', 'Recognized', 'Payments', 'Paystack', 'Offline'],
            rows: [
              for (final m in months.reversed)
                [
                  m.label,
                  Formatters.money(m.collected),
                  Formatters.money(m.recognized),
                  '${m.payments}',
                  Formatters.money(m.paystack),
                  Formatters.money(m.manual),
                ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _bar(double v, double max, Color color) {
    final h = max <= 0 ? 0.0 : (v / max).clamp(0.0, 1.0);
    return FractionallySizedBox(
      heightFactor: h == 0 ? 0.02 : h,
      alignment: Alignment.bottomCenter,
      child: Container(
        decoration: BoxDecoration(
          color: h == 0 ? AppColors.charcoal200 : color,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        ),
      ),
    );
  }

  Widget _legend(Color color, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                  color: color, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 5),
          Text(label,
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal600)),
        ],
      );

  Widget _mixCard(RealizedRevenue z) {
    final total = z.paystackAmount + z.manualAmount;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('How the money arrives',
              subtitle: '${z.paymentCount} successful payment'
                  '${z.paymentCount == 1 ? '' : 's'} all time — average '
                  '${Formatters.money(z.averagePayment)} for '
                  '${z.averageTermMonths.toStringAsFixed(1)} months.'),
          const SizedBox(height: 8),
          _kv('Paystack checkout', Formatters.money(z.paystackAmount),
              hint: '${z.paystackPayments} payment${z.paystackPayments == 1 ? '' : 's'}'
                  '${total > 0 ? ' · ${(z.paystackAmount / total * 100).toStringAsFixed(0)}%' : ''}'),
          _kv('Recorded offline', Formatters.money(z.manualAmount),
              hint: '${z.manualPayments} payment${z.manualPayments == 1 ? '' : 's'}'
                  '${total > 0 ? ' · ${(z.manualAmount / total * 100).toStringAsFixed(0)}%' : ''}'),
          if (z.byMethod.isNotEmpty) ...[
            const Divider(height: 18),
            for (final m in z.byMethod)
              _kv(paymentChannelLabel(m.method), Formatters.money(m.amount),
                  hint: '${m.payments} payment${m.payments == 1 ? '' : 's'}'
                      '${m.method == 'unknown' ? ' · older Paystack payments: use "Check with Paystack" on each to record the method' : ''}'),
          ],
        ],
      ),
    );
  }

  Widget _storesCard(SubscriptionReport r) {
    final tone = (String s) => switch (s) {
          'Blocked' => StatusTone.danger,
          'In grace' => StatusTone.warning,
          'Renewal due' => StatusTone.warning,
          'Active' => StatusTone.success,
          _ => StatusTone.neutral,
        };
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('By store',
              subtitle: 'Highest MRR first. "Paid in window" is the last '
                  '${r.months} months.',
              trailing: IconButton(
                tooltip: 'Copy as CSV',
                icon: const Icon(Icons.copy_rounded, size: 18),
                onPressed: () => _copyStores(r),
              )),
          const SizedBox(height: 8),
          if (r.stores.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                  child: Text('No stores yet.',
                      style: TextStyle(fontSize: 13, color: AppColors.charcoal500))),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 18,
                headingRowHeight: 36,
                dataRowMinHeight: 40,
                dataRowMaxHeight: 48,
                headingTextStyle: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal600),
                dataTextStyle: const TextStyle(fontSize: 12.5),
                columns: const [
                  DataColumn(label: Text('Store')),
                  DataColumn(label: Text('State')),
                  DataColumn(label: Text('MRR'), numeric: true),
                  DataColumn(label: Text('Price/mo'), numeric: true),
                  DataColumn(label: Text('Expires')),
                  DataColumn(label: Text('Paid in window'), numeric: true),
                  DataColumn(label: Text('Lifetime'), numeric: true),
                  DataColumn(label: Text('Payments'), numeric: true),
                  DataColumn(label: Text('Last paid')),
                ],
                rows: [
                  for (final s in r.stores)
                    DataRow(cells: [
                      DataCell(Text(
                          '${s.name}${s.lines > 1 ? ' (${s.lines} branches)' : ''}',
                          style: const TextStyle(fontWeight: FontWeight.w600))),
                      DataCell(StatusChip(s.state, tone: tone(s.state))),
                      DataCell(Text(Formatters.money(s.mrr))),
                      DataCell(Text(Formatters.money(s.monthlyPrice))),
                      DataCell(Text(s.expiresAt != null
                          ? '${Formatters.date(s.expiresAt!)}'
                              '${s.daysLeft != null ? ' (${s.daysLeft}d)' : ''}'
                          : '—')),
                      DataCell(Text(Formatters.money(s.paidInWindow))),
                      DataCell(Text(Formatters.money(s.lifetimePaid))),
                      DataCell(Text('${s.payments}')),
                      DataCell(Text(s.lastPaidAt != null
                          ? Formatters.date(s.lastPaidAt!)
                          : 'never')),
                    ]),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _table({required List<String> header, required List<List<String>> rows}) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 18,
        headingRowHeight: 34,
        dataRowMinHeight: 34,
        dataRowMaxHeight: 38,
        headingTextStyle: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal600),
        dataTextStyle: const TextStyle(fontSize: 12.5),
        columns: [
          for (var i = 0; i < header.length; i++)
            DataColumn(label: Text(header[i]), numeric: i > 0),
        ],
        rows: [
          for (final r in rows)
            DataRow(cells: [for (final c in r) DataCell(Text(c))]),
        ],
      ),
    );
  }
}
