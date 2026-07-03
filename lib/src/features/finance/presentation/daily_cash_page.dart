import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

/// Daily cash drawer: today's position (opening cash, POS/delivery cash in,
/// cash expenses out, expected vs counted) plus the reconciliation history.
class DailyCashPage extends ConsumerWidget {
  const DailyCashPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = ref.watch(dailyCashProvider);
    final records = ref.watch(dailyCashRecordsProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(dailyCashProvider);
        ref.invalidate(dailyCashRecordsProvider);
        await ref.read(dailyCashRecordsProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              Expanded(
                child:
                    Text('Daily Cash', style: AppTypography.display(size: 26)),
              ),
              OutlinedButton.icon(
                onPressed: () => _startDay(context, ref),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('Start day'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          AsyncValueView<DailyCashRecord?>(
            value: today,
            onRetry: () => ref.invalidate(dailyCashProvider),
            isEmpty: (d) => d == null,
            empty: const EmptyState(
              title: 'No cash record yet',
              message:
                  "Today's cash reconciliation will appear here once sales begin.",
              icon: Icons.savings_outlined,
            ),
            data: (record) {
              final r = record!;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _TodayCard(record: r),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _refreshTotals(context, ref, r),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Refresh totals'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => _reconcile(context, ref, r),
                          icon: const Icon(Icons.fact_check_rounded, size: 18),
                          label: const Text('Reconcile drawer'),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 24),
          Text('Records', style: AppTypography.display(size: 18)),
          const SizedBox(height: 10),
          AsyncValueView<Paginated<DailyCashRecord>>(
            value: records,
            onRetry: () => ref.invalidate(dailyCashRecordsProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: const EmptyState(
              title: 'No records yet',
              message: 'Past daily cash reconciliations appear here.',
              icon: Icons.history_rounded,
            ),
            data: (page) => Column(
              children: [
                for (final r in page.items) ...[
                  _RecordTile(
                    record: r,
                    onTap: r.status == ReconciliationStatus.pending
                        ? () => _reconcile(context, ref, r)
                        : null,
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Opens a day's record. 409 = the date already has one.
  Future<void> _startDay(BuildContext context, WidgetRef ref) async {
    var date = DateTime.now();
    final opening = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Start day'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(child: Text('Date')),
                  TextButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: date,
                        firstDate: DateTime(2020),
                        lastDate: DateTime.now(),
                      );
                      if (picked != null) setState(() => date = picked);
                    },
                    icon: const Icon(Icons.event_rounded, size: 18),
                    label: Text(Formatters.date(date)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: opening,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'Opening cash', prefixText: '₵ '),
                autofocus: true,
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Start')),
          ],
        ),
      ),
    );
    final openingCash = Formatters.parseMoney(opening.text);
    if (ok != true || openingCash == null || openingCash < 0) return;
    if (!context.mounted) return;
    try {
      await ref.read(financeRepositoryProvider).createDailyCash(
            recordDate: date,
            openingCash: openingCash,
          );
      if (!context.mounted) return;
      ref.invalidate(dailyCashProvider);
      ref.invalidate(dailyCashRecordsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.statusCode == 409
                ? 'A record for that date already exists.'
                : e.message)));
      }
    }
  }

  /// Recomputes the day's POS/delivery/expense totals without reconciling.
  Future<void> _refreshTotals(
      BuildContext context, WidgetRef ref, DailyCashRecord r) async {
    final dateKey = r.recordDate.toIso8601String().split('T').first;
    try {
      await ref.read(financeRepositoryProvider).updateDailyCashTotals(dateKey);
      if (!context.mounted) return;
      ref.invalidate(dailyCashProvider);
      ref.invalidate(dailyCashRecordsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _reconcile(
      BuildContext context, WidgetRef ref, DailyCashRecord r) async {
    final counted = TextEditingController(
        text: (r.actualCash ?? r.expectedCash).toStringAsFixed(2));
    final notes = TextEditingController(text: r.notes ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reconcile drawer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: counted,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'Counted cash', prefixText: '₵ '),
              autofocus: true,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: notes,
              decoration:
                  const InputDecoration(labelText: 'Notes (if variance)'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    final value = Formatters.parseMoney(counted.text);
    if (ok != true || value == null) return;
    if (!context.mounted) return;
    final dateKey = r.recordDate.toIso8601String().split('T').first;
    try {
      await ref.read(financeRepositoryProvider).reconcile(
            dateKey,
            value,
            notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
          );
      if (!context.mounted) return;
      ref.invalidate(dailyCashProvider);
      ref.invalidate(dailyCashRecordsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

/// Today's cash position: opening float, cash in (POS + delivery), cash
/// expenses out, and the expected-vs-counted reconciliation lines.
class _TodayCard extends StatelessWidget {
  const _TodayCard({required this.record});
  final DailyCashRecord record;

  @override
  Widget build(BuildContext context) {
    final r = record;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(Formatters.date(r.recordDate),
                    style: AppTypography.display(size: 18)),
              ),
              StatusChip(r.status.label,
                  tone: switch (r.status) {
                    ReconciliationStatus.balanced => StatusTone.success,
                    ReconciliationStatus.variance => StatusTone.danger,
                    ReconciliationStatus.pending => StatusTone.warning,
                  }),
            ],
          ),
          const Divider(height: 24),
          _line('Opening cash', r.openingCash),
          _line('POS cash sales', r.posSales),
          _line('Delivery cash', r.deliverySales),
          _line('Cash expenses', -r.totalExpenses, color: AppColors.danger),
          _line('Expected in drawer', r.expectedCash, bold: true),
          if (r.actualCash != null) _line('Counted', r.actualCash!),
          if (r.variance != null)
            _line('Variance', r.variance!,
                color:
                    r.variance! == 0 ? AppColors.sage600 : AppColors.danger),
          if (r.notes != null && r.notes!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(r.notes!,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.charcoal500)),
          ],
          if (r.reconciledByName != null) ...[
            const SizedBox(height: 4),
            Text('Reconciled by ${r.reconciledByName}',
                style: const TextStyle(
                    fontSize: 12, color: AppColors.charcoal500)),
          ],
        ],
      ),
    );
  }

  Widget _line(String label, double amount, {bool bold = false, Color? color}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
            MoneyText(amount,
                size: bold ? 16 : 14, color: color ?? AppColors.charcoal900),
          ],
        ),
      );
}

/// One row of the reconciliation history. Tappable while still pending so
/// missed days can be reconciled after the fact.
class _RecordTile extends StatelessWidget {
  const _RecordTile({required this.record, this.onTap});
  final DailyCashRecord record;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final r = record;
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(Formatters.date(r.recordDate),
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              StatusChip(r.status.label,
                  tone: switch (r.status) {
                    ReconciliationStatus.balanced => StatusTone.success,
                    ReconciliationStatus.variance => StatusTone.danger,
                    ReconciliationStatus.pending => StatusTone.warning,
                  }),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _flow('Cash in', '+${Formatters.money(r.totalIncome)}',
                    AppColors.sage600),
              ),
              Expanded(
                child: _flow('Cash out',
                    '-${Formatters.money(r.totalExpenses)}', AppColors.danger),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Expected ${Formatters.money(r.expectedCash)} · Counted '
            '${r.actualCash != null ? Formatters.money(r.actualCash!) : '—'}',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          if (onTap != null) ...[
            const SizedBox(height: 6),
            const Text('Tap to reconcile',
                style: TextStyle(
                    fontSize: 12,
                    color: AppColors.brand600,
                    fontWeight: FontWeight.w600)),
          ],
        ],
      ),
    );
  }

  Widget _flow(String label, String amount, Color color) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(amount,
              style: AppTypography.mono(
                  size: 14, weight: FontWeight.w700, color: color)),
          const SizedBox(height: 2),
          Text(label,
              style:
                  const TextStyle(fontSize: 11, color: AppColors.charcoal500)),
        ],
      );
}
