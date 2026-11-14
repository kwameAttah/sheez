import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_payments.dart';
import '../data/meal_programmes_models.dart';
import 'meal_programmes_page.dart';

/// Meal payments: slips waiting to be checked, the receipts that have been
/// verified, and credit moved or refunded.
class MealPaymentsPage extends ConsumerStatefulWidget {
  const MealPaymentsPage({super.key});

  @override
  ConsumerState<MealPaymentsPage> createState() => _MealPaymentsPageState();
}

enum _Tab { claims, receipts, adjustments }

class _MealPaymentsPageState extends ConsumerState<MealPaymentsPage> {
  _Tab _tab = _Tab.claims;
  bool _openClaims = true;

  void _refreshAll() {
    ref.invalidate(payClaimsProvider);
    ref.invalidate(payReceiptsProvider);
    ref.invalidate(payAdjustmentsProvider);
  }

  Future<void> _verify({PayClaim? claim}) async {
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VerifyPaymentDialog(claimId: claim?.id),
    );
    if (done == true) _refreshAll();
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    if (!perms.can('meal_programmes.finance')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to meal payments',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final canApprove = perms.can('meal_programmes.approve');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Meal payments'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('pay-record'),
              onPressed: _verify,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Record a payment'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SegmentedButton<_Tab>(
                      segments: const [
                        ButtonSegment(value: _Tab.claims, label: Text('Slips to check')),
                        ButtonSegment(value: _Tab.receipts, label: Text('Receipts')),
                        ButtonSegment(value: _Tab.adjustments, label: Text('Refunds and transfers')),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (s) => setState(() => _tab = s.first),
                    ),
                  ),
                ),
                Expanded(
                  child: switch (_tab) {
                    _Tab.claims => _claims(),
                    _Tab.receipts => _ReceiptsList(canApprove: canApprove, onChanged: _refreshAll),
                    _Tab.adjustments => _AdjustmentsList(canApprove: canApprove, onChanged: _refreshAll),
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _claims() {
    final list = ref.watch(payClaimsProvider(_openClaims));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('Waiting'),
                selected: _openClaims,
                onSelected: (_) => setState(() => _openClaims = true),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('Decided'),
                selected: !_openClaims,
                onSelected: (_) => setState(() => _openClaims = false),
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView<List<PayClaim>>(
            value: list,
            onRetry: () => ref.invalidate(payClaimsProvider(_openClaims)),
            isEmpty: (l) => l.isEmpty,
            empty: EmptyState(
              icon: Icons.receipt_long_outlined,
              title: _openClaims ? 'No slips waiting' : 'Nothing decided yet',
              message: _openClaims
                  ? 'A payment slip a parent sends on WhatsApp shows here to be checked.'
                  : null,
            ),
            data: (items) => ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (_, i) {
                final c = items[i];
                return AppCard(
                  key: Key('pay-claim-${c.id}'),
                  onTap: c.isOpen ? () => _verify(claim: c) : null,
                  child: Row(
                    children: [
                      Icon(c.hasAttachment ? Icons.image_outlined : Icons.chat_outlined, color: AppColors.charcoal500),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(c.from, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                            if (c.note.isNotEmpty)
                              Text(c.note, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                            Text(
                              [
                                if (c.receivedAt != null) DateFormat('d MMM, HH:mm').format(c.receivedAt!),
                                if (c.decidedBy != null) 'by ${c.decidedBy}',
                                if (c.reason != null && c.reason!.isNotEmpty) c.reason!,
                              ].join(' · '),
                              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      switch (c.status) {
                        'NEEDS_REVIEW' => const StatusChip('Needs matching', tone: StatusTone.warning),
                        'VERIFIED' => const StatusChip('Verified', tone: StatusTone.success),
                        'REJECTED' => const StatusChip('Rejected', tone: StatusTone.danger),
                        _ => const StatusChip('To check', tone: StatusTone.brand),
                      },
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Asks for a reason. Owns its controller, so it is disposed with the dialog
/// and never while the dialog is still on screen.
class ReasonDialog extends StatefulWidget {
  const ReasonDialog({super.key, required this.title, required this.confirmLabel, this.body, this.hint});
  final String title;
  final String confirmLabel;
  final String? body;
  final String? hint;

  static Future<String?> ask(BuildContext context, {required String title, required String confirmLabel, String? body, String? hint}) =>
      showDialog<String>(
        context: context,
        builder: (_) => ReasonDialog(title: title, confirmLabel: confirmLabel, body: body, hint: hint),
      );

  @override
  State<ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<ReasonDialog> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.body != null) ...[Text(widget.body!), const SizedBox(height: 12)],
          TextField(
            key: const Key('reason-field'),
            controller: _c,
            autofocus: true,
            decoration: InputDecoration(labelText: 'Why? (required)', hintText: widget.hint),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('reason-confirm'),
          onPressed: () {
            if (_c.text.trim().length >= 3) Navigator.pop(context, _c.text.trim());
          },
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _AllocRow {
  _AllocRow(this.ward, [String amount = '']) : amount = TextEditingController(text: amount);
  final PayWard ward;
  final TextEditingController amount;
}

/// Check a slip against the statement and split the money across children.
/// With no [claimId] it records a payment that came without a slip (cash).
class VerifyPaymentDialog extends ConsumerStatefulWidget {
  const VerifyPaymentDialog({super.key, this.claimId, this.today});
  final String? claimId;

  /// Test seam for "today".
  final DateTime? today;

  @override
  ConsumerState<VerifyPaymentDialog> createState() => _VerifyPaymentDialogState();
}

class _VerifyPaymentDialogState extends ConsumerState<VerifyPaymentDialog> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _payer = TextEditingController();
  final _search = TextEditingController();
  final List<_AllocRow> _rows = [];
  late DateTime _paidOn = widget.today ?? DateTime.now();
  late String _method = widget.claimId == null ? 'CASH' : 'MOBILE_MONEY';
  bool _seeded = false;
  bool _busy = false;
  String? _error;
  List<PayWard> _found = const [];

  @override
  void dispose() {
    for (final c in [_amount, _reference, _payer, _search, ..._rows.map((r) => r.amount)]) {
      c.dispose();
    }
    super.dispose();
  }

  int get _amountCents => mpParseMoney(_amount.text) ?? 0;
  int get _left => payUnallocated(_amountCents, _rows.map((r) => mpParseMoney(r.amount.text) ?? 0));

  void _seed(PayClaim claim) {
    if (_seeded) return;
    _seeded = true;
    for (final w in claim.wards) {
      _rows.add(_AllocRow(w));
    }
    _payer.text = claim.guardianName ?? claim.senderName ?? '';
  }

  Future<void> _find() async {
    final q = _search.text.trim();
    if (q.length < 2) return;
    try {
      final hits = await ref.read(mealPaymentsRepositoryProvider).searchMembers(q);
      if (mounted) setState(() => _found = hits.where((h) => !_rows.any((r) => r.ward.memberId == h.memberId)).toList());
    } catch (e) {
      if (mounted) setState(() => _error = mpErrorText(e));
    }
  }

  Future<void> _confirm() async {
    final allocations = [
      for (final r in _rows)
        if ((mpParseMoney(r.amount.text) ?? 0) > 0) {'memberId': r.ward.memberId, 'amountCents': mpParseMoney(r.amount.text)},
    ];
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(mealPaymentsRepositoryProvider).verify({
        if (widget.claimId != null) 'claimId': widget.claimId,
        'amountCents': _amountCents,
        'method': _method,
        if (_reference.text.trim().isNotEmpty) 'reference': _reference.text.trim(),
        'paidOn': mpIsoDate(_paidOn),
        if (_payer.text.trim().isNotEmpty) 'payerName': _payer.text.trim(),
        'allocations': allocations,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is ApiException ? e.message : 'Could not save. Please try again.';
        });
      }
    }
  }

  Future<void> _reject() async {
    final reason = await ReasonDialog.ask(
      context,
      title: 'Reject this slip?',
      confirmLabel: 'Reject',
      body: 'Nothing is recorded. The slip stays on file, marked rejected.',
      hint: 'Not on the MoMo statement',
    );
    if (reason == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(mealPaymentsRepositoryProvider).rejectClaim(widget.claimId!, reason);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final claim = widget.claimId == null ? null : ref.watch(payClaimProvider(widget.claimId!));
    final c = claim?.valueOrNull;
    if (c != null) _seed(c);
    final loading = claim != null && c == null && !claim.hasError;
    final needsRef = _method != 'CASH' && _method != 'OTHER';
    final ready = _amountCents > 0 &&
        _left == 0 &&
        _rows.any((r) => (mpParseMoney(r.amount.text) ?? 0) > 0) &&
        (!needsRef || _reference.text.trim().length >= 4);

    return Dialog(
      insetPadding: EdgeInsets.all(size.width < 600 ? 8 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 720, maxHeight: size.height * 0.92),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.claimId == null ? 'Record a payment' : 'Check this payment',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _busy ? null : () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: loading
                  ? const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (c != null) _ClaimHeader(claim: c),
                          const _Heading('1. What the statement shows'),
                          const Text(
                            'Enter these from the bank or MoMo statement, not from the picture.',
                            style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              SizedBox(
                                width: 160,
                                child: TextField(
                                  key: const Key('pay-amount'),
                                  controller: _amount,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  decoration: const InputDecoration(labelText: 'Amount received (GH₵)'),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              SizedBox(
                                width: 190,
                                child: DropdownButtonFormField<String>(
                                  initialValue: _method,
                                  // Without this the selected label sizes the field and
                                  // overflows its box.
                                  isExpanded: true,
                                  decoration: const InputDecoration(labelText: 'Paid by'),
                                  items: [
                                    for (final e in kPayMethods.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                                  ],
                                  onChanged: (v) => setState(() => _method = v ?? _method),
                                ),
                              ),
                              SizedBox(
                                width: 200,
                                child: TextField(
                                  key: const Key('pay-reference'),
                                  controller: _reference,
                                  decoration: InputDecoration(
                                    labelText: needsRef ? 'Transaction reference' : 'Reference (optional)',
                                  ),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final today = widget.today ?? DateTime.now();
                                  final d = await showDatePicker(
                                    context: context,
                                    initialDate: _paidOn,
                                    firstDate: DateTime(today.year - 2),
                                    lastDate: today,
                                  );
                                  if (d != null) setState(() => _paidOn = d);
                                },
                                icon: const Icon(Icons.event_outlined, size: 18),
                                label: Text('Arrived ${mpIsoDate(_paidOn)}'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _payer,
                            decoration: const InputDecoration(labelText: 'Paid by whom (optional)'),
                          ),
                          const _Heading('2. Who it is for'),
                          if (_rows.isEmpty)
                            const Text(
                              'No child is linked to this sender. Find the child below.',
                              style: TextStyle(color: AppColors.charcoal600),
                            ),
                          for (final r in _rows) _allocRow(r),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  key: const Key('pay-search'),
                                  controller: _search,
                                  decoration: const InputDecoration(
                                    hintText: 'Add another child: name, number or parent phone',
                                    isDense: true,
                                  ),
                                  onSubmitted: (_) => _find(),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(onPressed: _find, child: const Text('Find')),
                            ],
                          ),
                          for (final w in _found)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text('${w.name} · ${w.group}'),
                              subtitle: Text(w.programmeName),
                              trailing: TextButton(
                                onPressed: () => setState(() {
                                  _rows.add(_AllocRow(w));
                                  _found = _found.where((x) => x.memberId != w.memberId).toList();
                                }),
                                child: const Text('Add'),
                              ),
                            ),
                          const SizedBox(height: 12),
                          _LeftToAllocate(amountCents: _amountCents, leftCents: _left),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Text(_error!, style: const TextStyle(color: AppColors.danger)),
                          ],
                        ],
                      ),
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (c != null && c.chatId != null)
                    TextButton.icon(
                      key: const Key('pay-open-chat'),
                      onPressed: _busy
                          ? null
                          : () {
                              final router = GoRouter.of(context);
                              Navigator.pop(context, false);
                              router.go('/whatsapp/${c.chatId}');
                            },
                      icon: const Icon(Icons.forum_outlined, size: 18),
                      label: const Text('Ask in chat'),
                    ),
                  if (widget.claimId != null)
                    TextButton(
                      key: const Key('pay-reject'),
                      onPressed: _busy ? null : _reject,
                      child: const Text('Reject'),
                    ),
                  FilledButton(
                    key: const Key('pay-confirm'),
                    onPressed: ready && !_busy ? _confirm : null,
                    child: Text(_busy ? 'Saving…' : 'Confirm payment'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _allocRow(_AllocRow r) {
    final w = r.ward;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(w.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  [
                    w.group,
                    if (w.arrearsCents > 0) 'owes ${mpMoney(w.arrearsCents)}',
                    if (w.advanceCents > 0) 'credit ${mpMoney(w.advanceCents)}',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 120,
            child: TextField(
              key: Key('pay-alloc-${w.memberId}'),
              controller: r.amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.end,
              decoration: const InputDecoration(prefixText: 'GH₵ ', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 4),
        child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      );
}

/// The running check that the split adds up, in words and colour.
class _LeftToAllocate extends StatelessWidget {
  const _LeftToAllocate({required this.amountCents, required this.leftCents});
  final int amountCents;
  final int leftCents;

  @override
  Widget build(BuildContext context) {
    final (String text, Color bg) = amountCents <= 0
        ? ('Enter the amount received first.', AppColors.charcoal100)
        : leftCents == 0
            ? ('All ${mpMoney(amountCents)} is shared out.', AppColors.sage100)
            : leftCents > 0
                ? ('${mpMoney(leftCents)} still to share out.', const Color(0xFFFBF1DD))
                : ('${mpMoney(-leftCents)} more than was received.', const Color(0xFFFBE9E9));
    return Container(
      key: const Key('pay-left'),
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
    );
  }
}

class _ClaimHeader extends ConsumerWidget {
  const _ClaimHeader({required this.claim});
  final PayClaim claim;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = claim;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('From ${c.from}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        if (c.senderPhone != null) Text(c.senderPhone!, style: const TextStyle(fontSize: 13, color: AppColors.charcoal600)),
        if (c.note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('"${c.note}"', style: const TextStyle(fontStyle: FontStyle.italic)),
          ),
        if (c.needsMatching)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: StatusChip('This number is not on any list', tone: StatusTone.warning),
          ),
        if (c.hasAttachment)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ref.watch(payClaimAttachmentProvider(c.id)).when(
                  loading: () => const SizedBox(height: 120, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                  error: (_, __) => const Text('The slip could not be loaded.', style: TextStyle(color: AppColors.charcoal600)),
                  data: (bytes) => ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: InteractiveViewer(
                        child: Image.memory(
                          bytes,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Text('The slip is a document. Open it from the chat.'),
                        ),
                      ),
                    ),
                  ),
                ),
          ),
      ],
    );
  }
}

class _ReceiptsList extends ConsumerWidget {
  const _ReceiptsList({required this.canApprove, required this.onChanged});
  final bool canApprove;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AsyncValueView<List<PayReceipt>>(
      value: ref.watch(payReceiptsProvider),
      onRetry: () => ref.invalidate(payReceiptsProvider),
      isEmpty: (l) => l.isEmpty,
      empty: const EmptyState(icon: Icons.receipt_outlined, title: 'No payment verified yet'),
      data: (items) => ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          final r = items[i];
          return AppCard(
            key: Key('pay-receipt-${r.id}'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${mpMoney(r.amountCents)} · ${r.number}',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (r.isReversed) const StatusChip('Reversed', tone: StatusTone.danger),
                  ],
                ),
                Text(
                  [
                    r.paidOn,
                    kPayMethods[r.method] ?? r.method,
                    if (r.reference.isNotEmpty) r.reference,
                    if (r.payerName.isNotEmpty) r.payerName,
                    'verified by ${r.verifiedBy}',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                ),
                const SizedBox(height: 6),
                for (final l in r.lines) Text('${l.name}: ${mpMoney(l.amountCents)}', style: const TextStyle(fontSize: 14)),
                if (r.reversalReason != null)
                  Text('Reversed: ${r.reversalReason}', style: const TextStyle(fontSize: 13, color: AppColors.danger)),
                if (canApprove && !r.isReversed)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: Key('pay-reverse-${r.id}'),
                      onPressed: () async {
                        final reason = await ReasonDialog.ask(
                          context,
                          title: 'Reverse this receipt?',
                          confirmLabel: 'Reverse',
                          body: 'Use this when the bank or network took the money back, or the receipt was recorded in error. '
                              'Credit already used for meals becomes money owed.',
                        );
                        if (reason == null) return;
                        try {
                          await ref.read(mealPaymentsRepositoryProvider).reverseReceipt(r.id, reason);
                          onChanged();
                        } catch (e) {
                          if (context.mounted) mpShowError(context, e);
                        }
                      },
                      child: const Text('Reverse'),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AdjustmentsList extends ConsumerWidget {
  const _AdjustmentsList({required this.canApprove, required this.onChanged});
  final bool canApprove;
  final VoidCallback onChanged;

  Future<void> _run(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
      onChanged();
    } catch (e) {
      if (context.mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(mealPaymentsRepositoryProvider);
    return AsyncValueView(
      value: ref.watch(payAdjustmentsProvider),
      onRetry: () => ref.invalidate(payAdjustmentsProvider),
      data: (data) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const Key('pay-new-refund'),
                onPressed: () async {
                  final ok = await showDialog<bool>(context: context, builder: (_) => const _AdjustmentDialog(refund: true));
                  if (ok == true) onChanged();
                },
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text('Ask for a refund'),
              ),
              OutlinedButton.icon(
                key: const Key('pay-new-transfer'),
                onPressed: () async {
                  final ok = await showDialog<bool>(context: context, builder: (_) => const _AdjustmentDialog(refund: false));
                  if (ok == true) onChanged();
                },
                icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                label: const Text('Move credit to a sibling'),
              ),
            ],
          ),
          const _Heading('Refunds'),
          if (data.refunds.isEmpty) const Text('None.', style: TextStyle(color: AppColors.charcoal500)),
          for (final r in data.refunds)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AppCard(
                key: Key('pay-refund-${r.id}'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text('${mpMoney(r.amountCents)} to ${r.memberName}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        StatusChip(_refundLabel(r.status), tone: _refundTone(r.status)),
                      ],
                    ),
                    Text(
                      [r.reason, if (r.payTo.isNotEmpty) 'pay to ${r.payTo}', 'asked by ${r.requestedBy}', if (r.approvedBy != null) 'approved by ${r.approvedBy}', if (r.disbursementReference != null && r.disbursementReference!.isNotEmpty) 'ref ${r.disbursementReference}'].join(' · '),
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                    ),
                    if (r.status == 'APPROVED')
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text('Approved is not paid. The money is set aside until it is paid out.', style: TextStyle(fontSize: 12.5)),
                      ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 4,
                      children: [
                        if (r.status == 'REQUESTED' && canApprove) ...[
                          TextButton(onPressed: () => _run(context, () => repo.decideRefund(r.id, approve: false)), child: const Text('Reject')),
                          TextButton(
                            key: Key('pay-refund-approve-${r.id}'),
                            onPressed: () => _run(context, () => repo.decideRefund(r.id, approve: true)),
                            child: const Text('Approve'),
                          ),
                        ],
                        if (r.status == 'REQUESTED' || r.status == 'APPROVED')
                          TextButton(
                            onPressed: () async {
                              final why = await ReasonDialog.ask(context, title: 'Cancel this refund?', confirmLabel: 'Cancel refund', body: 'Any money set aside goes back to the child.');
                              if (why != null && context.mounted) await _run(context, () => repo.cancelRefund(r.id, why));
                            },
                            child: const Text('Cancel'),
                          ),
                        if (r.status == 'APPROVED')
                          TextButton(
                            key: Key('pay-refund-pay-${r.id}'),
                            onPressed: () async {
                              final body = await showDialog<Map<String, dynamic>>(context: context, builder: (_) => const _DisburseDialog());
                              if (body != null && context.mounted) await _run(context, () => repo.disburseRefund(r.id, body));
                            },
                            child: const Text('Mark as paid out'),
                          ),
                        if (r.status == 'DISBURSED')
                          TextButton(onPressed: () => _run(context, () => repo.reconcileRefund(r.id)), child: const Text('Seen on the statement')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          const _Heading('Credit moved between siblings'),
          if (data.transfers.isEmpty) const Text('None.', style: TextStyle(color: AppColors.charcoal500)),
          for (final t in data.transfers)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AppCard(
                key: Key('pay-transfer-${t.id}'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text('${mpMoney(t.amountCents)} from ${t.fromName} to ${t.toName}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        StatusChip(
                          switch (t.status) { 'APPLIED' => 'Moved', 'REJECTED' => 'Rejected', _ => 'Waiting for approval' },
                          tone: switch (t.status) { 'APPLIED' => StatusTone.success, 'REJECTED' => StatusTone.danger, _ => StatusTone.warning },
                        ),
                      ],
                    ),
                    Text(
                      [t.reason, 'asked by ${t.requestedBy}', if (t.decidedBy != null) 'decided by ${t.decidedBy}'].join(' · '),
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                    ),
                    if (t.status == 'REQUESTED' && canApprove)
                      Wrap(
                        alignment: WrapAlignment.end,
                        children: [
                          TextButton(onPressed: () => _run(context, () => repo.decideTransfer(t.id, approve: false)), child: const Text('Reject')),
                          TextButton(
                            key: Key('pay-transfer-approve-${t.id}'),
                            onPressed: () => _run(context, () => repo.decideTransfer(t.id, approve: true)),
                            child: const Text('Approve'),
                          ),
                        ],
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

String _refundLabel(String s) => switch (s) {
      'APPROVED' => 'Approved, not yet paid',
      'REJECTED' => 'Rejected',
      'CANCELLED' => 'Cancelled',
      'DISBURSED' => 'Paid out',
      'RECONCILED' => 'Paid and checked',
      _ => 'Waiting for approval',
    };

StatusTone _refundTone(String s) => switch (s) {
      'APPROVED' => StatusTone.brand,
      'REJECTED' || 'CANCELLED' => StatusTone.neutral,
      'DISBURSED' || 'RECONCILED' => StatusTone.success,
      _ => StatusTone.warning,
    };

/// Ask for a refund, or to move credit to a sibling.
class _AdjustmentDialog extends ConsumerStatefulWidget {
  const _AdjustmentDialog({required this.refund});
  final bool refund;

  @override
  ConsumerState<_AdjustmentDialog> createState() => _AdjustmentDialogState();
}

class _AdjustmentDialogState extends ConsumerState<_AdjustmentDialog> {
  final _search = TextEditingController();
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  final _payTo = TextEditingController();
  List<PayWard> _found = const [];
  PayWard? _from;
  PayWard? _to;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_search, _amount, _reason, _payTo]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _find() async {
    if (_search.text.trim().length < 2) return;
    try {
      final hits = await ref.read(mealPaymentsRepositoryProvider).searchMembers(_search.text.trim());
      if (mounted) setState(() => _found = hits);
    } catch (e) {
      if (mounted) setState(() => _error = mpErrorText(e));
    }
  }

  Future<void> _save() async {
    final amount = mpParseMoney(_amount.text);
    if (_from == null || (!widget.refund && _to == null)) {
      setState(() => _error = widget.refund ? 'Choose the child' : 'Choose both children');
      return;
    }
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter the amount');
      return;
    }
    if (_reason.text.trim().length < 3) {
      setState(() => _error = 'Say why');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(mealPaymentsRepositoryProvider);
    try {
      if (widget.refund) {
        await repo.requestRefund({'memberId': _from!.memberId, 'amountCents': amount, 'reason': _reason.text.trim(), if (_payTo.text.trim().isNotEmpty) 'payTo': _payTo.text.trim()});
      } else {
        await repo.requestTransfer({'fromMemberId': _from!.memberId, 'toMemberId': _to!.memberId, 'amountCents': amount, 'reason': _reason.text.trim()});
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mpErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pickingTo = !widget.refund && _from != null && _to == null;
    return AlertDialog(
      title: Text(widget.refund ? 'Ask for a refund' : 'Move credit to a sibling'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.refund
                    ? 'Only money paid ahead can be refunded. Someone else must approve before it is paid out.'
                    : 'Credit can only move between children of the same parent. Someone else must approve.',
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
              ),
              const SizedBox(height: 12),
              if (_from != null) _picked(widget.refund ? 'Child' : 'From', _from!, () => setState(() { _from = null; _to = null; })),
              if (_to != null) _picked('To', _to!, () => setState(() => _to = null)),
              if (_from == null || pickingTo) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('adj-search'),
                        controller: _search,
                        decoration: InputDecoration(hintText: pickingTo ? 'Find the sibling' : 'Find the child', isDense: true),
                        onSubmitted: (_) => _find(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(onPressed: _find, child: const Text('Find')),
                  ],
                ),
                for (final w in _found.where((w) => w.memberId != _from?.memberId))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${w.name} · ${w.group}'),
                    subtitle: Text('credit ${mpMoney(w.advanceCents)}'),
                    onTap: () => setState(() {
                      if (_from == null) {
                        _from = w;
                      } else {
                        _to = w;
                      }
                      _found = const [];
                      _search.clear();
                    }),
                  ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: const Key('adj-amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount (GH₵)'),
              ),
              const SizedBox(height: 12),
              TextField(key: const Key('adj-reason'), controller: _reason, decoration: const InputDecoration(labelText: 'Why? (required)')),
              if (widget.refund) ...[
                const SizedBox(height: 12),
                TextField(controller: _payTo, decoration: const InputDecoration(labelText: 'Pay to (MoMo number or account)')),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('adj-save'), onPressed: _busy ? null : _save, child: Text(_busy ? 'Saving…' : 'Send for approval')),
      ],
    );
  }

  Widget _picked(String label, PayWard w, VoidCallback onClear) => ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text('$label: ${w.name} · ${w.group}'),
        subtitle: Text('credit ${mpMoney(w.advanceCents)}'),
        trailing: IconButton(tooltip: 'Change', onPressed: onClear, icon: const Icon(Icons.close_rounded)),
      );
}

class _DisburseDialog extends StatefulWidget {
  const _DisburseDialog();

  @override
  State<_DisburseDialog> createState() => _DisburseDialogState();
}

class _DisburseDialogState extends State<_DisburseDialog> {
  final _ref = TextEditingController();
  String _method = 'MOBILE_MONEY';
  DateTime _paidOn = DateTime.now();

  @override
  void dispose() {
    _ref.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Mark as paid out'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Only do this once the money has actually been sent.'),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _method,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Paid by'),
            items: [for (final e in kPayMethods.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            onChanged: (v) => setState(() => _method = v ?? _method),
          ),
          const SizedBox(height: 12),
          TextField(key: const Key('disburse-ref'), controller: _ref, decoration: const InputDecoration(labelText: 'Transaction reference')),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: _paidOn, firstDate: DateTime(_paidOn.year - 1), lastDate: DateTime.now());
              if (d != null) setState(() => _paidOn = d);
            },
            icon: const Icon(Icons.event_outlined, size: 18),
            label: Text('Paid on ${mpIsoDate(_paidOn)}'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('disburse-save'),
          onPressed: () {
            if (_method != 'CASH' && _ref.text.trim().length < 4) return;
            Navigator.pop(context, {'paidOn': mpIsoDate(_paidOn), 'method': _method, if (_ref.text.trim().isNotEmpty) 'reference': _ref.text.trim()});
          },
          child: const Text('Paid out'),
        ),
      ],
    );
  }
}
