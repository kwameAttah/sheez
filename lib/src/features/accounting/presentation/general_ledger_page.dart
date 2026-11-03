import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/accounting.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';
import 'journals_page.dart';

final _glProvider = FutureProvider.autoDispose.family<GeneralLedger, (String, String, String)>(
  (ref, q) =>
      ref.watch(accountingRepositoryProvider).generalLedger(account: q.$1, from: q.$2, to: q.$3),
);

/// Accounting → General ledger: one account, line by line, with a running
/// balance in the account's own direction. Tap a line for its journal.
class GeneralLedgerPage extends ConsumerStatefulWidget {
  const GeneralLedgerPage({super.key, this.initialAccount});
  final String? initialAccount;

  @override
  ConsumerState<GeneralLedgerPage> createState() => _GeneralLedgerPageState();
}

class _GeneralLedgerPageState extends ConsumerState<GeneralLedgerPage> {
  late String _account = widget.initialAccount ?? '1000';
  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(ledgerAccountsProvider).valueOrNull ?? const <LedgerAccount>[];
    final current = accounts.where((a) => a.code == _account).firstOrNull;
    final q = (_account, AccountingRepository.dateKey(_from), AccountingRepository.dateKey(_to));
    final gl = ref.watch(_glProvider(q));
    return AccountingPage(
      title: 'General ledger',
      subtitle: 'Everything that went through one account. Up to three months at a time.',
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.account_tree_outlined, size: 18),
                  label: Text(current?.label ?? _account),
                  onPressed: accounts.isEmpty
                      ? null
                      : () async {
                          final a = await pickAccount(context, accounts);
                          if (a != null) setState(() => _account = a.code);
                        },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.date_range_rounded, size: 18),
                  label: Text('${Formatters.date(_from)} – ${Formatters.date(_to)}'),
                  onPressed: () async {
                    final r = await showDateRangePicker(
                      context: context,
                      firstDate: DateTime(DateTime.now().year - 3),
                      lastDate: DateTime.now(),
                      initialDateRange: DateTimeRange(start: _from, end: _to),
                    );
                    if (r != null) {
                      setState(() {
                        _from = r.start;
                        _to = r.end.difference(r.start).inDays > 92
                            ? r.start.add(const Duration(days: 92))
                            : r.end;
                      });
                    }
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: gl.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => isNotSetUpError(e)
                  ? const NotSetUpState()
                  : ErrorState(message: '$e', onRetry: () => ref.invalidate(_glProvider(q))),
              data: (g) => ListView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                children: [
                  Panel(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      children: [
                        _sumRow('Balance at ${niceDate(g.from)}', g.openingBalanceCents),
                        _sumRow('Money in (debits)', g.totalDebitCents),
                        _sumRow('Money out (credits)', g.totalCreditCents),
                        const Divider(),
                        _sumRow('Balance at ${niceDate(g.to)}', g.closingBalanceCents, bold: true),
                        const SizedBox(height: 4),
                        Text(
                          'Balances are shown in this account\'s normal direction '
                          '(${g.account.normalSide == 'DEBIT' ? 'debit' : 'credit'}); brackets mean the opposite.',
                          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (g.entries.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Nothing went through this account in these dates.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.charcoal500),
                      ),
                    ),
                  for (final e in g.entries)
                    Card(
                      elevation: 0,
                      margin: const EdgeInsets.only(bottom: 6),
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: AppColors.cream200),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => showJournalSheet(context, e.journalId),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(e.memo, maxLines: 2, overflow: TextOverflow.ellipsis),
                                    Text(
                                      '${niceDate(e.date)} · ${e.number}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: AppColors.charcoal500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(
                                width: 96,
                                child: CentsText(
                                  e.debitCents > 0 ? e.debitCents : -e.creditCents,
                                  color: e.debitCents > 0
                                      ? AppColors.charcoal900
                                      : AppColors.charcoal600,
                                ),
                              ),
                              SizedBox(
                                width: 104,
                                child: CentsText(e.balanceCents, weight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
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

  Widget _sumRow(String label, int cents, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w400),
          ),
        ),
        CentsText(cents, weight: bold ? FontWeight.w700 : FontWeight.w500),
      ],
    ),
  );
}
