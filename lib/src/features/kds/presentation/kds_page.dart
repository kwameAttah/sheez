import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';
import '../data/kds_repository.dart';

class KdsPage extends ConsumerWidget {
  const KdsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orders = ref.watch(kdsOrdersProvider);

    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Row(
              children: [
                Expanded(
                    child: Text('Kitchen display',
                        style: AppTypography.display(size: 26))),
                IconButton(
                  onPressed: () {
                    ref.invalidate(kdsOrdersProvider);
                    ref.invalidate(kdsStatsProvider);
                  },
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Refresh',
                ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<List<KdsOrder>>(
              value: orders,
              onRetry: () => ref.invalidate(kdsOrdersProvider),
              isEmpty: (d) => d.isEmpty,
              empty: const EmptyState(
                title: 'All caught up',
                message: 'No active kitchen orders right now.',
                icon: Icons.restaurant_menu_rounded,
              ),
              data: (items) => LayoutBuilder(
                builder: (context, c) {
                  final cols = (c.maxWidth / 320).floor().clamp(1, 4);
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 0.85,
                    ),
                    itemCount: items.length,
                    itemBuilder: (_, i) => _OrderTicket(order: items[i]),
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

class _OrderTicket extends ConsumerWidget {
  const _OrderTicket({required this.order});
  final KdsOrder order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = switch (order.kitchenStatus) {
      KitchenStatus.newOrder => AppColors.info,
      KitchenStatus.preparing => AppColors.warning,
      KitchenStatus.ready => AppColors.sage600,
      KitchenStatus.served => AppColors.charcoal400,
    };

    final next = switch (order.kitchenStatus) {
      KitchenStatus.newOrder => KitchenStatus.preparing,
      KitchenStatus.preparing => KitchenStatus.ready,
      KitchenStatus.ready => KitchenStatus.served,
      KitchenStatus.served => null,
    };

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(order.orderNumber,
                      style: AppTypography.mono(
                          size: 14, weight: FontWeight.w700, color: accent)),
                ),
                Text(order.orderType.label,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accent)),
              ],
            ),
          ),
          if (order.tableNumber != null || order.customerName != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
              child: Text(
                order.tableNumber != null
                    ? 'Table ${order.tableNumber}'
                    : order.customerName!,
                style: const TextStyle(
                    fontWeight: FontWeight.w600, color: AppColors.charcoal700),
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
              children: [
                for (final item in order.items) _itemRow(item),
                if (order.kitchenNotes != null &&
                    order.kitchenNotes!.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFBF1DD),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('Note: ${order.kitchenNotes}',
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF9A6B14))),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Text(
              order.kitchenSentAt != null
                  ? 'Sent ${Formatters.time(order.kitchenSentAt!)}'
                  : Formatters.time(order.createdAt),
              style:
                  const TextStyle(fontSize: 11, color: AppColors.charcoal400),
            ),
          ),
          if (next != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: () => _advance(context, ref, next),
                child: Text(_actionLabel(next)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _itemRow(KdsItem item) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item.quantity.toStringAsFixed(0)}× ',
                    style: AppTypography.mono(size: 14, weight: FontWeight.w700)),
                Expanded(
                  child: Text(item.productName,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            for (final m in item.modifiers)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text('· $m',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
              ),
            if (item.notes != null && item.notes!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text(item.notes!,
                    style: const TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        color: AppColors.charcoal500)),
              ),
          ],
        ),
      );

  String _actionLabel(KitchenStatus next) => switch (next) {
        KitchenStatus.preparing => 'Start preparing',
        KitchenStatus.ready => 'Mark ready',
        KitchenStatus.served => 'Mark served',
        KitchenStatus.newOrder => 'Reopen',
      };

  Future<void> _advance(
      BuildContext context, WidgetRef ref, KitchenStatus next) async {
    try {
      await ref.read(kdsRepositoryProvider).setStatus(order.id, next);
      ref.invalidate(kdsOrdersProvider);
      ref.invalidate(kdsStatsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
