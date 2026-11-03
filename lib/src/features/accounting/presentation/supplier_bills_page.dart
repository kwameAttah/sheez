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

enum _BillFilter { open, overdue, paid, all }

/// Accounting → Supplier bills (PRD F12/F15, owner report "Supplier
/// balances"): what is owed to whom and when it is due. A bill recorded here
/// goes to Trade payables in the books; each payment clears it.
class SupplierBillsPage extends ConsumerStatefulWidget {
  const SupplierBillsPage({super.key});

  @override
  ConsumerState<SupplierBillsPage> createState() => _SupplierBillsPageState();
}

class _SupplierBillsPageState extends ConsumerState<SupplierBillsPage> {
  _BillFilter _filter = _BillFilter.open;

  @override
  Widget build(BuildContext context) {
    final canEdit = ref.watch(permissionsProvider).can('settings.edit');
    final bills = ref.watch(supplierBillsProvider);
    final aging = ref.watch(supplierAgingProvider).valueOrNull;
    final now = DateTime.now();
    return AccountingPage(
      title: 'Supplier bills',
      subtitle: 'What you owe suppliers and when it is due.',
      floatingActionButton: canEdit
          ? FloatingActionButton.extended(
              onPressed: () => context.go('/accounting/bills/new'),
              icon: const Icon(Icons.add_rounded),
              label: const Text('New bill'),
            )
          : null,
      child: Column(
        children: [
          if (aging != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth > 600 ? (c.maxWidth - 24) / 3 : (c.maxWidth - 12) / 2;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      SizedBox(
                        width: w,
                        child: KpiTile(
                          label: 'Owed to suppliers',
                          value: '₵${formatCents(aging.totalCents)}',
                          caption:
                              '${aging.openBills} open ${aging.openBills == 1 ? 'bill' : 'bills'}',
                          icon: Icons.storefront_outlined,
                        ),
                      ),
                      SizedBox(
                        width: w,
                        child: KpiTile(
                          label: 'Overdue',
                          value: '₵${formatCents(aging.overdueCents)}',
                          color: aging.overdueCents > 0 ? AppColors.danger : AppColors.charcoal900,
                          caption: aging.over60Cents + aging.over90Cents > 0
                              ? '₵${formatCents(aging.over60Cents + aging.over90Cents)} over 60 days'
                              : null,
                          icon: Icons.schedule_rounded,
                          onTap: () => setState(() => _filter = _BillFilter.overdue),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Wrap(
              spacing: 8,
              children: [
                for (final f in _BillFilter.values)
                  ChoiceChip(
                    label: Text(switch (f) {
                      _BillFilter.open => 'Unpaid',
                      _BillFilter.overdue => 'Overdue',
                      _BillFilter.paid => 'Paid',
                      _BillFilter.all => 'All',
                    }),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<List<SupplierBill>>(
              value: bills,
              onRetry: () => ref.invalidate(supplierBillsProvider),
              data: (all) {
                final list = all.where((b) {
                  return switch (_filter) {
                    _BillFilter.open => b.isOpen,
                    _BillFilter.overdue => b.isOverdue(now),
                    _BillFilter.paid => b.status == 'PAID',
                    _BillFilter.all => true,
                  };
                }).toList()..sort((a, b) => a.dueDate.compareTo(b.dueDate));
                if (list.isEmpty) {
                  return EmptyState(
                    title: _filter == _BillFilter.open ? 'Nothing owed' : 'No bills here',
                    message:
                        'Record a supplier\'s bill when it arrives; pay it here when you pay them.',
                    icon: Icons.request_quote_outlined,
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _BillTile(bill: list[i], now: now),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

StatusChip _billChip(SupplierBill b, DateTime now) {
  if (b.status == 'PAID') return const StatusChip('Paid', tone: StatusTone.success);
  if (b.status == 'CANCELLED') return const StatusChip('Cancelled');
  if (b.isOverdue(now)) return const StatusChip('Overdue', tone: StatusTone.danger);
  if (b.status == 'PARTIALLY_PAID') return const StatusChip('Part-paid', tone: StatusTone.warning);
  return const StatusChip('Unpaid', tone: StatusTone.info);
}

class _BillTile extends StatelessWidget {
  const _BillTile({required this.bill, required this.now});
  final SupplierBill bill;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final b = bill;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => showBillSheet(context, b.id),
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
                    Text(b.supplierName, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      '${b.invoiceNumber} · due ${Formatters.date(b.dueDate)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: b.isOverdue(now) ? AppColors.danger : AppColors.charcoal500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  CentsText(b.isOpen ? b.balanceCents : b.totalCents, weight: FontWeight.w600),
                  const SizedBox(height: 4),
                  _billChip(b, now),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final _billProvider = FutureProvider.autoDispose.family<SupplierBill, String>(
  (ref, id) => ref.watch(accountingRepositoryProvider).bill(id),
);

Future<void> showBillSheet(BuildContext context, String id) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  backgroundColor: AppColors.cream50,
  builder: (_) => FractionallySizedBox(heightFactor: 0.88, child: _BillSheet(id: id)),
);

class _BillSheet extends ConsumerWidget {
  const _BillSheet({required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canEdit = ref.watch(permissionsProvider).can('settings.edit');
    return AsyncValueView<SupplierBill>(
      value: ref.watch(_billProvider(id)),
      onRetry: () => ref.invalidate(_billProvider(id)),
      data: (b) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  b.supplierName,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
              ),
              _billChip(b, DateTime.now()),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          Text(
            'Bill ${b.invoiceNumber} · dated ${Formatters.date(b.invoiceDate)} · due ${Formatters.date(b.dueDate)}',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
            child: Column(
              children: [
                for (final l in b.lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l.description),
                              Text(
                                '${_qty(l.quantity)} × ₵${formatCents(l.unitPriceCents)}'
                                '${l.categoryName != null ? ' · ${l.categoryName}' : ''}',
                                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                              ),
                            ],
                          ),
                        ),
                        CentsText(l.amountCents),
                      ],
                    ),
                  ),
                const Divider(),
                _row('Subtotal', b.subtotalCents),
                if (b.taxCents > 0) _row('Tax', b.taxCents),
                _row('Total', b.totalCents, bold: true),
                _row('Paid', b.paidCents),
                _row('Still owed', b.balanceCents, bold: true),
              ],
            ),
          ),
          if (b.payments.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('Payments', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (final p in b.payments)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${Formatters.date(p.date)} · ${_method(p.method)}'
                        '${p.reference != null ? ' · ${p.reference}' : ''}'
                        '${p.paidBy != null ? ' · ${p.paidBy}' : ''}',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    CentsText(p.amountCents),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 20),
          if (b.isOpen && canEdit)
            FilledButton.icon(
              icon: const Icon(Icons.payments_outlined, size: 18),
              onPressed: () => _pay(context, ref, b),
              label: const Text('Record a payment'),
            ),
          const SizedBox(height: 8),
          const Text(
            'In the books, this bill sits in Trade payables until it is paid. Do not also record it under Expenses, or it will count twice.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, int cents, {bool bold = false}) => Padding(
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

  Future<void> _pay(BuildContext context, WidgetRef ref, SupplierBill b) async {
    final amount = TextEditingController(text: formatCents(b.balanceCents).replaceAll(',', ''));
    final reference = TextEditingController();
    var method = 'MOBILE_MONEY';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final cents = parseCents(amount.text);
          final valid = cents != null && cents > 0 && cents <= b.balanceCents;
          return AlertDialog(
            title: Text('Pay ${b.supplierName}'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: amount,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Amount',
                      prefixText: '₵ ',
                      helperText: 'Owed: ₵${formatCents(b.balanceCents)}. Part payments are fine.',
                      errorText: amount.text.isNotEmpty && !valid
                          ? 'Between 0.01 and what is owed'
                          : null,
                    ),
                    onChanged: (_) => set(() {}),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: method,
                    decoration: const InputDecoration(labelText: 'Paid from'),
                    items: const [
                      DropdownMenuItem(value: 'MOBILE_MONEY', child: Text('Mobile money')),
                      DropdownMenuItem(value: 'CASH', child: Text('Cash')),
                      DropdownMenuItem(value: 'CARD', child: Text('Bank / card')),
                    ],
                    onChanged: (v) => set(() => method = v ?? method),
                  ),
                  TextField(
                    controller: reference,
                    decoration: const InputDecoration(
                      labelText: 'Reference (optional)',
                      hintText: 'MoMo transaction ID',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Record payment'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(accountingRepositoryProvider)
          .payBill(
            b.id,
            amountCents: parseCents(amount.text)!,
            method: method,
            reference: reference.text.trim(),
          );
      ref.invalidate(_billProvider(b.id));
      ref.invalidate(supplierBillsProvider);
      ref.invalidate(supplierAgingProvider);
      if (context.mounted) showAccountingMessage(context, 'Payment recorded.');
    } catch (e) {
      if (context.mounted) showAccountingError(context, e);
    }
  }
}

String _qty(double q) => q == q.roundToDouble() ? q.toInt().toString() : q.toString();

String _method(String m) => switch (m) {
  'MOBILE_MONEY' => 'Mobile money',
  'CARD' => 'Bank / card',
  'CASH' => 'Cash',
  _ => m,
};
