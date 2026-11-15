import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_company.dart';
import '../data/meal_payments.dart' show kPayMethods;
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_payments_page.dart' show ReasonDialog;
import 'meal_programmes_page.dart';

/// Meal programmes, step 6 in the app: the menu staff order from, their private
/// ordering links, the day's orders, and the company's account.

const _h = TextStyle(fontSize: 16, fontWeight: FontWeight.w700);
const _muted = TextStyle(fontSize: 13, color: AppColors.charcoal500);

String mpCutoffText(MpProgramme p) {
  final time = p.cutoffTime ?? 'the start of the day';
  return switch (p.cutoffDaysBefore) {
    0 => 'Orders close at $time on the day',
    1 => 'Orders close at $time the day before',
    final n => 'Orders close at $time, $n days before',
  };
}

/// On the programme page, for a programme counted by order.
class ProgrammeOrdersCard extends ConsumerWidget {
  const ProgrammeOrdersCard({super.key, required this.programme, required this.canManage});
  final MpProgramme programme;
  final bool canManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = programme;
    final today = mpIsoDate(DateTime.now());
    final orders = p.isLive ? ref.watch(dayOrdersProvider((programmeId: p.id, date: today))) : null;
    final canFinance = ref.watch(permissionsProvider).can('meal_programmes.finance');
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Menu and orders', style: _h)),
              if (canManage)
                TextButton.icon(
                  key: const Key('mp-edit-menu'),
                  onPressed: () async {
                    final saved = await showDialog<bool>(context: context, builder: (_) => _MenuDialog(programme: p));
                    if (saved == true) ref.invalidate(mpProgrammeProvider(p.id));
                  },
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (p.activeDishes.isEmpty)
            const Text('No dishes on the menu yet. Add them so staff can order.', style: _muted)
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final d in p.activeDishes) Chip(label: Text(d.name), visualDensity: VisualDensity.compact)],
            ),
          const SizedBox(height: 8),
          Text(mpCutoffText(p), style: _muted),
          if (p.chargeTrigger == 'GUARANTEED_MINIMUM')
            Text('Agreed minimum: ${p.guaranteedMinimum} meals a day', style: _muted),
          if (orders != null) ...[
            const Divider(height: 24),
            const Text("Today's orders", style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            orders.when(
              loading: () => const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
              error: (e, _) => Text(mpErrorText(e), style: _muted),
              data: (d) => _TodayOrders(day: d),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (canManage && p.isLive)
                OutlinedButton.icon(
                  key: const Key('mp-order-links'),
                  onPressed: () => showDialog<void>(context: context, builder: (_) => _OrderLinksDialog(programme: p)),
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: const Text('Ordering links'),
                ),
              if (canFinance && !p.guardianPays)
                OutlinedButton.icon(
                  key: const Key('mp-company-account'),
                  onPressed: () => context.go('/meal-programmes/${p.id}/account'),
                  icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
                  label: const Text('Statements and payments'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TodayOrders extends StatelessWidget {
  const _TodayOrders({required this.day});
  final DayOrders day;

  @override
  Widget build(BuildContext context) {
    if (!day.servesToday) return const Text('No meals are served today.', style: _muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(day.closed ? 'Ordering has closed.' : 'Orders can still change.', style: _muted),
        for (final s in day.slots) ...[
          const SizedBox(height: 6),
          Text('${s.name}: ${s.ordered} ordered, ${s.notOrdered} not yet, ${s.collected} collected',
              style: const TextStyle(fontWeight: FontWeight.w500)),
          for (final t in s.totals)
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 2),
              child: Row(
                children: [
                  Expanded(child: Text(t.dishName, overflow: TextOverflow.ellipsis)),
                  Text('× ${t.count}', style: const TextStyle(fontWeight: FontWeight.w700)),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _MenuDialog extends ConsumerStatefulWidget {
  const _MenuDialog({required this.programme});
  final MpProgramme programme;
  @override
  ConsumerState<_MenuDialog> createState() => _MenuDialogState();
}

class _MenuDialogState extends ConsumerState<_MenuDialog> {
  late final List<({String? id, String name})> _dishes =
      widget.programme.activeDishes.map((d) => (id: d.id as String?, name: d.name)).toList();
  final _new = TextEditingController();
  late final _minimum = TextEditingController(text: '${widget.programme.guaranteedMinimum}');
  late int _daysBefore = widget.programme.cutoffDaysBefore;
  bool _saving = false;

  @override
  void dispose() {
    _new.dispose();
    _minimum.dispose();
    super.dispose();
  }

  void _add() {
    final name = _new.text.trim();
    if (name.isEmpty || _dishes.any((d) => d.name.toLowerCase() == name.toLowerCase())) return;
    setState(() {
      _dishes.add((id: null, name: name));
      _new.clear();
    });
  }

  Future<void> _save() async {
    _add();
    setState(() => _saving = true);
    try {
      await ref.read(mealProgrammesRepositoryProvider).updateProgramme(widget.programme.id, {
        'dishes': [for (final d in _dishes) {if (d.id != null) 'id': d.id, 'name': d.name}],
        'cutoffDaysBefore': _daysBefore,
        'guaranteedMinimum': int.tryParse(_minimum.text.trim()) ?? 0,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        mpShowError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Menu and ordering'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Dishes staff can choose from', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final d in _dishes)
                    InputChip(label: Text(d.name), onDeleted: () => setState(() => _dishes.remove(d))),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('mp-dish-name'),
                      controller: _new,
                      decoration: const InputDecoration(labelText: 'Add a dish', hintText: 'For example, Jollof and chicken'),
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                  IconButton(key: const Key('mp-dish-add'), onPressed: _add, icon: const Icon(Icons.add_circle_outline_rounded)),
                ],
              ),
              const SizedBox(height: 4),
              const Text('A dish you remove stays on orders already placed.', style: _muted),
              const SizedBox(height: 16),
              DropdownButtonFormField<int>(
                isExpanded: true,
                initialValue: _daysBefore.clamp(0, 3),
                decoration: const InputDecoration(labelText: 'Orders close'),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('On the day of the meal')),
                  DropdownMenuItem(value: 1, child: Text('The day before')),
                  DropdownMenuItem(value: 2, child: Text('Two days before')),
                  DropdownMenuItem(value: 3, child: Text('Three days before')),
                ],
                onChanged: (v) => setState(() => _daysBefore = v ?? 0),
              ),
              const SizedBox(height: 4),
              Text('The time is set under Meals and rules (now ${widget.programme.cutoffTime ?? 'not set'}).', style: _muted),
              if (widget.programme.chargeTrigger == 'GUARANTEED_MINIMUM') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _minimum,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Agreed minimum meals a day'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('mp-menu-save'), onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _OrderLinksDialog extends ConsumerWidget {
  const _OrderLinksDialog({required this.programme});
  final MpProgramme programme;

  void _copy(BuildContext context, String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$what copied')));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final links = ref.watch(orderLinksProvider(programme.id));
    return AlertDialog(
      title: const Text('Ordering links'),
      content: SizedBox(
        width: 480,
        height: 420,
        child: links.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text(mpErrorText(e))),
          data: (list) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Each person has their own private link. Send each link only to the person it belongs to: '
                'whoever opens it orders as that person.',
                style: _muted,
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('mp-links-copy-all'),
                  onPressed: list.isEmpty
                      ? null
                      : () => _copy(context, list.map((l) => '${l.name}\t${l.group}\t${l.url}').join('\n'), 'All ${list.length} links'),
                  icon: const Icon(Icons.copy_all_rounded, size: 18),
                  label: const Text('Copy all (name, department, link)'),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('Nobody is on this programme yet.'))
                    : ListView.separated(
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) => ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(list[i].name, overflow: TextOverflow.ellipsis),
                          subtitle: Text(list[i].group, overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                            tooltip: 'Copy link',
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            onPressed: () => _copy(context, list[i].url, "${list[i].name}'s link"),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

// ── The company's account ───────────────────────────────────────────────────

class CompanyAccountPage extends ConsumerWidget {
  const CompanyAccountPage({super.key, required this.programmeId});
  final String programmeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    final canApprove = perms.can('meal_programmes.approve');
    final account = ref.watch(companyAccountProvider(programmeId));
    void reload() => ref.invalidate(companyAccountProvider(programmeId));
    final repo = ref.read(mealCompanyRepositoryProvider);

    Future<void> run(Future<void> Function() action) async {
      try {
        await action();
        reload();
      } catch (e) {
        if (context.mounted) mpShowError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to the programme',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/meal-programmes/$programmeId'),
        ),
        title: Text(account.valueOrNull?.institutionName ?? 'Statements and payments'),
      ),
      body: SafeArea(
        child: !perms.can('meal_programmes.finance')
            ? const EmptyState(icon: Icons.lock_outline_rounded, title: 'You do not have access to meal payments')
            : AsyncValueView<CompanyAccount>(
                value: account,
                onRetry: reload,
                data: (a) => Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        _Summary(account: a),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              key: const Key('co-new-statement'),
                              onPressed: () async {
                                final done = await showDialog<bool>(context: context, builder: (_) => _StatementDialog(programmeId: programmeId));
                                if (done == true) reload();
                              },
                              icon: const Icon(Icons.description_outlined, size: 18),
                              label: const Text('New statement'),
                            ),
                            OutlinedButton.icon(
                              key: const Key('co-record-payment'),
                              onPressed: () async {
                                final done = await showDialog<bool>(context: context, builder: (_) => _PaymentDialog(programmeId: programmeId));
                                if (done == true) reload();
                              },
                              icon: const Icon(Icons.payments_outlined, size: 18),
                              label: const Text('Record a payment'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        const Text('Statements', style: _h),
                        const SizedBox(height: 6),
                        if (a.statements.isEmpty) const Text('No statement has been issued yet.', style: _muted),
                        for (final s in a.statements)
                          _StatementTile(
                            s: s,
                            canApprove: canApprove,
                            onOpen: () => showDialog<void>(context: context, builder: (_) => _StatementLinesDialog(statementId: s.id)),
                            onDispute: () async {
                              final r = await showDialog<({int cents, String text})>(
                                context: context,
                                builder: (_) => _AmountReasonDialog(title: 'Question ${s.number}', amountLabel: 'Amount in question', reasonLabel: 'What is being questioned', maxCents: s.totalCents),
                              );
                              if (r != null) await run(() => repo.raiseDispute(s.id, r.cents, r.text));
                            },
                            onCredit: () async {
                              final r = await showDialog<({int cents, String text})>(
                                context: context,
                                builder: (_) => _AmountReasonDialog(title: 'Credit note on ${s.number}', amountLabel: 'Amount to credit', reasonLabel: 'What the credit is for', maxCents: s.totalCents - s.creditedCents),
                              );
                              if (r != null) await run(() => repo.addCredit(s.id, r.cents, r.text));
                            },
                            onVoid: () async {
                              final why = await ReasonDialog.ask(context,
                                  title: 'Withdraw ${s.number}?',
                                  confirmLabel: 'Withdraw',
                                  body: 'Its days can then be put on a new statement. Payments already received stay on the account.');
                              if (why != null) await run(() => repo.voidStatement(s.id, why));
                            },
                          ),
                        if (a.disputes.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          const Text('Questions from the company', style: _h),
                          const SizedBox(height: 6),
                          for (final d in a.disputes)
                            AppCard(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(child: Text('${d.statementNumber} · ${mpMoney(d.amountCents)}', style: const TextStyle(fontWeight: FontWeight.w600))),
                                      StatusChip(
                                        switch (d.status) { 'CREDITED' => 'Credited', 'REJECTED' => 'Charge stands', _ => 'Open' },
                                        tone: d.open ? StatusTone.warning : StatusTone.neutral,
                                      ),
                                    ],
                                  ),
                                  Text(d.note),
                                  if (d.resolution != null) Text(d.resolution!, style: _muted),
                                  if (d.open && canApprove)
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        TextButton(
                                          onPressed: () => run(() => repo.addCredit(d.statementId, d.amountCents, 'Agreed: ${d.note}', disputeId: d.id)),
                                          child: const Text('Credit it'),
                                        ),
                                        TextButton(
                                          onPressed: () async {
                                            final why = await ReasonDialog.ask(context, title: 'Keep the charge?', confirmLabel: 'Charge stands');
                                            if (why != null) await run(() => repo.rejectDispute(d.id, why));
                                          },
                                          child: const Text('Charge stands'),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                        ],
                        const SizedBox(height: 16),
                        const Text('Payments received', style: _h),
                        const SizedBox(height: 6),
                        if (a.payments.isEmpty) const Text('No payment has been recorded yet.', style: _muted),
                        for (final p in a.payments)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              '${mpMoney(p.amountCents)} · ${kPayMethods[p.method] ?? p.method}',
                              style: TextStyle(decoration: p.reversed ? TextDecoration.lineThrough : null),
                            ),
                            subtitle: Text(
                              [p.receivedDate, if (p.reference.isNotEmpty) p.reference, if (p.reversed) 'Reversed: ${p.reversalReason ?? ''}'].join(' · '),
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: !p.reversed && canApprove
                                ? TextButton(
                                    onPressed: () async {
                                      final why = await ReasonDialog.ask(context, title: 'Reverse this payment?', confirmLabel: 'Reverse', body: 'Use this when it was entered wrongly or it bounced.');
                                      if (why != null) await run(() => repo.reversePayment(p.id, why));
                                    },
                                    child: const Text('Reverse'),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.account});
  final CompanyAccount account;

  @override
  Widget build(BuildContext context) {
    final a = account;
    Widget tile(String label, int cents, {Color? color}) => SizedBox(
          width: 150,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: _muted),
              Text(mpMoney(cents), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: color)),
            ],
          ),
        );
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(a.programmeName, style: _h),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 12,
            children: [
              tile('Billed', a.billedCents),
              tile('Credit notes', a.creditedCents),
              tile('Received', a.receivedCents),
              tile('Still owed', a.outstandingCents, color: a.outstandingCents > 0 ? AppColors.danger : null),
              if (a.onAccountCents > 0) tile('Paid ahead', a.onAccountCents),
            ],
          ),
          if (a.outstandingCents > 0) ...[
            const Divider(height: 24),
            const Text('How old the unpaid amount is', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                tile('Up to 30 days', a.agedCurrent),
                tile('31 to 60 days', a.aged31to60),
                tile('61 to 90 days', a.aged61to90),
                tile('Over 90 days', a.agedOver90, color: a.agedOver90 > 0 ? AppColors.danger : null),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StatementTile extends StatelessWidget {
  const _StatementTile({required this.s, required this.canApprove, required this.onOpen, required this.onDispute, required this.onCredit, required this.onVoid});
  final CompanyStatement s;
  final bool canApprove;
  final VoidCallback onOpen;
  final VoidCallback onDispute;
  final VoidCallback onCredit;
  final VoidCallback onVoid;

  @override
  Widget build(BuildContext context) {
    final paid = !s.isVoid && s.outstandingCents == 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${s.number} · ${s.from} to ${s.to}',
                      style: TextStyle(fontWeight: FontWeight.w600, decoration: s.isVoid ? TextDecoration.lineThrough : null)),
                ),
                StatusChip(
                  s.isVoid ? 'Withdrawn' : (paid ? 'Paid' : 'Owed'),
                  tone: s.isVoid ? StatusTone.neutral : (paid ? StatusTone.success : StatusTone.warning),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              s.isVoid
                  ? 'Withdrawn: ${s.voidReason ?? ''}'
                  : '${s.mealCount} meals · ${mpMoney(s.totalCents)}'
                      '${s.creditedCents > 0 ? ' · credited ${mpMoney(s.creditedCents)}' : ''}'
                      ' · owed ${mpMoney(s.outstandingCents)}',
              style: _muted,
            ),
            Wrap(
              spacing: 4,
              children: [
                TextButton(onPressed: onOpen, child: const Text('View lines')),
                if (!s.isVoid) TextButton(onPressed: onDispute, child: const Text('Company questions it')),
                if (!s.isVoid && canApprove) TextButton(onPressed: onCredit, child: const Text('Credit note')),
                if (!s.isVoid && canApprove) TextButton(onPressed: onVoid, child: const Text('Withdraw')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Lines extends StatelessWidget {
  const _Lines({required this.lines});
  final List<ChargeLine> lines;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      itemCount: lines.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final l = lines[i];
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(l.quantity > 1 ? '${l.memberName} × ${l.quantity}' : l.memberName, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [l.date, l.slotName, if (l.dishName.isNotEmpty) l.dishName, if (l.kind != 'COLLECTED') l.kindLabel].join(' · '),
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Text(mpMoney(l.amountCents)),
        );
      },
    );
  }
}

class _StatementLinesDialog extends ConsumerWidget {
  const _StatementLinesDialog({required this.statementId});
  final String statementId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AlertDialog(
      title: const Text('Statement lines'),
      content: SizedBox(
        width: 520,
        height: 440,
        child: FutureBuilder<CompanyStatement>(
          future: ref.read(mealCompanyRepositoryProvider).statement(statementId),
          builder: (_, snap) {
            if (snap.hasError) return Center(child: Text(mpErrorText(snap.error!)));
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            return _Lines(lines: snap.data!.lines);
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

class _StatementDialog extends ConsumerStatefulWidget {
  const _StatementDialog({required this.programmeId});
  final String programmeId;
  @override
  ConsumerState<_StatementDialog> createState() => _StatementDialogState();
}

class _StatementDialogState extends ConsumerState<_StatementDialog> {
  late DateTime _to = DateTime.now().subtract(const Duration(days: 1));
  late DateTime _from = DateTime(_to.year, _to.month, 1);
  ChargePreview? _preview;
  bool _busy = false;

  Future<void> _pick(bool from) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: from ? _from : _to,
      firstDate: DateTime.now().subtract(const Duration(days: 730)),
      lastDate: DateTime.now().subtract(const Duration(days: 1)),
    );
    if (picked == null) return;
    setState(() {
      if (from) {
        _from = picked;
      } else {
        _to = picked;
      }
      _preview = null;
    });
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final p = await ref.read(mealCompanyRepositoryProvider).charges(widget.programmeId, mpIsoDate(_from), mpIsoDate(_to));
      if (mounted) setState(() => _preview = p);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issue() async {
    setState(() => _busy = true);
    try {
      await ref.read(mealCompanyRepositoryProvider).issueStatement(widget.programmeId, mpIsoDate(_from), mpIsoDate(_to));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        mpShowError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    return AlertDialog(
      title: const Text('New statement'),
      content: SizedBox(
        width: 520,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(onPressed: () => _pick(true), child: Text('From ${mpIsoDate(_from)}')),
                OutlinedButton(onPressed: () => _pick(false), child: Text('To ${mpIsoDate(_to)}')),
                FilledButton.tonal(key: const Key('co-preview'), onPressed: _busy ? null : _load, child: const Text('Work it out')),
              ],
            ),
            const SizedBox(height: 8),
            if (_busy) const LinearProgressIndicator(),
            if (p != null) ...[
              Text('${p.ordered} ordered · ${p.collected} collected · ${p.mealCount} to bill', style: _muted),
              Text('Total ${mpMoney(p.totalCents)}', style: _h),
              const SizedBox(height: 4),
              Expanded(child: p.lines.isEmpty ? const Center(child: Text('Nothing to bill in that period.')) : _Lines(lines: p.lines)),
            ] else
              const Expanded(
                child: Center(
                  child: Text('Choose the period, then work it out.\nA day can only ever be on one statement.', textAlign: TextAlign.center, style: _muted),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('co-issue'),
          onPressed: _busy || p == null || p.lines.isEmpty ? null : _issue,
          child: const Text('Issue statement'),
        ),
      ],
    );
  }
}

class _PaymentDialog extends ConsumerStatefulWidget {
  const _PaymentDialog({required this.programmeId});
  final String programmeId;
  @override
  ConsumerState<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends ConsumerState<_PaymentDialog> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  String _method = 'BANK_TRANSFER';
  DateTime _date = DateTime.now();
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cents = mpParseMoney(_amount.text);
    if (cents == null || cents <= 0) {
      mpShowError(context, 'Enter the amount received');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(mealCompanyRepositoryProvider).recordPayment(widget.programmeId, {
        'amountCents': cents,
        'method': _method,
        'reference': _reference.text.trim(),
        'receivedDate': mpIsoDate(_date),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        mpShowError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Record a payment'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Enter it from the bank or MoMo statement, not from a message.', style: _muted),
              const SizedBox(height: 8),
              TextField(
                key: const Key('co-pay-amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount received (GH₵)'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _method,
                decoration: const InputDecoration(labelText: 'How it was paid'),
                items: [for (final e in kPayMethods.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => setState(() => _method = v ?? _method),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('co-pay-reference'),
                controller: _reference,
                decoration: const InputDecoration(labelText: 'Transaction reference'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () async {
                  final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime.now().subtract(const Duration(days: 730)), lastDate: DateTime.now());
                  if (d != null) setState(() => _date = d);
                },
                child: Text('Received on ${mpIsoDate(_date)}'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('co-pay-save'), onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

/// An amount and a reason. Owns its controllers, so they go with the dialog.
class _AmountReasonDialog extends StatefulWidget {
  const _AmountReasonDialog({required this.title, required this.amountLabel, required this.reasonLabel, required this.maxCents});
  final String title;
  final String amountLabel;
  final String reasonLabel;
  final int maxCents;
  @override
  State<_AmountReasonDialog> createState() => _AmountReasonDialogState();
}

class _AmountReasonDialogState extends State<_AmountReasonDialog> {
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _ok() {
    final cents = mpParseMoney(_amount.text);
    final text = _reason.text.trim();
    if (cents == null || cents <= 0 || cents > widget.maxCents) {
      setState(() => _error = 'Enter an amount up to ${mpMoney(widget.maxCents)}');
    } else if (text.isEmpty) {
      setState(() => _error = 'Say why');
    } else {
      Navigator.pop(context, (cents: cents, text: text));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: '${widget.amountLabel} (GH₵)'),
            ),
            const SizedBox(height: 8),
            TextField(controller: _reason, maxLines: 2, decoration: InputDecoration(labelText: widget.reasonLabel)),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: AppColors.danger))),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _ok, child: const Text('Save')),
      ],
    );
  }
}
