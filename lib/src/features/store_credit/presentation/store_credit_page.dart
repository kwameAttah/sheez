import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../settings/data/settings_repository.dart';
import '../data/store_credit_models.dart';
import '../data/store_credit_repository.dart';

/// Admin listing of customer store credit — issued when an online order is
/// cancelled with the "store credit instead of refund" option. Two tabs:
/// Outstanding (spendable) and Used. Staff mark an entry "used" when the customer
/// spends it on a later order (redemption is tracked here, not automatic).
class StoreCreditPage extends ConsumerStatefulWidget {
  const StoreCreditPage({super.key});

  @override
  ConsumerState<StoreCreditPage> createState() => _StoreCreditPageState();
}

class _StoreCreditPageState extends ConsumerState<StoreCreditPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  String get _symbol =>
      ref.watch(storeSettingsProvider).valueOrNull?.currencySymbol ?? '₵';

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(storeCreditSummaryProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Store credit'),
        bottom: TabBar(
          controller: _tab,
          labelColor: AppColors.brand600,
          indicatorColor: AppColors.brand600,
          unselectedLabelColor: AppColors.charcoal500,
          tabs: const [Tab(text: 'Outstanding'), Tab(text: 'Used')],
        ),
      ),
      body: Column(
        children: [
          // Guidance + outstanding total.
          Container(
            width: double.infinity,
            color: AppColors.cream100,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                summary.when(
                  data: (s) => Text(
                    '${Formatters.money(s.outstanding, symbol: _symbol)} outstanding · '
                    '${s.outstandingCount} credit${s.outstandingCount == 1 ? '' : 's'}',
                    style: AppTypography.display(size: 16),
                  ),
                  loading: () => const Text('…'),
                  error: (_, __) => const SizedBox.shrink(),
                ),
                const SizedBox(height: 4),
                const Text(
                  'When a customer places a later order, apply their credit off the '
                  'total (e.g. as a manual discount or cash reduction), then tap '
                  '"Mark used" here so it stops counting against their balance.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tab,
              children: [
                _CreditList(status: 'OUTSTANDING', symbol: _symbol),
                _CreditList(status: 'REDEEMED', symbol: _symbol),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CreditList extends ConsumerWidget {
  const _CreditList({required this.status, required this.symbol});
  final String status;
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(storeCreditListProvider(status));
    return AsyncValueView<Paginated<StoreCreditEntry>>(
      value: list,
      onRetry: () => ref.invalidate(storeCreditListProvider(status)),
      data: (paged) {
        if (paged.items.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                status == 'OUTSTANDING'
                    ? 'No outstanding store credit.'
                    : 'No used store credit yet.',
                style: const TextStyle(color: AppColors.charcoal400),
              ),
            ),
          );
        }
        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(storeCreditListProvider(status));
            ref.invalidate(storeCreditSummaryProvider);
          },
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            itemCount: paged.items.length,
            itemBuilder: (context, i) =>
                _CreditCard(entry: paged.items[i], symbol: symbol),
          ),
        );
      },
    );
  }
}

class _CreditCard extends ConsumerStatefulWidget {
  const _CreditCard({required this.entry, required this.symbol});
  final StoreCreditEntry entry;
  final String symbol;

  @override
  ConsumerState<_CreditCard> createState() => _CreditCardState();
}

class _CreditCardState extends ConsumerState<_CreditCard> {
  bool _busy = false;

  Future<void> _markUsed() async {
    final note = await _askNote(context);
    if (note == null) return; // cancelled
    setState(() => _busy = true);
    try {
      await ref
          .read(storeCreditRepositoryProvider)
          .markRedeemed(widget.entry.id, note: note);
      ref.invalidate(storeCreditListProvider('OUTSTANDING'));
      ref.invalidate(storeCreditListProvider('REDEEMED'));
      ref.invalidate(storeCreditSummaryProvider);
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.customerName ?? 'Customer',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      if (e.customerPhone != null)
                        Text(e.customerPhone!,
                            style: const TextStyle(
                                fontSize: 12, color: AppColors.charcoal500)),
                    ],
                  ),
                ),
                Text(
                  Formatters.money(e.amount, symbol: widget.symbol),
                  style: AppTypography.display(size: 17),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              e.reason,
              style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            if (e.sourceOrderNumber != null)
              Text('From order ${e.sourceOrderNumber}',
                  style:
                      const TextStyle(fontSize: 12, color: AppColors.charcoal400)),
            if (!e.isOutstanding && e.redeemedNote != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('Used: ${e.redeemedNote}',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal400)),
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                _statusChip(e.isOutstanding),
                const Spacer(),
                if (e.isOutstanding)
                  FilledButton(
                    onPressed: _busy ? null : _markUsed,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Text('Mark used'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip(bool outstanding) {
    final color = outstanding ? AppColors.brand600 : AppColors.charcoal400;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        outstanding ? 'Outstanding' : 'Used',
        style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Asks for an optional "where was it used" note; returns null if cancelled,
/// or the (possibly empty) note if confirmed.
Future<String?> _askNote(BuildContext context) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Mark credit as used'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Confirm the customer has spent this credit on an order. '
            'Optionally note which order it was used on.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            decoration: const InputDecoration(
              labelText: 'Note (optional)',
              hintText: 'e.g. order #1234',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const Text('Mark used'),
        ),
      ],
    ),
  );
}
