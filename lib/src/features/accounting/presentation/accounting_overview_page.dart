import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

/// Accounting → Overview. Before set-up: pick the day the books start. After:
/// "do the books add up, is anything waiting, did anything fail to post?" in
/// one screen, plus the way into every other ledger page.
class AccountingOverviewPage extends ConsumerStatefulWidget {
  const AccountingOverviewPage({super.key});

  @override
  ConsumerState<AccountingOverviewPage> createState() => _AccountingOverviewPageState();
}

class _AccountingOverviewPageState extends ConsumerState<AccountingOverviewPage> {
  bool _syncing = false;

  Future<void> _sync() async {
    setState(() => _syncing = true);
    try {
      final r = await ref.read(accountingRepositoryProvider).sync();
      int posted(String k) => ((r[k] as Map?)?['posted'] as num?)?.toInt() ?? 0;
      final n = posted('sales') + posted('sessions') + posted('finance') + posted('retried');
      if (mounted) {
        showAccountingMessage(
          context,
          n == 0 ? 'Already up to date.' : 'Posted $n new ${n == 1 ? 'entry' : 'entries'}.',
        );
      }
      invalidateLedger(ref);
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(accountingStatusProvider);
    final perms = ref.watch(permissionsProvider);
    return AccountingPage(
      title: 'Accounting',
      subtitle: 'Your books, kept automatically from sales, till closes and expenses.',
      // Nothing to bring up to date until the books exist.
      primaryAction: perms.can('accounting.post') && (status.valueOrNull?.initialized ?? false)
          ? FilledButton.tonalIcon(
              onPressed: _syncing ? null : _sync,
              icon: _syncing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded, size: 18),
              label: const Text('Bring up to date'),
            )
          : null,
      child: AsyncValueView<AccountingStatus>(
        value: status,
        onRetry: () => ref.invalidate(accountingStatusProvider),
        data: (s) => s.initialized
            ? _Dashboard(status: s)
            : _SetupCard(canManage: perms.can('accounting.manage')),
      ),
    );
  }
}

class _SetupCard extends ConsumerStatefulWidget {
  const _SetupCard({required this.canManage});
  final bool canManage;

  @override
  ConsumerState<_SetupCard> createState() => _SetupCardState();
}

class _SetupCardState extends ConsumerState<_SetupCard> {
  late DateTime _start = DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _busy = false;

  Future<void> _go() async {
    setState(() => _busy = true);
    try {
      await ref.read(accountingRepositoryProvider).setup(AccountingRepository.dateKey(_start));
      await ref.read(accountingRepositoryProvider).sync();
      invalidateLedger(ref);
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Set up your books',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'FoodBase will create a standard restaurant chart of accounts and, from the '
                'start date you choose, post every sale, void, till close and expense into it '
                'automatically. Nothing before the start date is touched. You can add opening '
                'balances afterwards with a manual journal.',
                style: TextStyle(color: AppColors.charcoal600, height: 1.4),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Text('Start date', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: !widget.canManage
                        ? null
                        : () async {
                            final d = await showDatePicker(
                              context: context,
                              initialDate: _start,
                              firstDate: DateTime(DateTime.now().year - 3),
                              lastDate: DateTime.now(),
                            );
                            if (d != null) setState(() => _start = d);
                          },
                    icon: const Icon(Icons.event_rounded, size: 18),
                    label: Text(Formatters.date(_start)),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (widget.canManage)
                FilledButton(
                  onPressed: _busy ? null : _go,
                  child: Text(_busy ? 'Setting up…' : 'Set up my books'),
                )
              else
                const Text(
                  'Only someone with "Manage accounts, limits & periods" (usually the owner) can do this.',
                  style: TextStyle(color: AppColors.charcoal500),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Dashboard extends ConsumerWidget {
  const _Dashboard({required this.status});
  final AccountingStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = status;
    final exceptions = ref.watch(ledgerExceptionsProvider);
    final lastRun = s.settings.lastRunAt;
    final verdict = !s.booksBalanced
        ? 'The books do not add up: debits and credits differ by ₵${formatCents(s.differenceCents.abs())}. Contact support.'
        : s.exceptions > 0
        ? '${s.exceptions} ${s.exceptions == 1 ? 'entry' : 'entries'} could not be posted. Fix them below so the books are complete.'
        : s.pendingApprovals > 0
        ? 'The books add up. ${s.pendingApprovals} ${s.pendingApprovals == 1 ? 'entry is' : 'entries are'} waiting for approval.'
        : 'The books add up and everything is posted.';
    final tone = !s.booksBalanced || s.exceptions > 0
        ? StatusTone.danger
        : s.pendingApprovals > 0
        ? StatusTone.warning
        : StatusTone.success;
    final toneWord = switch (tone) {
      StatusTone.danger => 'Act',
      StatusTone.warning => 'Watch',
      _ => 'Good',
    };

    return RefreshIndicator(
      onRefresh: () async => invalidateLedger(ref),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth > 760 ? 4 : 2;
              final w = (c.maxWidth - (cols - 1) * 12) / cols;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: w,
                    child: KpiTile(
                      label: 'Books check',
                      value: s.booksBalanced ? 'Balanced' : 'Not balanced',
                      color: s.booksBalanced ? AppColors.sage600 : AppColors.danger,
                      icon: s.booksBalanced ? Icons.check_circle_rounded : Icons.error_rounded,
                      onTap: () => context.go('/accounting/trial-balance'),
                    ),
                  ),
                  SizedBox(
                    width: w,
                    child: KpiTile(
                      label: 'Waiting for approval',
                      value: '${s.pendingApprovals}',
                      icon: Icons.how_to_reg_rounded,
                      onTap: () => context.go('/accounting/approvals'),
                    ),
                  ),
                  SizedBox(
                    width: w,
                    child: KpiTile(
                      label: 'Problems to fix',
                      value: '${s.exceptions}',
                      color: s.exceptions > 0 ? AppColors.danger : AppColors.charcoal900,
                      icon: Icons.report_gmailerrorred_rounded,
                    ),
                  ),
                  SizedBox(
                    width: w,
                    child: KpiTile(
                      label: 'Last updated',
                      value: lastRun == null ? 'Not yet' : Formatters.smartDate(lastRun),
                      caption: lastRun == null
                          ? 'Updates every 15 minutes'
                          : Formatters.time(lastRun),
                      icon: Icons.schedule_rounded,
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Panel(
            child: Row(
              children: [
                StatusChip(toneWord, tone: tone),
                const SizedBox(width: 12),
                Expanded(child: Text(verdict, style: const TextStyle(fontSize: 16, height: 1.35))),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Books started ${niceDate(s.settings.startDate ?? '')}. '
            '${periodName(s.currentPeriod ?? '')} is ${(s.currentPeriodStatus ?? 'OPEN').toLowerCase()}.',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          if (s.exceptions > 0) ...[
            const SizedBox(height: 20),
            const Text(
              'Could not post',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 8),
            exceptions.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text('$e'),
              data: (list) => Column(
                children: [
                  for (final e in list)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Panel(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${_sourceName(e.sourceType)} ${e.sourceRef ?? ''}',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(e.message, style: const TextStyle(color: AppColors.charcoal600)),
                            const SizedBox(height: 4),
                            Text(
                              'Tried ${e.attempts} ${e.attempts == 1 ? 'time' : 'times'}. It is retried automatically once fixed.',
                              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          const Text('Books', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          for (final l in _links)
            Card(
              elevation: 0,
              color: Colors.white,
              margin: const EdgeInsets.only(bottom: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.cream200),
              ),
              child: ListTile(
                leading: Icon(l.$3, color: AppColors.brand600),
                title: Text(l.$1, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(l.$2),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.go(l.$4),
              ),
            ),
        ],
      ),
    );
  }

  static String _sourceName(String t) => switch (t) {
    'sale' => 'Sale',
    'session' => 'Till close',
    'finance_transaction' => 'Expense',
    'finance_transaction_deleted' => 'Deleted expense',
    'vendor_invoice' => 'Supplier bill',
    'vendor_invoice_payment' => 'Supplier payment',
    'stock_adjustment' => 'Stock movement',
    'delivery_order' => 'Online order',
    'payout_credit' => 'Platform fee',
    'payout' => 'Payout',
    _ => t,
  };

  static const _links = <(String, String, IconData, String)>[
    (
      'Journals',
      'Everything that was recorded, and manual journals',
      Icons.receipt_long_outlined,
      '/accounting/journals',
    ),
    (
      'Trial balance',
      'Do the books add up? Every account with its balance',
      Icons.balance_outlined,
      '/accounting/trial-balance',
    ),
    (
      'General ledger',
      'One account, line by line, with a running balance',
      Icons.list_alt_outlined,
      '/accounting/ledger',
    ),
    (
      'Chart of accounts',
      'The accounts your money is sorted into',
      Icons.account_tree_outlined,
      '/accounting/accounts',
    ),
    (
      'Periods & settings',
      'Close and lock months, limits, where money is posted',
      Icons.tune_rounded,
      '/accounting/settings',
    ),
  ];
}
