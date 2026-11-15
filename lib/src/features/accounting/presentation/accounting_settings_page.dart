import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../../../models/category.dart';
import '../../../models/finance.dart';
import '../../categories/data/categories_repository.dart';
import '../../finance/data/finance_repository.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

const _methods = {
  'CASH': 'Cash',
  'MOBILE_MONEY': 'Mobile money',
  'CARD': 'Card',
  'OTHER': 'Anything else',
};

/// Accounting → Periods & settings: month-end (close / lock / reopen), the
/// finance limits, and where each kind of money is posted.
class AccountingSettingsPage extends ConsumerWidget {
  const AccountingSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage = ref.watch(permissionsProvider).can('accounting.manage');
    return DefaultTabController(
      length: 3,
      child: AccountingPage(
        title: 'Periods & settings',
        subtitle: canManage ? null : 'Only a Finance Manager (accounting.manage) can change these.',
        child: Column(
          children: [
            const TabBar(
              labelColor: AppColors.brand700,
              indicatorColor: AppColors.brand500,
              unselectedLabelColor: AppColors.charcoal500,
              tabs: [
                Tab(text: 'Periods'),
                Tab(text: 'Limits'),
                Tab(text: 'Posting'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _PeriodsTab(canManage: canManage),
                  _LimitsTab(canManage: canManage),
                  _PostingTab(canManage: canManage),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Periods ──

class _PeriodsTab extends ConsumerWidget {
  const _PeriodsTab({required this.canManage});
  final bool canManage;

  Future<void> _do(BuildContext context, WidgetRef ref, LedgerPeriod p, String action) async {
    String? reason;
    if (action == 'reopen') {
      reason = await askForText(
        context,
        title: 'Reopen ${periodName(p.period)}',
        label: 'Why is it being reopened?',
        confirm: 'Reopen',
        help:
            'Reopening lets entries be posted into this month again. It is recorded in the audit log.',
      );
      if (reason == null) return;
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${action == 'close' ? 'Close' : 'Lock'} ${periodName(p.period)}?'),
          content: Text(
            action == 'close'
                ? 'After closing, automatic postings for this month go into the current month instead, and only a Finance Manager can post adjustments into it.'
                : 'A locked month accepts no postings at all until it is reopened.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action == 'close' ? 'Close month' : 'Lock month'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await ref.read(accountingRepositoryProvider).periodAction(p.period, action, reason: reason);
      invalidateLedger(ref);
    } catch (e) {
      if (context.mounted) showAccountingError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = periodLabelKey(DateTime.now());
    return AsyncValueView<List<LedgerPeriod>>(
      value: ref.watch(ledgerPeriodsProvider),
      onRetry: () => ref.invalidate(ledgerPeriodsProvider),
      data: (list) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        itemCount: list.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final p = list[i];
          final ended = p.period.compareTo(current) < 0;
          final tone = switch (p.status) {
            'LOCKED' => StatusTone.danger,
            'CLOSED' => StatusTone.warning,
            _ => StatusTone.success,
          };
          final buttons = <Widget>[
            if (canManage && p.status == 'OPEN' && ended)
              OutlinedButton(
                onPressed: () => _do(context, ref, p, 'close'),
                child: const Text('Close'),
              ),
            if (canManage && p.status == 'CLOSED')
              OutlinedButton(
                onPressed: () => _do(context, ref, p, 'lock'),
                child: const Text('Lock'),
              ),
            if (canManage && p.status != 'OPEN')
              TextButton(
                onPressed: () => _do(context, ref, p, 'reopen'),
                child: const Text('Reopen'),
              ),
          ];
          return Panel(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(periodName(p.period), style: const TextStyle(fontWeight: FontWeight.w600)),
                    StatusChip(
                      p.status[0] + p.status.substring(1).toLowerCase(),
                      tone: tone,
                      icon: p.status == 'LOCKED' ? Icons.lock_rounded : null,
                    ),
                  ],
                ),
                if (p.pendingApprovals > 0)
                  Text(
                    '${p.pendingApprovals} waiting for approval',
                    style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                if (p.reopenReason != null)
                  Text(
                    'Reopened by ${p.reopenedByName}: ${p.reopenReason}',
                    style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                if (!ended && p.status == 'OPEN')
                  const Text(
                    'Current month',
                    style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                if (buttons.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: buttons),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

// ── Limits ──

class _LimitsTab extends ConsumerStatefulWidget {
  const _LimitsTab({required this.canManage});
  final bool canManage;

  @override
  ConsumerState<_LimitsTab> createState() => _LimitsTabState();
}

class _LimitsTabState extends ConsumerState<_LimitsTab> {
  TextEditingController? _threshold;
  TextEditingController? _tolerance;
  TextEditingController? _backdate;
  bool _saving = false;

  void _init(AccountingSettings s) {
    _threshold ??= TextEditingController(text: formatCents(s.limits.journalApprovalThresholdCents));
    _tolerance ??= TextEditingController(text: formatCents(s.limits.tillToleranceCents));
    _backdate ??= TextEditingController(text: '${s.limits.backdateDays}');
  }

  @override
  void dispose() {
    _threshold?.dispose();
    _tolerance?.dispose();
    _backdate?.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = parseCents(_threshold!.text);
    final tol = parseCents(_tolerance!.text);
    final b = int.tryParse(_backdate!.text.trim());
    if (t == null || tol == null || b == null || b < 0 || b > 366) {
      showAccountingMessage(
        context,
        'Check the amounts: whole cedis and pesewas, and 0 to 366 days.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(accountingRepositoryProvider).updateSettings({
        'limits': {
          'journalApprovalThresholdCents': t,
          'tillToleranceCents': tol,
          'backdateDays': b,
        },
      });
      invalidateLedger(ref);
      if (mounted) showAccountingMessage(context, 'Limits saved.');
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncValueView<AccountingSettings>(
      value: ref.watch(accountingSettingsProvider),
      onRetry: () => ref.invalidate(accountingSettingsProvider),
      data: (s) {
        _init(s);
        Widget field(TextEditingController c, String label, String help, {bool money = true}) =>
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: TextField(
                controller: c,
                enabled: widget.canManage,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: label,
                  helperText: help,
                  helperMaxLines: 3,
                  prefixText: money ? '₵ ' : null,
                ),
              ),
            );
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  field(
                    _threshold!,
                    'Journal approval threshold',
                    'Manual journals above this need a second person to approve them before they count.',
                  ),
                  field(
                    _tolerance!,
                    'Till difference tolerance',
                    'A till that is over or short by more than this waits for approval before it is posted.',
                  ),
                  field(
                    _backdate!,
                    'Back-dating window (days)',
                    'How far back a manual journal may be dated. A Finance Manager can go further.',
                    money: false,
                  ),
                  if (widget.canManage)
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: Text(_saving ? 'Saving…' : 'Save limits'),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Books started ${niceDate(s.startDate ?? '')}.',
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        );
      },
    );
  }
}

// ── Posting rules ──

class _PostingTab extends ConsumerWidget {
  const _PostingTab({required this.canManage});
  final bool canManage;

  Future<void> _set(
    BuildContext context,
    WidgetRef ref,
    String mapKey,
    Map<String, String> current,
    String key,
    String? code, {
    bool replaceWhole = false,
  }) async {
    final next = Map<String, String>.from(current);
    if (code == null) {
      next.remove(key);
    } else {
      next[key] = code;
    }
    try {
      await ref.read(accountingRepositoryProvider).updateSettings({
        mapKey: replaceWhole ? next : {key: code ?? ''},
      });
      ref.invalidate(accountingSettingsProvider);
    } catch (e) {
      if (context.mounted) showAccountingError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(accountingSettingsProvider);
    final accounts = ref.watch(ledgerAccountsProvider).valueOrNull ?? const <LedgerAccount>[];
    final finCats = ref.watch(financeCategoriesProvider).valueOrNull ?? const <FinanceCategory>[];
    final posCats = ref.watch(categoriesListProvider).valueOrNull ?? const <Category>[];
    String nameOf(String? code) {
      if (code == null || code.isEmpty) return 'Automatic';
      return accounts.where((a) => a.code == code).firstOrNull?.label ?? code;
    }

    Widget picker(
      String label,
      String? code,
      Future<void> Function(String?) onPick, {
      Set<String>? types,
      bool allowAutomatic = false,
    }) {
      return ListTile(
        dense: true,
        title: Text(label),
        subtitle: Text(nameOf(code)),
        trailing: canManage ? const Icon(Icons.edit_outlined, size: 18) : null,
        onTap: !canManage
            ? null
            : () async {
                if (allowAutomatic && code != null && code.isNotEmpty) {
                  final reset = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(label),
                      content: const Text(
                        'Pick a different account, or go back to the automatic choice?',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Use automatic'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Pick account'),
                        ),
                      ],
                    ),
                  );
                  if (reset == true) return onPick(null);
                  if (reset == null) return;
                }
                if (!context.mounted) return;
                final a = await pickAccount(context, accounts, types: types, title: label);
                if (a != null) await onPick(a.code);
              },
      );
    }

    return AsyncValueView<AccountingSettings>(
      value: settings,
      onRetry: () => ref.invalidate(accountingSettingsProvider),
      data: (s) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          MealPostingCard(canManage: canManage),
          const _Heading(
            'Money received at the till',
            'Where each payment method lands. Mobile money and card normally go to a clearing account until the statement arrives.',
          ),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final m in _methods.entries)
                  picker(
                    m.value,
                    s.receiptAccounts[m.key],
                    (c) => _set(context, ref, 'receiptAccounts', s.receiptAccounts, m.key, c),
                    types: const {'ASSET', 'LIABILITY'},
                  ),
              ],
            ),
          ),
          const _Heading(
            'Money paid out for expenses',
            'Which account an expense is paid from, by its payment method.',
          ),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final m in _methods.entries)
                  picker(
                    m.value,
                    s.paymentAccounts[m.key],
                    (c) => _set(context, ref, 'paymentAccounts', s.paymentAccounts, m.key, c),
                    types: const {'ASSET', 'LIABILITY'},
                  ),
              ],
            ),
          ),
          const _Heading(
            'Expense and income categories',
            'Automatic matches each category to a sensible account (Rent → Rent, Food Purchases → Food cost). Override any of them here.',
          ),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                if (finCats.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No expense categories yet.'),
                  ),
                for (final c in finCats)
                  picker(
                    '${c.name} (${c.type.label})',
                    s.categoryAccounts[c.id],
                    (code) => _set(
                      context,
                      ref,
                      'categoryAccounts',
                      s.categoryAccounts,
                      c.id,
                      code,
                      replaceWhole: true,
                    ),
                    allowAutomatic: true,
                  ),
              ],
            ),
          ),
          const _Heading(
            'Menu categories → revenue',
            'Leave on Automatic to post all sales to Food sales. Point drinks at Beverage sales to split revenue.',
          ),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                if (posCats.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No menu categories yet.'),
                  ),
                for (final c in posCats)
                  picker(
                    c.name,
                    s.revenueAccounts[c.id],
                    (code) => _set(
                      context,
                      ref,
                      'revenueAccounts',
                      s.revenueAccounts,
                      c.id,
                      code,
                      replaceWhole: true,
                    ),
                    types: const {'REVENUE'},
                    allowAutomatic: true,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Changes apply to entries posted from now on. Past journals are never rewritten.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.help);
  final String title;
  final String help;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 2),
          Text(help, style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        ],
      ),
    );
  }
}

/// Meal programmes in the books. Shown only to a store that has meal
/// programmes. Off until a Finance Manager switches it on, and it cannot be
/// switched off again.
class MealPostingCard extends ConsumerStatefulWidget {
  const MealPostingCard({super.key, required this.canManage});
  final bool canManage;
  @override
  ConsumerState<MealPostingCard> createState() => _MealPostingCardState();
}

class _MealPostingCardState extends ConsumerState<MealPostingCard> {
  bool _busy = false;

  Future<void> _enable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Post meal programmes to the books?'),
        content: const Text(
          'Every child\'s balance as it stands now is brought in as an opening entry. '
          'From then on, payments, meals served, refunds and company billing post by themselves.\n\n'
          'No tax is posted on programme meals.\n\n'
          'Do this when nobody is serving or recording a payment. It cannot be switched off afterwards.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Switch on')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await ref.read(accountingRepositoryProvider).enableMealPosting();
      ref.invalidate(mealPostingStatusProvider);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(mealPostingStatusProvider).valueOrNull;
    if (st == null || st['available'] != true) return const SizedBox.shrink();
    final on = st['enabled'] == true;
    final accounts = st['accounts'] is Map ? st['accounts'] as Map : const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Heading(
          'Meal programmes',
          'School and company meals in the books: money paid ahead, money owed, meal income and refunds.',
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      on ? 'Meal programmes post to the books' : 'Meal programmes are not in the books yet',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  StatusChip(on ? 'On' : 'Off', tone: on ? StatusTone.success : StatusTone.neutral),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Meal income ${accounts['income'] ?? ''} · money paid ahead ${accounts['deposits'] ?? ''} · '
                'money owed ${accounts['receivables'] ?? ''} · refunds to pay ${accounts['refundsPayable'] ?? ''}',
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
              ),
              if (!on && widget.canManage)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: FilledButton(
                    key: const Key('acct-meal-enable'),
                    onPressed: _busy ? null : _enable,
                    child: Text(_busy ? 'Bringing balances in…' : 'Post meal programmes to the books'),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}
