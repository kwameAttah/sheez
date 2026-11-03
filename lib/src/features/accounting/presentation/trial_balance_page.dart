import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

final _tbProvider = FutureProvider.autoDispose.family<TrialBalance, (String, String)>(
  (ref, r) => ref.watch(accountingRepositoryProvider).trialBalance(from: r.$1, to: r.$2),
);

/// Accounting → Trial balance: "do the books add up?" Every account with its
/// opening balance, the period's movement and the closing balance, read from
/// the ledger's own balance rows — never from the POS tables.
class TrialBalancePage extends ConsumerStatefulWidget {
  const TrialBalancePage({super.key});

  @override
  ConsumerState<TrialBalancePage> createState() => _TrialBalancePageState();
}

class _TrialBalancePageState extends ConsumerState<TrialBalancePage> {
  String _from = periodLabelKey(DateTime.now());
  String _to = periodLabelKey(DateTime.now());
  bool _exporting = false;

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final bytes = await ref
          .read(accountingRepositoryProvider)
          .trialBalanceCsv(from: _from, to: _to);
      final name = 'TrialBalance_${_from}_$_to.csv';
      await Share.shareXFiles(
        [XFile.fromData(bytes, name: name, mimeType: 'text/csv')],
        fileNameOverrides: [name],
      );
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tb = ref.watch(_tbProvider((_from, _to)));
    return AccountingPage(
      title: 'Trial balance',
      subtitle: 'Every account and its balance. Total debits must equal total credits.',
      actions: [
        IconButton(
          tooltip: 'Export CSV',
          onPressed: _exporting ? null : _export,
          icon: const Icon(Icons.download_rounded),
        ),
      ],
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('From'),
                OutlinedButton(
                  onPressed: () async {
                    final m = await pickMonth(context, _from);
                    if (m != null) setState(() => _from = m.compareTo(_to) > 0 ? _to : m);
                  },
                  child: Text(periodName(_from)),
                ),
                const Text('to'),
                OutlinedButton(
                  onPressed: () async {
                    final m = await pickMonth(context, _to);
                    if (m != null) setState(() => _to = m.compareTo(_from) < 0 ? _from : m);
                  },
                  child: Text(periodName(_to)),
                ),
              ],
            ),
          ),
          Expanded(
            child: tb.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => isNotSetUpError(e)
                  ? const NotSetUpState()
                  : ErrorState(
                      message: '$e',
                      onRetry: () => ref.invalidate(_tbProvider((_from, _to))),
                    ),
              data: (t) => _TbView(tb: t),
            ),
          ),
        ],
      ),
    );
  }
}

class _TbView extends StatelessWidget {
  const _TbView({required this.tb});
  final TrialBalance tb;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth > 760;
        Widget row(TrialBalanceRow r, {bool bold = false, bool header = false}) {
          final w = bold ? FontWeight.w700 : FontWeight.w500;
          const hs = TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.charcoal500,
          );
          Widget num(int v) => SizedBox(
            width: wide ? 120 : 100,
            child: CentsText(v, weight: w, blankZero: true),
          );
          Widget head(String s) => SizedBox(
            width: wide ? 120 : 100,
            child: Text(s, textAlign: TextAlign.right, style: hs),
          );
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: header
                      ? const Text('Account', style: hs)
                      : Text(
                          r.code.isEmpty ? r.name : '${r.code}  ${r.name}',
                          style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w400),
                        ),
                ),
                if (header) ...[
                  if (wide) ...[head('Opening Dr'), head('Opening Cr')],
                  if (wide) ...[head('Debit'), head('Credit')],
                  head('Closing Dr'),
                  head('Closing Cr'),
                ] else ...[
                  if (wide) ...[
                    num(r.openingDebitCents),
                    num(r.openingCreditCents),
                    num(r.debitCents),
                    num(r.creditCents),
                  ],
                  num(r.closingDebitCents),
                  num(r.closingCreditCents),
                ],
              ],
            ),
          );
        }

        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          children: [
            Panel(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  StatusChip(
                    tb.balanced ? 'Balanced' : 'Not balanced',
                    tone: tb.balanced ? StatusTone.success : StatusTone.danger,
                    icon: tb.balanced ? Icons.check_rounded : Icons.close_rounded,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      tb.balanced
                          ? 'Total debits equal total credits to the pesewa.'
                          : 'Debits and credits differ by ₵${formatCents(tb.differenceCents.abs())}.',
                    ),
                  ),
                ],
              ),
            ),
            if (tb.pendingApprovals > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '${tb.pendingApprovals} ${tb.pendingApprovals == 1 ? 'entry is' : 'entries are'} waiting for approval and not included yet.',
                  style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
            const SizedBox(height: 12),
            Panel(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  Container(
                    decoration: const BoxDecoration(
                      color: AppColors.cream100,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                    ),
                    child: row(tb.totals, header: true),
                  ),
                  if (tb.rows.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No postings yet in this range.',
                        style: TextStyle(color: AppColors.charcoal500),
                      ),
                    ),
                  for (var i = 0; i < tb.rows.length; i++)
                    Container(
                      color: i.isOdd ? AppColors.cream50 : Colors.white,
                      child: row(tb.rows[i]),
                    ),
                  const Divider(height: 1),
                  row(tb.totals, bold: true),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Amounts in GHS. ${periodName(tb.from)} to ${periodName(tb.to)}, accrual basis. '
              'Revenue and expense accounts are cumulative from the start of the books.',
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        );
      },
    );
  }
}
