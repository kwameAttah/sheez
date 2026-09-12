import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/delivery.dart';
import '../../../models/driver.dart';
import '../../../models/enums.dart';
import '../../roles/data/roles_repository.dart';
import '../data/delivery_repository.dart';

class DeliveryPage extends ConsumerWidget {
  const DeliveryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Delivery', style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Orders'),
                  Tab(text: 'Zones'),
                  Tab(text: 'Drivers'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [_OrdersTab(), _ZonesTab(), _DriversTab()],
          ),
        ),
      ),
    );
  }
}

StatusTone _toneFor(DeliveryOrderStatus s) => switch (s) {
  DeliveryOrderStatus.pending => StatusTone.warning,
  DeliveryOrderStatus.confirmed => StatusTone.info,
  DeliveryOrderStatus.preparing => StatusTone.info,
  DeliveryOrderStatus.ready => StatusTone.brand,
  DeliveryOrderStatus.dispatched => StatusTone.brand,
  DeliveryOrderStatus.delivered => StatusTone.success,
  DeliveryOrderStatus.cancelled => StatusTone.danger,
};

/// Compact KPI strip above the orders list. Matches the order-tile visual
/// language (white card, cream border) rather than the taller dashboard
/// [StatCard], to stay light above a list.
class _StatsHeader extends StatelessWidget {
  const _StatsHeader({required this.stats});
  final DeliveryStats stats;

  @override
  Widget build(BuildContext context) {
    final items = <(String, String)>[
      ('Active', '${stats.active}'),
      ('Delivered', '${stats.delivered}'),
      ('Revenue', Formatters.money(stats.totalRevenue)),
      if (stats.avgDeliveryTime > 0)
        ('Avg time', '${stats.avgDeliveryTime.round()} min'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 10,
                  horizontal: 12,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.cream100),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(items[i].$2, style: AppTypography.display(size: 18)),
                    const SizedBox(height: 2),
                    Text(
                      items[i].$1,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.charcoal500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _OrdersTab extends ConsumerWidget {
  const _OrdersTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orders = ref.watch(deliveryOrdersProvider);
    final filter = ref.watch(deliveryStatusFilterProvider);
    final stats = ref.watch(deliveryStatsProvider);
    final canCreate = ref.watch(permissionsProvider).can('delivery.create');

    return Scaffold(
      floatingActionButton: canCreate
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/delivery/new'),
              icon: const Icon(Icons.add_rounded),
              label: const Text('New order'),
            )
          : null,
      body: Column(
        children: [
          stats.maybeWhen(
            data: (s) => _StatsHeader(stats: s),
            orElse: () => const SizedBox.shrink(),
          ),
          SizedBox(
            height: 50,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('All'),
                    selected: filter == null,
                    onSelected: (_) =>
                        ref.read(deliveryStatusFilterProvider.notifier).state =
                            null,
                  ),
                ),
                for (final s in DeliveryOrderStatus.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(s.label),
                      selected: filter == s,
                      onSelected: (_) =>
                          ref
                                  .read(deliveryStatusFilterProvider.notifier)
                                  .state =
                              s,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AsyncValueView<Paginated<DeliveryOrder>>(
              value: orders,
              onRetry: () => ref.invalidate(deliveryOrdersProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No delivery orders',
                message: 'Phone and online orders appear here.',
                icon: Icons.delivery_dining_outlined,
              ),
              data: (page) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _OrderTile(order: page.items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderTile extends ConsumerWidget {
  const _OrderTile({required this.order});
  final DeliveryOrder order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // What the customer typed into "Add a note for the kitchen" at checkout.
    final note = order.customerNotes?.trim() ?? '';
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _showSheet(context, ref),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cream100),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  order.orderNumber,
                  style: AppTypography.mono(size: 13, weight: FontWeight.w700),
                ),
                const SizedBox(width: 8),
                StatusChip(order.status.label, tone: _toneFor(order.status)),
                const Spacer(),
                MoneyText(order.total, size: 15),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              order.customer?.name ?? 'Walk-in',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              order.deliveryAddress,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.charcoal500,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${order.channel.label} · ${Formatters.smartDate(order.createdAt)}'
              '${order.driver != null ? ' · ${order.driver!.name}' : ''}',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.charcoal400,
              ),
            ),
            // One line only — enough to see THAT there are instructions and
            // roughly what they are; the sheet shows the whole thing.
            if (note.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(
                    Icons.sticky_note_2_outlined,
                    size: 14,
                    color: AppColors.warning,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      note.replaceAll('\n', ' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.charcoal500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showSheet(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _OrderSheet(order: order),
    );
  }
}

class _OrderSheet extends ConsumerWidget {
  const _OrderSheet({required this.order});
  final DeliveryOrder order;

  // Forward-only lifecycle (mirrors the server guard): the sheet only offers
  // statuses that come AFTER the order's current one, plus Cancel.
  static const _lifecycle = [
    DeliveryOrderStatus.pending,
    DeliveryOrderStatus.confirmed,
    DeliveryOrderStatus.preparing,
    DeliveryOrderStatus.ready,
    DeliveryOrderStatus.dispatched,
    DeliveryOrderStatus.delivered,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final drivers = ref.watch(driversProvider);
    final note = order.customerNotes?.trim() ?? '';
    final isTerminal =
        order.status == DeliveryOrderStatus.delivered ||
        order.status == DeliveryOrderStatus.cancelled;
    final curIdx = _lifecycle.indexOf(order.status);
    final nextStatuses = (curIdx < 0 || isTerminal)
        ? const <DeliveryOrderStatus>[]
        : _lifecycle.sublist(curIdx + 1);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  order.orderNumber,
                  style: AppTypography.display(size: 22),
                ),
              ),
              StatusChip(order.status.label, tone: _toneFor(order.status)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${order.customer?.name ?? 'Walk-in'} · ${order.deliveryAddress}',
            style: const TextStyle(color: AppColors.charcoal500),
          ),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 12),
            _CustomerNoteCard(note: note),
          ],
          const Divider(height: 28),
          for (final item in order.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Text(
                    '${item.quantity.toStringAsFixed(0)}× ',
                    style: AppTypography.mono(size: 14),
                  ),
                  Expanded(child: Text(item.productName)),
                  MoneyText(item.total, size: 13, weight: FontWeight.w500),
                ],
              ),
            ),
          const Divider(height: 28),
          _row('Subtotal', order.subtotal),
          _row('Delivery fee', order.deliveryFee),
          _row('Total', order.total, bold: true),
          const SizedBox(height: 20),
          Text('Update status', style: AppTypography.display(size: 16)),
          const SizedBox(height: 8),
          if (isTerminal)
            Text(
              'This order is ${order.status.label.toLowerCase()}.',
              style: const TextStyle(color: AppColors.charcoal500),
            )
          else
            Wrap(
              spacing: 8,
              children: [
                for (final s in nextStatuses)
                  ActionChip(
                    label: Text(s.label),
                    onPressed: () => _setStatus(context, ref, s),
                  ),
                ActionChip(
                  label: const Text('Cancel order'),
                  onPressed: () =>
                      _setStatus(context, ref, DeliveryOrderStatus.cancelled),
                ),
              ],
            ),
          if (!isTerminal) ...[
            const SizedBox(height: 16),
            Text('Assign driver', style: AppTypography.display(size: 16)),
            const SizedBox(height: 8),
            drivers.maybeWhen(
              data: (list) => Wrap(
                spacing: 8,
                children: [
                  for (final d in list.where((d) => d.isActive))
                    ActionChip(
                      avatar: const Icon(
                        Icons.delivery_dining_rounded,
                        size: 18,
                      ),
                      label: Text(d.name),
                      onPressed: () => _assign(context, ref, d.id),
                    ),
                ],
              ),
              orElse: () => const SizedBox.shrink(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(String label, double amount, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
        MoneyText(amount, size: bold ? 16 : 13),
      ],
    ),
  );

  Future<void> _setStatus(
    BuildContext context,
    WidgetRef ref,
    DeliveryOrderStatus s,
  ) async {
    try {
      await ref.read(deliveryRepositoryProvider).setStatus(order.id, s);
      ref.invalidate(deliveryOrdersProvider);
      ref.invalidate(deliveryStatsProvider);
      if (context.mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _assign(
    BuildContext context,
    WidgetRef ref,
    String driverId,
  ) async {
    try {
      await ref
          .read(deliveryRepositoryProvider)
          .assignDriver(order.id, driverId);
      ref.invalidate(deliveryOrdersProvider);
      ref.invalidate(deliveryStatsProvider);
      if (context.mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

/// The note the customer left at checkout ("Add a note for the kitchen" on the
/// storefront, the Notes box on a staff-created order). Styled like the POS
/// Online Orders settle sheet so the same instruction reads the same wherever
/// staff meet it. [SelectableText] because the usual next step is copying it
/// into a message to the kitchen or the rider.
class _CustomerNoteCard extends StatelessWidget {
  const _CustomerNoteCard({required this.note});

  final String note;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.sticky_note_2_outlined,
            size: 18,
            color: AppColors.warning,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Customer note',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: AppColors.charcoal500,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  note,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.3,
                    color: AppColors.charcoal800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ZonesTab extends ConsumerWidget {
  const _ZonesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zones = ref.watch(deliveryZonesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openZoneDialog(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Zone'),
      ),
      body: AsyncValueView<List<DeliveryZone>>(
        value: zones,
        onRetry: () => ref.invalidate(deliveryZonesProvider),
        isEmpty: (d) => d.isEmpty,
        empty: const EmptyState(
          title: 'No delivery zones',
          message: 'Define zones to set delivery fees and minimums.',
          icon: Icons.map_outlined,
        ),
        data: (items) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final z = items[i];
            return ListTile(
              onTap: () => _openZoneDialog(context, ref, existing: z),
              tileColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.cream100),
              ),
              title: Text(
                z.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '~${z.estimatedTime} min · min ${Formatters.money(z.minOrderAmount)}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  MoneyText(z.deliveryFee, size: 14),
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: AppColors.danger,
                    ),
                    onPressed: () async {
                      try {
                        await ref
                            .read(deliveryRepositoryProvider)
                            .deleteZone(z.id);
                        ref.invalidate(deliveryZonesProvider);
                      } on ApiException catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text(e.message)));
                        }
                      }
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openZoneDialog(
    BuildContext context,
    WidgetRef ref, {
    DeliveryZone? existing,
  }) async {
    String plain(double n) =>
        n == n.truncateToDouble() ? n.toInt().toString() : n.toString();
    final editing = existing != null;
    final name = TextEditingController(text: existing?.name ?? '');
    final fee = TextEditingController(
        text: existing != null ? plain(existing.deliveryFee) : '0');
    final minOrder = TextEditingController(
        text: existing != null ? plain(existing.minOrderAmount) : '0');
    final time = TextEditingController(text: '${existing?.estimatedTime ?? 30}');
    final areas = TextEditingController(text: existing?.areas.join(', ') ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(editing ? 'Edit zone' : 'New zone'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: fee,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Delivery fee'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: minOrder,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Min order'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: time,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Est. time (min)'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: areas,
                decoration: const InputDecoration(
                  labelText: 'Areas',
                  helperText: 'Comma-separated, e.g. East Legon, Adenta',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(editing ? 'Save' : 'Create'),
          ),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    final repo = ref.read(deliveryRepositoryProvider);
    final parsedAreas = areas.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    try {
      if (existing != null) {
        await repo.updateZone(
          existing.id,
          name: name.text.trim(),
          deliveryFee: double.tryParse(fee.text.trim()) ?? 0,
          minOrderAmount: double.tryParse(minOrder.text.trim()) ?? 0,
          estimatedTime: int.tryParse(time.text.trim()) ?? 30,
          areas: parsedAreas,
        );
      } else {
        await repo.createZone(
          name: name.text.trim(),
          deliveryFee: double.tryParse(fee.text.trim()) ?? 0,
          minOrderAmount: double.tryParse(minOrder.text.trim()) ?? 0,
          estimatedTime: int.tryParse(time.text.trim()) ?? 30,
          areas: parsedAreas,
        );
      }
      ref.invalidate(deliveryZonesProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

class _DriversTab extends ConsumerWidget {
  const _DriversTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final drivers = ref.watch(driversProvider);
    return AsyncValueView<List<Driver>>(
      value: drivers,
      onRetry: () => ref.invalidate(driversProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'No drivers',
        message: 'Driver accounts appear here once added in user management.',
        icon: Icons.two_wheeler_outlined,
      ),
      data: (items) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final d = items[i];
          final tone = switch (d.status) {
            DriverStatus.available => StatusTone.success,
            DriverStatus.onDelivery => StatusTone.brand,
            DriverStatus.offline => StatusTone.neutral,
          };
          return ListTile(
            tileColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: AppColors.cream100),
            ),
            leading: CircleAvatar(
              backgroundColor: AppColors.brand50,
              child: Text(
                d.name.isNotEmpty ? d.name[0].toUpperCase() : '?',
                style: const TextStyle(
                  color: AppColors.brand700,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            title: Text(
              d.name,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text('${d.totalDeliveries} deliveries'),
            trailing: StatusChip(d.status.label, tone: tone),
          );
        },
      ),
    );
  }
}
