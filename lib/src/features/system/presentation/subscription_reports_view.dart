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
    final b = StringBuffer(
        'month,total,subscriptions,subscriptions_recognized,subscription_payments,'
        'order_platform_fee,order_processing_fee,wallet_topups,wallet_usage\n');
    for (final m in r.monthly) {
      b.writeln('${m.month},${m.total.toStringAsFixed(2)},'
          '${m.collected.toStringAsFixed(2)},${m.recognized.toStringAsFixed(2)},'
          '${m.payments},${m.orderPlatformFee.toStringAsFixed(2)},'
          '${m.orderProcessingFee.toStringAsFixed(2)},'
          '${m.walletTopUps.toStringAsFixed(2)},${m.walletUsage.toStringAsFixed(2)}');
    }
    await Clipboard.setData(ClipboardData(text: b.toString()));
    _snack('Monthly table copied as CSV');
  }

  Future<void> _copyStores(SubscriptionReport r) async {
    final b = StringBuffer(
        'store,slug,state,mode,monthly_price,mrr,expires,days_left,'
        'revenue_in_window,revenue_lifetime,subscriptions_in_window,subscriptions_lifetime,'
        'subscription_payments,last_subscription_payment,order_fees_in_window,'
        'order_fees_lifetime,wallet_topups_in_window,wallet_topups_lifetime,wallet_balance\n');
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
        s.revenueInWindow.toStringAsFixed(2),
        s.revenueLifetime.toStringAsFixed(2),
        s.paidInWindow.toStringAsFixed(2),
        s.lifetimePaid.toStringAsFixed(2),
        s.payments.toString(),
        s.lastPaidAt?.toIso8601String().substring(0, 10) ?? '',
        s.orderFeesInWindow.toStringAsFixed(2),
        s.orderFeesLifetime.toStringAsFixed(2),
        s.walletTopUpsInWindow.toStringAsFixed(2),
        s.walletTopUpsLifetime.toStringAsFixed(2),
        s.walletBalance.toStringAsFixed(2),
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
        final t = r.streams.total;
        return ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            // All platform revenue — every stream, summed.
            ConsoleStatRow([
              ConsoleStat(
                  label: 'Revenue this month',
                  value: Formatters.money(t.thisMonth),
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'Revenue last 30 days',
                  value: Formatters.money(t.last30Days),
                  accent: AppColors.success),
              ConsoleStat(
                  label: 'Revenue this year',
                  value: Formatters.money(t.ytd),
                  accent: AppColors.info),
              ConsoleStat(
                  label: 'Lifetime revenue',
                  value: Formatters.money(t.lifetime),
                  accent: AppColors.charcoal500),
            ]),
            // The subscription book.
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
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _streamsCard(r),
                  const SizedBox(height: 12),
                  _monthlyCard(r),
                  const SizedBox(height: 12),
                  _bookCard(c),
                  const SizedBox(height: 12),
                  _mixCard(z),
                  const SizedBox(height: 12),
                  _storesCard(r),
                  const SizedBox(height: 10),
                  Text(
                    'Generated ${r.generatedAt != null ? Formatters.dateTime(r.generatedAt!) : 'now'}. '
                    'Test-mode payments and test top-ups are excluded everywhere.',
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

  /// Where the money comes from: each stream's window and lifetime figures,
  /// its share of the window total, and the details that explain it.
  Widget _streamsCard(SubscriptionReport r) {
    final s = r.streams;
    final total = s.total.inWindow;
    Widget stream({
      required Color color,
      required String name,
      required String explain,
      required RevenueBucket bucket,
      required List<Widget> details,
    }) {
      final share = total > 0 ? (bucket.inWindow / total).clamp(0.0, 1.0) : 0.0;
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                        color: color, borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(name,
                      style: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w700)),
                ),
                Text(Formatters.money(bucket.inWindow),
                    style: AppTypography.display(size: 16)),
                const SizedBox(width: 6),
                Text('${(share * 100).toStringAsFixed(0)}%',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: share,
                minHeight: 5,
                backgroundColor: AppColors.charcoal100,
                color: color,
              ),
            ),
            const SizedBox(height: 4),
            Text(explain,
                style: const TextStyle(
                    fontSize: 11.5, height: 1.35, color: AppColors.charcoal500)),
            ...details,
          ],
        ),
      );
    }

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('Where the money comes from',
              subtitle: 'Every stream of platform revenue over the last '
                  '${r.months} months, and its share. Total '
                  '${Formatters.money(total)} in the window, '
                  '${Formatters.money(s.total.lifetime)} lifetime.'),
          stream(
            color: AppColors.brand600,
            name: 'Subscriptions',
            explain: 'What stores pay for the till — Paystack checkouts and '
                'payments recorded offline.',
            bucket: s.subscriptions,
            details: [
              _kv('This month', Formatters.money(s.subscriptions.thisMonth)),
              _kv('Lifetime', Formatters.money(s.subscriptions.lifetime),
                  hint: '${s.subscriptions.count} payment${s.subscriptions.count == 1 ? '' : 's'}'),
            ],
          ),
          stream(
            color: AppColors.sage500,
            name: 'Online order fees',
            explain: 'Kept from orders paid through the central gateway: the '
                'platform fee deducted from the store\'s payout, plus the '
                'processing fee the customer paid on top. Fees collected on a '
                'store\'s OWN Paystack account are theirs and are not counted.',
            bucket: s.orderFees,
            details: [
              _kv('Platform fee (from payouts)', Formatters.money(s.orderPlatformFee.inWindow),
                  hint: 'Lifetime ${Formatters.money(s.orderPlatformFee.lifetime)} · '
                      'from ${Formatters.money(s.orderGross.inWindow)} of goods sold online in the window'),
              _kv('Processing fee (from customers)', Formatters.money(s.orderProcessingFee.inWindow),
                  hint: 'Lifetime ${Formatters.money(s.orderProcessingFee.lifetime)} · '
                      '${s.orderProcessingFee.count} paid order${s.orderProcessingFee.count == 1 ? '' : 's'}'),
              _kv('Stores producing fees', '${s.storesWithOrderFees}'),
            ],
          ),
          stream(
            color: AppColors.warning,
            name: 'Wallet top-ups',
            explain: 'Prepaid credit stores buy for SMS, email and AI. Counted '
                'when the top-up is collected; usage is shown so you can see how '
                'fast it is being spent, and the balance is what stores have '
                'paid for but not yet used.',
            bucket: s.walletTopUps,
            details: [
              _kv('Used in window', Formatters.money(s.walletUsage.inWindow),
                  hint: 'Lifetime used ${Formatters.money(s.walletUsage.lifetime)} of '
                      '${Formatters.money(s.walletTopUps.lifetime)} topped up'),
              _kv('Balance held (unspent)', Formatters.money(s.walletBalance),
                  color: AppColors.charcoal600,
                  hint: 'Prepaid, not yet earned — ${s.storesWithTopUps} '
                      'store${s.storesWithTopUps == 1 ? ' has' : 's have'} ever topped up'),
            ],
          ),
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
        0, (m, x) => [m, x.total, x.recognized].reduce((a, b) => a > b ? a : b));
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title(
            'Revenue by month',
            subtitle: 'Each bar is the month\'s cash, stacked by stream. '
                'Subscription cash is by the month it was paid; the table also '
                'shows it recognized — spread evenly across the months each '
                'term covers.',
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
          Wrap(
            spacing: 14,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _legend(AppColors.brand600, 'Subscriptions'),
              _legend(AppColors.sage500, 'Order fees'),
              _legend(AppColors.warning, 'Wallet top-ups'),
              Text(
                'Window total ${Formatters.money(r.streams.total.inWindow)}',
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
                      message: '${m.label} — ${Formatters.money(m.total)}\n'
                          'Subscriptions ${Formatters.money(m.collected)} '
                          '(${m.payments} payment${m.payments == 1 ? '' : 's'}; '
                          'recognized ${Formatters.money(m.recognized)})\n'
                          'Order fees ${Formatters.money(m.orderFees)}\n'
                          'Wallet top-ups ${Formatters.money(m.walletTopUps)}',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Expanded(
                              child: _stackedBar(
                                maxV,
                                [
                                  (m.collected, AppColors.brand600),
                                  (m.orderFees, AppColors.sage500),
                                  (m.walletTopUps, AppColors.warning),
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
            header: const [
              'Month',
              'Total',
              'Subscriptions',
              'Recognized',
              'Payments',
              'Order fees',
              'Top-ups',
              'Wallet used',
            ],
            rows: [
              for (final m in months.reversed)
                [
                  m.label,
                  Formatters.money(m.total),
                  Formatters.money(m.collected),
                  Formatters.money(m.recognized),
                  '${m.payments}',
                  Formatters.money(m.orderFees),
                  Formatters.money(m.walletTopUps),
                  Formatters.money(m.walletUsage),
                ],
            ],
          ),
        ],
      ),
    );
  }

  /// One month's bar: the streams stacked bottom-up, scaled to [max]. An empty
  /// month draws a hairline so the axis still reads.
  Widget _stackedBar(double max, List<(double, Color)> parts) {
    final total = parts.fold<double>(0, (s, p) => s + (p.$1 > 0 ? p.$1 : 0));
    if (max <= 0 || total <= 0) {
      return FractionallySizedBox(
        heightFactor: 0.02,
        alignment: Alignment.bottomCenter,
        child: Container(color: AppColors.charcoal200),
      );
    }
    return FractionallySizedBox(
      heightFactor: (total / max).clamp(0.0, 1.0),
      alignment: Alignment.bottomCenter,
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        child: Column(
          children: [
            // Top of the stack first, so the first stream sits at the bottom.
            for (final p in parts.reversed)
              if (p.$1 > 0)
                Expanded(
                  flex: (p.$1 / total * 1000).round().clamp(1, 1000),
                  child: Container(color: p.$2),
                ),
          ],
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
              subtitle: 'Highest MRR first. "In window" is the last '
                  '${r.months} months; Revenue is subscriptions + order fees '
                  '+ wallet top-ups.',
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
                  DataColumn(label: Text('Revenue in window'), numeric: true),
                  DataColumn(label: Text('Subscriptions'), numeric: true),
                  DataColumn(label: Text('Order fees'), numeric: true),
                  DataColumn(label: Text('Top-ups'), numeric: true),
                  DataColumn(label: Text('Lifetime revenue'), numeric: true),
                  DataColumn(label: Text('Wallet held'), numeric: true),
                  DataColumn(label: Text('Last sub. payment')),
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
                      DataCell(Text(Formatters.money(s.revenueInWindow),
                          style: const TextStyle(fontWeight: FontWeight.w600))),
                      DataCell(Text(Formatters.money(s.paidInWindow))),
                      DataCell(Text(Formatters.money(s.orderFeesInWindow))),
                      DataCell(Text(Formatters.money(s.walletTopUpsInWindow))),
                      DataCell(Text(Formatters.money(s.revenueLifetime))),
                      DataCell(Text(Formatters.money(s.walletBalance))),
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
