import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/accounting.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

class _LineDraft {
  LedgerAccount? account;
  final debit = TextEditingController();
  final credit = TextEditingController();
  final note = TextEditingController();

  int get debitCents => parseCents(debit.text) ?? 0;
  int get creditCents => parseCents(credit.text) ?? 0;
  bool get isBlank => account == null && debitCents == 0 && creditCents == 0;

  void dispose() {
    debit.dispose();
    credit.dispose();
    note.dispose();
  }
}

/// Accounting → Journals → New manual journal (PRD 6.8 "Manual journal"):
/// header (date, description, reason), a lines grid, and a balance bar stuck
/// to the bottom that is green only when debits equal credits. Post stays
/// disabled until it balances; above the approval threshold the button reads
/// "Submit for approval" — the server decides, this only says so up front.
class JournalEditorPage extends ConsumerStatefulWidget {
  const JournalEditorPage({super.key});

  @override
  ConsumerState<JournalEditorPage> createState() => _JournalEditorPageState();
}

class _JournalEditorPageState extends ConsumerState<JournalEditorPage> {
  DateTime _date = DateTime.now();
  final _memo = TextEditingController();
  final _reason = TextEditingController();
  final _lines = <_LineDraft>[_LineDraft(), _LineDraft()];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _memo.dispose();
    _reason.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  int get _debit => _lines.fold(0, (s, l) => s + l.debitCents);
  int get _credit => _lines.fold(0, (s, l) => s + l.creditCents);

  String? _problem() {
    final used = _lines.where((l) => !l.isBlank).toList();
    if (_memo.text.trim().isEmpty) return 'Add a short description.';
    if (_reason.text.trim().length < 3) return 'Give a reason.';
    if (used.length < 2) return 'A journal needs at least two lines.';
    for (var i = 0; i < used.length; i++) {
      final l = used[i];
      if (l.account == null) return 'Line ${i + 1} has no account.';
      if ((l.debitCents > 0) == (l.creditCents > 0)) {
        return 'Line ${i + 1} needs a debit or a credit, not both.';
      }
    }
    if (_debit != _credit) return 'Debits and credits must be equal.';
    return null;
  }

  Future<void> _submit() async {
    final p = _problem();
    if (p != null) {
      setState(() => _error = p);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final j = await ref
          .read(accountingRepositoryProvider)
          .createJournal(
            date: AccountingRepository.dateKey(_date),
            memo: _memo.text.trim(),
            reason: _reason.text.trim(),
            lines: [
              for (final l in _lines.where((l) => !l.isBlank))
                {
                  'accountCode': l.account!.code,
                  'debitCents': l.debitCents,
                  'creditCents': l.creditCents,
                  if (l.note.text.trim().isNotEmpty) 'note': l.note.text.trim(),
                },
            ],
          );
      invalidateLedger(ref);
      if (!mounted) return;
      showAccountingMessage(
        context,
        j.isPending ? '${j.number} saved and sent for approval.' : '${j.number} posted.',
      );
      context.go('/accounting/journals');
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(ledgerAccountsProvider);
    final settings = ref.watch(accountingSettingsProvider).valueOrNull;
    final threshold = settings?.limits.journalApprovalThresholdCents;
    final needsApproval = threshold != null && _debit > threshold;
    final balanced = _debit == _credit && _debit > 0;
    return AccountingPage(
      title: 'New manual journal',
      subtitle: threshold == null
          ? null
          : 'Journals over ₵${formatCents(threshold)} need a second person to approve them.',
      actions: [
        IconButton(
          tooltip: 'Close',
          onPressed: () => context.go('/accounting/journals'),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
      bottom: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          decoration: BoxDecoration(
            color: balanced ? AppColors.sage50 : const Color(0xFFF8E3E3),
            border: const Border(top: BorderSide(color: AppColors.cream200)),
          ),
          child: Row(
            children: [
              Icon(
                balanced ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: balanced ? AppColors.sage600 : AppColors.danger,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  balanced
                      ? 'Balanced: ₵${formatCents(_debit)}'
                      : 'Debits ₵${formatCents(_debit)} · Credits ₵${formatCents(_credit)} · '
                            'Difference ₵${formatCents((_debit - _credit).abs())}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton(
                onPressed: _busy || !balanced ? null : _submit,
                child: Text(
                  _busy
                      ? 'Saving…'
                      : needsApproval
                      ? 'Submit for approval'
                      : 'Post',
                ),
              ),
            ],
          ),
        ),
      ),
      child: AsyncValueView<List<LedgerAccount>>(
        value: accounts,
        onRetry: () => ref.invalidate(ledgerAccountsProvider),
        data: (list) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text('Date', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(width: 12),
                      // Flexible: the label's width varies with the date
                      // ("3 Nov" vs "12 Nov"), and at 360 px a wide one
                      // overflowed the row by a couple of pixels.
                      Flexible(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.event_rounded, size: 18),
                          label: Text(
                            Formatters.date(_date),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                          onPressed: () async {
                            final d = await showDatePicker(
                              context: context,
                              initialDate: _date,
                              firstDate: DateTime(DateTime.now().year - 3),
                              lastDate: DateTime.now(),
                            );
                            if (d != null) setState(() => _date = d);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _memo,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Description (Required)'),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _reason,
                    decoration: const InputDecoration(
                      labelText: 'Reason (Required)',
                      hintText: 'Why is this entry needed?',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text('Lines', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            for (var i = 0; i < _lines.length; i++) _lineCard(i, list),
            TextButton.icon(
              onPressed: () => setState(() => _lines.add(_LineDraft())),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add a line'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _lineCard(int i, List<LedgerAccount> accounts) {
    final l = _lines[i];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Panel(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: () async {
                      final a = await pickAccount(context, accounts);
                      if (a != null) setState(() => l.account = a);
                    },
                    child: Text(
                      l.account?.label ?? 'Choose account',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (_lines.length > 2)
                  IconButton(
                    tooltip: 'Remove line',
                    onPressed: () => setState(() => _lines.removeAt(i).dispose()),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: l.debit,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(labelText: 'Debit', prefixText: '₵ '),
                    onChanged: (_) => setState(() {
                      if (l.debitCents > 0) l.credit.clear();
                    }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: l.credit,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(labelText: 'Credit', prefixText: '₵ '),
                    onChanged: (_) => setState(() {
                      if (l.creditCents > 0) l.debit.clear();
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: l.note,
              decoration: const InputDecoration(labelText: 'Note (optional)', isDense: true),
            ),
          ],
        ),
      ),
    );
  }
}
