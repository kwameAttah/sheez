import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/accounting.dart';
import '../../../models/finance.dart';
import '../../finance/data/finance_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

class _BillLineDraft {
  final description = TextEditingController();
  final quantity = TextEditingController(text: '1');
  final unitPrice = TextEditingController();
  String? categoryId;

  double get qty => double.tryParse(quantity.text.trim()) ?? 0;
  int get unitCents => parseCents(unitPrice.text) ?? 0;
  int get amountCents => (qty * unitCents).round();
  bool get isBlank => description.text.trim().isEmpty && unitCents == 0;

  void dispose() {
    description.dispose();
    quantity.dispose();
    unitPrice.dispose();
  }
}

/// Accounting → Supplier bills → New bill (PRD 6.8 "Supplier bill"): header
/// (supplier, bill number, dates), a lines card, tax, and a totals bar. The
/// duplicate check (same supplier + bill number) is the server's 409.
class BillEditorPage extends ConsumerStatefulWidget {
  const BillEditorPage({super.key});

  @override
  ConsumerState<BillEditorPage> createState() => _BillEditorPageState();
}

class _BillEditorPageState extends ConsumerState<BillEditorPage> {
  BillSupplier? _supplier;
  final _number = TextEditingController();
  final _tax = TextEditingController();
  final _notes = TextEditingController();
  DateTime _date = DateTime.now();
  DateTime _due = DateTime.now().add(const Duration(days: 14));
  final _lines = <_BillLineDraft>[_BillLineDraft()];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _number.dispose();
    _tax.dispose();
    _notes.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  int get _subtotal => _lines.fold(0, (s, l) => s + l.amountCents);
  int get _taxCents => parseCents(_tax.text) ?? 0;

  String? _problem() {
    if (_supplier == null) return 'Choose the supplier.';
    if (_number.text.trim().isEmpty) return 'Enter the bill number from the supplier\'s invoice.';
    final used = _lines.where((l) => !l.isBlank).toList();
    if (used.isEmpty) return 'Add at least one line.';
    for (var i = 0; i < used.length; i++) {
      if (used[i].description.text.trim().isEmpty) return 'Line ${i + 1} needs a description.';
      if (used[i].qty <= 0) return 'Line ${i + 1} needs a quantity above 0.';
    }
    if (_due.isBefore(DateTime(_date.year, _date.month, _date.day))) {
      return 'The due date is before the bill date.';
    }
    if (_subtotal + _taxCents <= 0) return 'The bill total must be more than 0.00.';
    return null;
  }

  Future<void> _save() async {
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
      await ref
          .read(accountingRepositoryProvider)
          .createBill(
            supplierId: _supplier!.id,
            invoiceNumber: _number.text.trim(),
            invoiceDate: _date,
            dueDate: _due,
            lines: [
              for (final l in _lines.where((l) => !l.isBlank))
                (
                  description: l.description.text.trim(),
                  quantity: l.qty,
                  unitPriceCents: l.unitCents,
                  categoryId: l.categoryId,
                ),
            ],
            taxCents: _taxCents,
            notes: _notes.text.trim(),
          );
      invalidateLedger(ref);
      if (!mounted) return;
      showAccountingMessage(context, 'Bill saved. It reaches the books within 15 minutes.');
      context.go('/accounting/bills');
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickSupplier(List<BillSupplier> suppliers) async {
    final picked = await showDialog<Object>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Supplier'),
        children: [
          SizedBox(
            width: 360,
            height: 380,
            child: ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.add_rounded),
                  title: const Text('New supplier'),
                  onTap: () => Navigator.pop(ctx, 'new'),
                ),
                for (final s in suppliers)
                  ListTile(title: Text(s.name), onTap: () => Navigator.pop(ctx, s)),
              ],
            ),
          ),
        ],
      ),
    );
    if (picked is BillSupplier) {
      setState(() {
        _supplier = picked;
        if (picked.paymentTermDays != null) {
          _due = _date.add(Duration(days: picked.paymentTermDays!));
        }
      });
    } else if (picked == 'new' && mounted) {
      final name = await askForText(
        context,
        title: 'New supplier',
        label: 'Supplier name',
        confirm: 'Add',
      );
      if (name == null) return;
      try {
        final s = await ref.read(accountingRepositoryProvider).createSupplier(name);
        ref.invalidate(billSuppliersProvider);
        setState(() => _supplier = s);
      } catch (e) {
        if (mounted) showAccountingError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final suppliers = ref.watch(billSuppliersProvider);
    final categories =
        (ref.watch(financeCategoriesProvider).valueOrNull ?? const <FinanceCategory>[])
            .where((c) => c.type.wire == 'EXPENSE' && c.isActive)
            .toList();
    final total = _subtotal + _taxCents;
    return AccountingPage(
      title: 'New supplier bill',
      subtitle: 'Enter it as it appears on the supplier\'s invoice.',
      actions: [
        IconButton(
          tooltip: 'Close',
          onPressed: () => context.go('/accounting/bills'),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
      bottom: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: AppColors.cream200)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Total ₵${formatCents(total)}',
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: Text(_busy ? 'Saving…' : 'Save bill'),
              ),
            ],
          ),
        ),
      ),
      child: AsyncValueView<List<BillSupplier>>(
        value: suppliers,
        onRetry: () => ref.invalidate(billSuppliersProvider),
        data: (list) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                    onPressed: () => _pickSupplier(list),
                    icon: const Icon(Icons.storefront_outlined, size: 18),
                    label: Text(_supplier?.name ?? 'Choose supplier (Required)'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _number,
                    decoration: const InputDecoration(labelText: 'Bill number (Required)'),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _dateButton('Bill date', _date, (d) => setState(() => _date = d)),
                      _dateButton('Due', _due, (d) => setState(() => _due = d), future: true),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text('Lines', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            for (var i = 0; i < _lines.length; i++) _lineCard(i, categories),
            TextButton.icon(
              onPressed: () => setState(() => _lines.add(_BillLineDraft())),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add a line'),
            ),
            const SizedBox(height: 8),
            Panel(
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(child: Text('Subtotal')),
                      CentsText(_subtotal),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _tax,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(
                      labelText: 'Tax on this bill (VAT, levies)',
                      prefixText: '₵ ',
                      helperText: 'Only if the invoice shows tax.',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _notes,
                    decoration: const InputDecoration(labelText: 'Note (optional)'),
                  ),
                ],
              ),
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

  Widget _dateButton(
    String label,
    DateTime value,
    ValueChanged<DateTime> onPick, {
    bool future = false,
  }) {
    return OutlinedButton.icon(
      icon: const Icon(Icons.event_rounded, size: 18),
      label: Text('$label: ${Formatters.date(value)}'),
      onPressed: () async {
        final d = await showDatePicker(
          context: context,
          initialDate: value,
          firstDate: DateTime(DateTime.now().year - 3),
          lastDate: future ? DateTime.now().add(const Duration(days: 365)) : DateTime.now(),
        );
        if (d != null) onPick(d);
      },
    );
  }

  Widget _lineCard(int i, List<FinanceCategory> categories) {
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
                  child: TextField(
                    controller: l.description,
                    decoration: const InputDecoration(
                      labelText: 'Item',
                      hintText: 'e.g. Chicken (kg)',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (_lines.length > 1)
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
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: l.quantity,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Qty'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: l.unitPrice,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(labelText: 'Unit cost', prefixText: '₵ '),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String?>(
                    value: l.categoryId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Category',
                      helperText: 'Decides the account; blank = Food cost',
                    ),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('Not set')),
                      for (final c in categories)
                        DropdownMenuItem(value: c.id, child: Text(c.name)),
                    ],
                    onChanged: (v) => setState(() => l.categoryId = v),
                  ),
                ),
                const SizedBox(width: 12),
                CentsText(l.amountCents, weight: FontWeight.w600),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
