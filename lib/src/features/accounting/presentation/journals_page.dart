import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

class _JournalQuery {
  const _JournalQuery({
    required this.from,
    required this.to,
    this.source,
    this.status,
    this.q = '',
  });
  final String from;
  final String to;
  final String? source;
  final String? status;
  final String q;

  @override
  bool operator ==(Object o) =>
      o is _JournalQuery &&
      o.from == from &&
      o.to == to &&
      o.source == source &&
      o.status == status &&
      o.q == q;
  @override
  int get hashCode => Object.hash(from, to, source, status, q);
}

final _journalsProvider = FutureProvider.autoDispose.family<Paginated<Journal>, _JournalQuery>(
  (ref, q) => ref
      .watch(accountingRepositoryProvider)
      .journals(from: q.from, to: q.to, source: q.source, status: q.status, q: q.q),
);

/// Accounting → Journals: everything that was recorded (the general journal),
/// filterable by date, source and status. Tap one for its lines.
class JournalsPage extends ConsumerStatefulWidget {
  const JournalsPage({super.key});

  @override
  ConsumerState<JournalsPage> createState() => _JournalsPageState();
}

class _JournalsPageState extends ConsumerState<JournalsPage> {
  late DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  String? _source;
  String? _status;
  String _q = '';

  _JournalQuery get _query => _JournalQuery(
    from: AccountingRepository.dateKey(_from),
    to: AccountingRepository.dateKey(_to),
    source: _source,
    status: _status,
    q: _q,
  );

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    final data = ref.watch(_journalsProvider(_query));
    return AccountingPage(
      title: 'Journals',
      subtitle: 'What was recorded in the books, newest first.',
      floatingActionButton: perms.can('accounting.post')
          ? FloatingActionButton.extended(
              onPressed: () => context.go('/accounting/journals/new'),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Manual journal'),
            )
          : null,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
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
                        _to = r.end;
                      });
                    }
                  },
                ),
                SizedBox(
                  width: 200,
                  child: DropdownButton<String?>(
                    isExpanded: true,
                    value: _source,
                    hint: const Text('All sources'),
                    onChanged: (v) => setState(() => _source = v),
                    items: const [
                      DropdownMenuItem(value: null, child: Text('All sources')),
                      DropdownMenuItem(value: 'SALE', child: Text('Sales')),
                      DropdownMenuItem(value: 'SALE_VOID', child: Text('Voided sales')),
                      DropdownMenuItem(value: 'TILL_CLOSE', child: Text('Till closes')),
                      DropdownMenuItem(value: 'EXPENSE', child: Text('Expenses')),
                      DropdownMenuItem(value: 'INCOME', child: Text('Other income')),
                      DropdownMenuItem(value: 'BILL', child: Text('Supplier bills')),
                      DropdownMenuItem(value: 'BILL_PAYMENT', child: Text('Supplier payments')),
                      DropdownMenuItem(value: 'STOCK', child: Text('Stock movements')),
                      DropdownMenuItem(value: 'ONLINE_ORDER', child: Text('Online orders')),
                      DropdownMenuItem(value: 'PAYOUT', child: Text('Payouts')),
                      DropdownMenuItem(value: 'REVERSAL', child: Text('Corrections')),
                      DropdownMenuItem(value: 'MANUAL', child: Text('Manual journals')),
                    ],
                  ),
                ),
                SizedBox(
                  width: 200,
                  child: DropdownButton<String?>(
                    isExpanded: true,
                    value: _status,
                    hint: const Text('Any status'),
                    onChanged: (v) => setState(() => _status = v),
                    items: const [
                      DropdownMenuItem(value: null, child: Text('Any status')),
                      DropdownMenuItem(value: 'POSTED', child: Text('Posted')),
                      DropdownMenuItem(
                        value: 'PENDING_APPROVAL',
                        child: Text('Waiting for approval'),
                      ),
                      DropdownMenuItem(value: 'REJECTED', child: Text('Rejected')),
                    ],
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: TextField(
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      hintText: 'Number, receipt, words',
                    ),
                    onSubmitted: (v) => setState(() => _q = v.trim()),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<Paginated<Journal>>(
              value: data,
              onRetry: () => ref.invalidate(_journalsProvider(_query)),
              isEmpty: (p) => p.items.isEmpty,
              empty: const EmptyState(
                title: 'No journals in this range',
                message:
                    'Sales and expenses appear here within 15 minutes, or press "Bring up to date" on the Overview.',
                icon: Icons.receipt_long_outlined,
              ),
              data: (page) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
                itemCount: page.items.length + (page.pagination.total > page.items.length ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  if (i >= page.items.length) {
                    return Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        'Showing the latest ${page.items.length} of ${page.pagination.total}. Narrow the dates or filters to see more.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                      ),
                    );
                  }
                  return JournalTile(
                    journal: page.items[i],
                    onChanged: () => ref.invalidate(_journalsProvider(_query)),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

StatusChip journalStatusChip(Journal j) => switch (j.status) {
  'PENDING_APPROVAL' => const StatusChip('Waiting for approval', tone: StatusTone.warning),
  'REJECTED' => const StatusChip('Rejected', tone: StatusTone.danger),
  _ =>
    j.reversedByNumber != null
        ? const StatusChip('Reversed', tone: StatusTone.neutral)
        : const StatusChip('Posted', tone: StatusTone.success),
};

class JournalTile extends StatelessWidget {
  const JournalTile({super.key, required this.journal, this.onChanged});
  final Journal journal;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final j = journal;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => showJournalSheet(context, j.id, onChanged: onChanged),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cream200),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(j.memo, style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 2),
                    const SizedBox(height: 4),
                    Text(
                      '${j.number} · ${niceDate(j.date)} · ${journalSourceLabel(j.source)}',
                      style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  CentsText(j.totalCents, weight: FontWeight.w600),
                  const SizedBox(height: 4),
                  journalStatusChip(j),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Journal detail: lines, who/when, and the actions this user may take
/// (approve / reject a pending one, reverse a posted manual one).
Future<void> showJournalSheet(BuildContext context, String id, {VoidCallback? onChanged}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.cream50,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.88,
      child: _JournalSheet(id: id, onChanged: onChanged),
    ),
  );
}

final _journalProvider = FutureProvider.autoDispose.family<Journal, String>(
  (ref, id) => ref.watch(accountingRepositoryProvider).journal(id),
);

class _JournalSheet extends ConsumerStatefulWidget {
  const _JournalSheet({required this.id, this.onChanged});
  final String id;
  final VoidCallback? onChanged;

  @override
  ConsumerState<_JournalSheet> createState() => _JournalSheetState();
}

class _JournalSheetState extends ConsumerState<_JournalSheet> {
  bool _busy = false;

  Future<void> _act(Future<void> Function() fn, String done) async {
    setState(() => _busy = true);
    try {
      await fn();
      ref.invalidate(_journalProvider(widget.id));
      invalidateLedger(ref);
      widget.onChanged?.call();
      if (!mounted) return;
      // The decision is made: close the sheet (a modal left open survives a
      // browser back/forward and would cover whatever page comes next) and
      // say what happened on the page underneath.
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    final repo = ref.read(accountingRepositoryProvider);
    final value = ref.watch(_journalProvider(widget.id));
    return AsyncValueView<Journal>(
      value: value,
      onRetry: () => ref.invalidate(_journalProvider(widget.id)),
      data: (j) {
        final debit = j.lines.fold<int>(0, (s, l) => s + l.debitCents);
        final credit = j.lines.fold<int>(0, (s, l) => s + l.creditCents);
        final meta = j.meta ?? const {};
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    j.number,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                journalStatusChip(j),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            Text(j.memo, style: const TextStyle(fontSize: 16)),
            const SizedBox(height: 6),
            Text(
              '${niceDate(j.date)} · ${journalSourceLabel(j.source)} · recorded by ${j.createdByName}',
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            if (j.reason != null && j.reason!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('Reason: ${j.reason}', style: const TextStyle(color: AppColors.charcoal700)),
            ],
            if (j.latePostingFromDate != null) ...[
              const SizedBox(height: 10),
              StatusChip(
                'Posted late: happened ${niceDate(j.latePostingFromDate!)} in a closed month',
                tone: StatusTone.info,
                icon: Icons.history_rounded,
              ),
            ],
            if (j.source == 'TILL_CLOSE' && meta['countedCashCents'] != null) ...[
              const SizedBox(height: 12),
              Panel(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _kv('Counted cash', meta['countedCashCents']),
                    _kv('Expected (from payments)', meta['expectedCashCents']),
                    _kv('Difference', meta['differenceCents']),
                    if (meta['posExpectedCashCents'] != null &&
                        meta['posExpectedCashCents'] != meta['expectedCashCents'])
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'The till screen expected ₵${formatCents((meta['posExpectedCashCents'] as num).toInt())}: it counts a split payment by its main method only. The figure above counts every cash payment.',
                          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Panel(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              child: Column(
                children: [
                  const _LineHeader(),
                  const Divider(height: 1),
                  for (final l in j.lines) _LineRow(line: l),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text('Total', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        SizedBox(width: 110, child: CentsText(debit, weight: FontWeight.w700)),
                        SizedBox(width: 110, child: CentsText(credit, weight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (j.approvedByName != null)
              Text(
                'Approved by ${j.approvedByName}${j.selfApproved ? ' (self-approved: no one else could approve)' : ''}',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            if (j.rejectedByName != null)
              Text(
                'Rejected by ${j.rejectedByName}: ${j.rejectionComment ?? ''}',
                style: const TextStyle(fontSize: 12, color: AppColors.danger),
              ),
            if (j.reversesNumber != null)
              Text(
                'Reverses ${j.reversesNumber}',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            if (j.reversedByNumber != null)
              Text(
                'Reversed by ${j.reversedByNumber}',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            const SizedBox(height: 20),
            if (j.isPending && perms.can('accounting.approve'))
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              final c = await askForText(
                                context,
                                title: 'Reject ${j.number}',
                                label: 'Why is it being rejected?',
                                confirm: 'Reject',
                              );
                              if (c != null) await _act(() => repo.reject(j.id, c), 'Rejected.');
                            },
                      child: const Text('Reject'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _act(() => repo.approve(j.id), 'Approved and posted.'),
                      child: const Text('Approve and post'),
                    ),
                  ),
                ],
              ),
            if (j.isPosted &&
                j.isManual &&
                j.reversedByNumber == null &&
                perms.can('accounting.post'))
              OutlinedButton.icon(
                icon: const Icon(Icons.undo_rounded, size: 18),
                onPressed: _busy
                    ? null
                    : () async {
                        final r = await askForText(
                          context,
                          title: 'Reverse ${j.number}',
                          label: 'Why is it being reversed?',
                          confirm: 'Reverse',
                          help:
                              'A posted journal is never edited. Reversing posts its mirror image dated today; then record the correct entry.',
                        );
                        if (r != null) {
                          await _act(
                            () async => repo.reverse(j.id, reason: r),
                            'Reversal recorded.',
                          );
                        }
                      },
                label: const Text('Reverse this journal'),
              ),
            if (j.isPosted && !j.isManual)
              const Text(
                'Automatic entries are corrected where they came from: void the sale or edit the expense, and the books follow.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
          ],
        );
      },
    );
  }

  Widget _kv(String k, dynamic cents) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        Expanded(child: Text(k)),
        CentsText((cents as num?)?.toInt() ?? 0),
      ],
    ),
  );
}

class _LineHeader extends StatelessWidget {
  const _LineHeader();
  @override
  Widget build(BuildContext context) {
    const s = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.charcoal500);
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(child: Text('Account', style: s)),
          SizedBox(
            width: 110,
            child: Text('Debit (GHS)', textAlign: TextAlign.right, style: s),
          ),
          SizedBox(
            width: 110,
            child: Text('Credit (GHS)', textAlign: TextAlign.right, style: s),
          ),
        ],
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({required this.line});
  final JournalLine line;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${line.accountCode} ${line.accountName}'),
                if (line.note != null && line.note!.isNotEmpty)
                  Text(
                    line.note!,
                    style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
              ],
            ),
          ),
          SizedBox(width: 110, child: CentsText(line.debitCents, blankZero: true)),
          SizedBox(width: 110, child: CentsText(line.creditCents, blankZero: true)),
        ],
      ),
    );
  }
}
