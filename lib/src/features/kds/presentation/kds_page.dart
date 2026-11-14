import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../../models/kds.dart';
import '../application/kds_alert_controller.dart';
import '../data/kds_repository.dart';
import 'kds_scheduled_view.dart';

/// Stage filter tabs. `null` == "All". The `served` slot is repurposed as the
/// History tab (it pulls from a date-bounded backend query, not the live board).
const _kdsStages = <KitchenStatus?>[
  null,
  KitchenStatus.newOrder,
  KitchenStatus.preparing,
  KitchenStatus.ready,
  KitchenStatus.served,
];

class KdsPage extends ConsumerStatefulWidget {
  const KdsPage({super.key});

  @override
  ConsumerState<KdsPage> createState() => _KdsPageState();
}

class _KdsPageState extends ConsumerState<KdsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab =
      TabController(length: _kdsStages.length, vsync: this)
        ..addListener(_onTabChanged);

  KitchenStatus? get _stage => _kdsStages[_tab.index];
  bool get _isHistory => _stage == KitchenStatus.served;

  void _onTabChanged() {
    if (!_tab.indexIsChanging) setState(() {});
  }

  @override
  void dispose() {
    _tab.removeListener(_onTabChanged);
    _tab.dispose();
    super.dispose();
  }

  Future<void> _bulkClear(String scope) async {
    final label = scope == 'olderThanToday'
        ? 'orders older than today'
        : 'all orders currently on the board';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear board?'),
        content: Text(
            'This moves $label to History. Nothing is deleted and tables are '
            'not changed.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final n = await ref.read(kdsRepositoryProvider).bulkClear(scope);
      await ref.read(kdsOrdersProvider.notifier).refresh();
      ref.invalidate(kdsStatsProvider);
      ref.invalidate(kdsHistoryProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cleared $n ${n == 1 ? 'order' : 'orders'}')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final orders = ref.watch(kdsOrdersProvider);
    final alert = ref.watch(kdsAlertControllerProvider);
    final all = orders.valueOrNull ?? const <KdsOrder>[];
    // The Scheduled (pre-orders) view is offered only to tenants entitled to the
    // pre-ordering module; otherwise the KDS is exactly the live board as before.
    final entitled = ref.watch(privateOrderingEntitledProvider);
    final isScheduled = entitled && ref.watch(kdsBoardModeProvider) == KdsBoardMode.scheduled;

    int countFor(KitchenStatus? stage) => stage == null
        ? all.length
        : all.where((o) => o.kitchenStatus == stage).length;

    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
            child: Row(
              children: [
                Expanded(
                    child: Text('Kitchen display',
                        style: AppTypography.display(size: 26))),
                IconButton(
                  onPressed: () =>
                      ref.read(kdsAlertControllerProvider.notifier).toggle(),
                  icon: Icon(alert.enabled
                      ? Icons.volume_up_rounded
                      : Icons.volume_off_rounded),
                  color: alert.enabled ? AppColors.brand600 : null,
                  tooltip: alert.enabled
                      ? 'Sound alerts on'
                      : 'Enable sound alerts',
                ),
                if (!isScheduled)
                  PopupMenuButton<String>(
                    tooltip: 'Clear board',
                    onSelected: _bulkClear,
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                          value: 'olderThanToday',
                          child: Text('Clear orders older than today')),
                      PopupMenuItem(
                          value: 'allActive',
                          child: Text('Clear entire board')),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.delete_sweep_outlined, size: 20),
                          SizedBox(width: 4),
                          Text('Clear'),
                          Icon(Icons.arrow_drop_down_rounded),
                        ],
                      ),
                    ),
                  ),
                IconButton(
                  onPressed: () {
                    if (isScheduled) {
                      final day = ref.read(kdsScheduledDateProvider);
                      ref.invalidate(kdsScheduledDayProvider(day));
                      ref.invalidate(
                          kdsScheduledCalendarProvider(ref.read(kdsScheduledMonthProvider)));
                    } else if (_isHistory) {
                      ref.invalidate(kdsHistoryProvider);
                    } else {
                      ref.read(kdsOrdersProvider.notifier).refresh();
                      ref.invalidate(kdsStatsProvider);
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Refresh',
                ),
              ],
            ),
          ),
          if (entitled)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<KdsBoardMode>(
                  showSelectedIcon: false,
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    textStyle: WidgetStatePropertyAll(
                        Theme.of(context).textTheme.labelLarge),
                  ),
                  segments: const [
                    ButtonSegment(
                      value: KdsBoardMode.live,
                      icon: Icon(Icons.bolt_rounded, size: 18),
                      label: Text('Live'),
                    ),
                    ButtonSegment(
                      value: KdsBoardMode.scheduled,
                      icon: Icon(Icons.event_note_rounded, size: 18),
                      label: Text('Scheduled'),
                    ),
                  ],
                  selected: {isScheduled ? KdsBoardMode.scheduled : KdsBoardMode.live},
                  onSelectionChanged: (s) => ref
                      .read(kdsBoardModeProvider.notifier)
                      .state = s.first,
                ),
              ),
            ),
          if (!isScheduled)
            TabBar(
              controller: _tab,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: AppColors.brand700,
              indicatorColor: AppColors.brand500,
              unselectedLabelColor: AppColors.charcoal500,
              tabs: [
                for (final stage in _kdsStages)
                  Tab(
                    text: stage == KitchenStatus.served
                        ? 'History'
                        : '${stage?.label ?? 'All'} ${countFor(stage)}',
                  ),
              ],
            ),
          if (!isScheduled && alert.alarmActive) _AlarmBanner(ref: ref),
          if (!isScheduled && !alert.enabled && !_isHistory)
            _SoundHintBanner(ref: ref),
          Expanded(
            child: isScheduled
                ? const KdsScheduledView()
                : _isHistory
                    ? const _HistoryView()
                    : _ActiveBoard(stage: _stage, orders: orders),
          ),
        ],
      ),
    );
  }
}

/// The live board for a single active stage (or All). Polls via [kdsOrdersProvider].
class _ActiveBoard extends ConsumerWidget {
  const _ActiveBoard({required this.stage, required this.orders});
  final KitchenStatus? stage;
  final AsyncValue<List<KdsOrder>> orders;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AsyncValueView<List<KdsOrder>>(
      value: orders,
      onRetry: () => ref.invalidate(kdsOrdersProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'All caught up',
        message: 'No active kitchen orders right now.',
        icon: Icons.restaurant_menu_rounded,
      ),
      data: (items) {
        final filtered = stage == null
            ? items
            : items
                .where((o) => o.kitchenStatus == stage)
                .toList(growable: false);
        if (filtered.isEmpty) {
          return EmptyState(
            title: 'Nothing ${stage?.label.toLowerCase() ?? ''}'.trim(),
            message: 'No orders in this stage right now.',
            icon: Icons.filter_list_rounded,
          );
        }
        return _TicketGrid(orders: filtered, readOnly: false);
      },
    );
  }
}

/// History view: pick a day, see that day's kitchen tickets (all statuses,
/// read-only). Served and cleared tickets are badged distinctly.
class _HistoryView extends ConsumerWidget {
  const _HistoryView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(kdsHistoryDateProvider);
    final history = ref.watch(kdsHistoryProvider(day));
    return Column(
      children: [
        _HistoryDateBar(day: day),
        Expanded(
          child: AsyncValueView<List<KdsOrder>>(
            value: history,
            onRetry: () => ref.invalidate(kdsHistoryProvider(day)),
            isEmpty: (d) => d.isEmpty,
            empty: EmptyState(
              title: 'No kitchen orders',
              message:
                  'Nothing was sent to the kitchen on ${Formatters.date(day)}.',
              icon: Icons.history_rounded,
            ),
            data: (items) => _TicketGrid(orders: items, readOnly: true),
          ),
        ),
      ],
    );
  }
}

/// Day selector for the History tab: ◀ / ▶ a day at a time, or tap to pick.
class _HistoryDateBar extends ConsumerWidget {
  const _HistoryDateBar({required this.day});
  final DateTime day;

  bool get _isToday {
    final now = DateTime.now();
    return day.year == now.year && day.month == now.month && day.day == now.day;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void setDay(DateTime d) => ref
        .read(kdsHistoryDateProvider.notifier)
        .state = DateTime(d.year, d.month, d.day);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        children: [
          IconButton(
            onPressed: () => setDay(day.subtract(const Duration(days: 1))),
            icon: const Icon(Icons.chevron_left_rounded),
            tooltip: 'Previous day',
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: day,
                  firstDate: DateTime(2020),
                  lastDate: DateTime.now(),
                );
                if (picked != null) setDay(picked);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  _isToday ? 'Today' : Formatters.date(day),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
            ),
          ),
          IconButton(
            onPressed:
                _isToday ? null : () => setDay(day.add(const Duration(days: 1))),
            icon: const Icon(Icons.chevron_right_rounded),
            tooltip: 'Next day',
          ),
        ],
      ),
    );
  }
}

/// Responsive grid of order tickets, shared by the live board and History.
class _TicketGrid extends StatelessWidget {
  const _TicketGrid({required this.orders, required this.readOnly});
  final List<KdsOrder> orders;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 320).floor().clamp(1, 4);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.85,
          ),
          itemCount: orders.length,
          itemBuilder: (_, i) =>
              _OrderTicket(order: orders[i], readOnly: readOnly),
        );
      },
    );
  }
}

/// Loud "new order" banner shown while the alert is ringing.
class _AlarmBanner extends StatelessWidget {
  const _AlarmBanner({required this.ref});
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.notifications_active_rounded,
              color: AppColors.danger),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('New order received',
                style: TextStyle(
                    fontWeight: FontWeight.w700, color: AppColors.danger)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () =>
                ref.read(kdsAlertControllerProvider.notifier).acknowledge(),
            child: const Text('Stop alert'),
          ),
        ],
      ),
    );
  }
}

/// Slim prompt nudging staff to arm sound (also unlocks web audio on tap).
class _SoundHintBanner extends StatelessWidget {
  const _SoundHintBanner({required this.ref});
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => ref.read(kdsAlertControllerProvider.notifier).enable(),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.cream100,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Row(
          children: [
            Icon(Icons.volume_off_rounded,
                size: 18, color: AppColors.charcoal500),
            SizedBox(width: 10),
            Expanded(
              child: Text('Tap to enable sound alerts for new orders',
                  style:
                      TextStyle(fontSize: 13, color: AppColors.charcoal600)),
            ),
            Icon(Icons.chevron_right_rounded, color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }
}

class _OrderTicket extends ConsumerWidget {
  const _OrderTicket({required this.order, this.readOnly = false});
  final KdsOrder order;
  final bool readOnly;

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
            padding: EdgeInsets.fromLTRB(14, readOnly ? 10 : 6, 8, readOnly ? 10 : 6),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(order.orderNumber,
                      style: AppTypography.mono(
                          size: 14, weight: FontWeight.w700, color: accent)),
                ),
                Text(order.isProgramme ? 'Meal programme' : order.orderType.label,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accent)),
                if (!readOnly)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => _clear(context, ref),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    color: AppColors.charcoal400,
                    tooltip: 'Clear from board',
                  ),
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
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _timeLabel(),
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400),
                  ),
                ),
                if (readOnly) _historyBadge(),
              ],
            ),
          ),
          if (!readOnly && next != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: () => _advance(context, ref, next),
                child: Text(order.isProgramme && next == KitchenStatus.served
                    ? 'Done for today'
                    : _actionLabel(next)),
              ),
            ),
        ],
      ),
    );
  }

  String _timeLabel() {
    if (order.isCleared) {
      return 'Cleared ${Formatters.time(order.kitchenClearedAt!)}';
    }
    final t = order.kitchenSentAt ?? order.createdAt;
    return 'Sent ${Formatters.time(t)}';
  }

  Widget _historyBadge() {
    final cleared = order.isCleared;
    final color = cleared ? AppColors.charcoal400 : AppColors.sage600;
    final label = cleared
        ? 'Cleared'
        : (order.kitchenStatus == KitchenStatus.served
            ? 'Served'
            : order.kitchenStatus.label);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700, color: color)),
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
                    style:
                        AppTypography.mono(size: 14, weight: FontWeight.w700)),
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
      await ref
          .read(kdsRepositoryProvider)
          .setStatus(order.id, next, source: order.source);
      await ref.read(kdsOrdersProvider.notifier).refresh();
      ref.invalidate(kdsStatsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear ticket?'),
        content: Text(order.isProgramme
            ? 'Remove this meal programme from the board for today? '
                'Serving meals is not affected.'
            : 'Remove this ticket from the board? It will still appear in History.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(kdsRepositoryProvider)
          .clearOrder(order.id, source: order.source);
      await ref.read(kdsOrdersProvider.notifier).refresh();
      ref.invalidate(kdsStatsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
