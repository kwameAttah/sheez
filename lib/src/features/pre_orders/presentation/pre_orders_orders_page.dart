import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../delivery/data/delivery_repository.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';

/// Pre-Orders → Orders (by day). Faithful Flutter port of the React
/// `PrivateOrdersCalendarPage`: pre-orders grouped by the day the food is for,
/// with month/date/link filters, client-side customer/status/payment filters
/// (incl. a synthetic "Overdue"), an overdue banner, and per-order actions
/// (advance status, collect pay-later, staff-cancel + refund, refund retry /
/// mark-manual). The duplicate-week tool lives on the Menus page, so it is not
/// duplicated here.

// The forward-only fulfilment lifecycle (matches the server guard). CANCELLED
// is terminal and off this flow.
const _statusFlow = <String>[
  'PENDING',
  'CONFIRMED',
  'PREPARING',
  'READY',
  'DISPATCHED',
  'DELIVERED',
];

/// Query key for [_ordersProvider]. A specific [date] takes precedence over the
/// [month] view (mirrors the React query).
typedef _OrdersQuery = ({String month, String? linkId, String? date});

/// Orders-by-day fetch. Kept in the page (not the shared data layer) because it
/// is driven by this screen's local filter state. Uses the shared
/// `preOrdersRepositoryProvider.listOrders`.
final _ordersProvider = FutureProvider.autoDispose
    .family<PrivateOrdersResult, _OrdersQuery>((ref, q) {
  return ref.watch(preOrdersRepositoryProvider).listOrders(
        month: q.date == null ? q.month : null,
        date: q.date,
        linkId: q.linkId,
      );
});

String _pad2(int v) => v.toString().padLeft(2, '0');

// Today in UTC as YYYY-MM-DD (matches the React `new Date().toISOString()`).
String _todayIso() {
  final n = DateTime.now().toUtc();
  return '${n.year.toString().padLeft(4, '0')}-${_pad2(n.month)}-${_pad2(n.day)}';
}

String _currentMonth() {
  final n = DateTime.now().toUtc();
  return '${n.year.toString().padLeft(4, '0')}-${_pad2(n.month)}';
}

// Shift a `YYYY-MM` string by [delta] months. `DateTime.utc` normalises month
// under/overflow across year boundaries (matches the React UTC math).
String _shiftMonth(String month, int delta) {
  final p = month.split('-');
  final d = DateTime.utc(int.parse(p[0]), int.parse(p[1]) - 1 + delta, 1);
  return '${d.year.toString().padLeft(4, '0')}-${_pad2(d.month)}';
}

String _monthLabel(String month) {
  final p = month.split('-');
  return DateFormat('MMMM y').format(DateTime(int.parse(p[0]), int.parse(p[1])));
}

// "Wednesday 15 July" for a YYYY-MM-DD day. Parsed as a bare local date so the
// calendar day never shifts across time zones.
String _dayLabel(String date) =>
    DateFormat('EEEE d MMMM').format(DateTime.parse('${date}T00:00:00'));

// A pre-order whose day has passed without being delivered or cancelled.
bool _isOverdue(PrivateOrderSummary o) =>
    o.deliveryDate != null &&
    o.deliveryDate!.compareTo(_todayIso()) < 0 &&
    o.status != 'DELIVERED' &&
    o.status != 'CANCELLED';

StatusTone _statusTone(String wire) => switch (wire) {
      'CONFIRMED' => StatusTone.info,
      'PREPARING' => StatusTone.warning,
      'READY' => StatusTone.brand,
      'DISPATCHED' => StatusTone.info,
      'DELIVERED' => StatusTone.success,
      'CANCELLED' => StatusTone.danger,
      _ => StatusTone.neutral, // PENDING (+ anything unexpected)
    };

String _statusLabel(String wire) => DeliveryOrderStatus.fromWire(wire).label;

/// A day group after the client-side filters have been applied; counts/amount
/// are re-derived from the surviving orders (mirrors the React memo).
typedef _FilteredDay = ({
  String date,
  List<PrivateOrderSummary> orders,
  int active,
  int cancelled,
  num amount,
});

class PreOrdersOrdersPage extends ConsumerStatefulWidget {
  const PreOrdersOrdersPage({super.key});

  @override
  ConsumerState<PreOrdersOrdersPage> createState() =>
      _PreOrdersOrdersPageState();
}

class _PreOrdersOrdersPageState extends ConsumerState<PreOrdersOrdersPage> {
  String _month = _currentMonth();
  String? _linkId; // null == all links
  String _dateFilter = ''; // YYYY-MM-DD; empty == month view
  String _customerSearch = '';
  String _statusFilter = ''; // '' | 'OVERDUE' | a DeliveryOrderStatus wire
  String _paymentFilter = ''; // '' | 'PAID' | 'PAY_LATER' | 'REFUND_PENDING'

  final _searchCtrl = TextEditingController();

  // ---- multi-select / bulk actions ----
  // Ids of selected pre-orders. Scoped to the current dataset (month/date/link);
  // cleared whenever that query changes (see [_changeDataset]) or after a bulk
  // run. Soft client-side filters (search/status/payment) keep the selection.
  final Set<String> _selected = <String>{};
  bool _bulkRunning = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  _OrdersQuery get _query =>
      (month: _month, linkId: _linkId, date: _dateFilter.isEmpty ? null : _dateFilter);

  bool get _hasClientFilter =>
      _customerSearch.trim().isNotEmpty ||
      _statusFilter.isNotEmpty ||
      _paymentFilter.isNotEmpty;

  void _refresh() => ref.invalidate(_ordersProvider);

  Future<void> _pullRefresh() async {
    ref.invalidate(_ordersProvider);
    try {
      await ref.read(_ordersProvider(_query).future);
    } catch (_) {
      // Surfaced by the inline error state; keep the indicator from hanging.
    }
  }

  // Month / date / link change the fetched dataset, so the selection (which is
  // scoped to the current dataset) is cleared alongside the filter change.
  void _changeDataset(VoidCallback apply) {
    setState(() {
      apply();
      _selected.clear();
    });
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.danger : null,
      ),
    );
  }

  // ---- selection ----
  void _toggleOne(String id, bool? selected) {
    setState(() {
      if (selected ?? false) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
  }

  // Tri-state for a day-group header: all / none / some of the day selected.
  bool? _dayCheckState(_FilteredDay day) {
    if (day.orders.isEmpty) return false;
    var sel = 0;
    for (final o in day.orders) {
      if (_selected.contains(o.id)) sel++;
    }
    if (sel == 0) return false;
    if (sel == day.orders.length) return true;
    return null;
  }

  // Select the whole day when any are unselected; clear it when all are selected.
  void _toggleDay(_FilteredDay day) {
    final ids = day.orders.map((o) => o.id).toList();
    final allSelected = ids.every(_selected.contains);
    setState(() {
      if (allSelected) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  void _clearSelection() => setState(() => _selected.clear());

  // ---- bulk actions ----
  // Resolve the current selection to order objects from the freshest fetched
  // data (ids that no longer resolve — e.g. removed by a refetch — are dropped).
  List<PrivateOrderSummary> _selectedOrders() {
    final data = ref.read(_ordersProvider(_query)).valueOrNull;
    if (data == null) return const [];
    return [
      for (final d in data.days)
        for (final o in d.orders)
          if (_selected.contains(o.id)) o,
    ];
  }

  // A bulk "set status" only succeeds where it advances an active order (the
  // server enforces the same forward-only rule); terminal + same/backwards
  // targets are skipped client-side so the batch doesn't fail on them.
  bool _canSetStatus(PrivateOrderSummary o, DeliveryOrderStatus target) {
    if (o.status == 'CANCELLED' || o.status == 'DELIVERED') return false;
    final cur = _statusFlow.indexOf(o.status);
    final tgt = _statusFlow.indexOf(target.wire);
    return cur >= 0 && tgt > cur;
  }

  // Pay-later collection: mirrors the per-order "Mark paid" gate.
  bool _canMarkPaid(PrivateOrderSummary o) =>
      o.status != 'CANCELLED' && o.paymentStatus == 'PENDING';

  Future<void> _bulkSetStatus(DeliveryOrderStatus status) => _runBulk(
        verb: 'set to ${status.label}',
        applicable: (o) => _canSetStatus(o, status),
        action: (o) =>
            ref.read(deliveryRepositoryProvider).setStatus(o.id, status),
      );

  Future<void> _bulkMarkPaid() => _runBulk(
        verb: 'marked paid',
        applicable: _canMarkPaid,
        action: (o) => ref
            .read(deliveryRepositoryProvider)
            .recordPayment(o.id, amountPaid: o.total),
      );

  // Applies [action] to every applicable selected order sequentially, counting
  // successes/failures without aborting the batch on a single error, then
  // refetches, clears the selection and reports the outcome.
  Future<void> _runBulk({
    required String verb,
    required bool Function(PrivateOrderSummary) applicable,
    required Future<void> Function(PrivateOrderSummary) action,
  }) async {
    if (_bulkRunning) return;
    final targets = _selectedOrders();
    final todo = targets.where(applicable).toList();
    final skipped = targets.length - todo.length;

    if (todo.isEmpty) {
      _snack('No selected orders can be $verb.', error: true);
      return;
    }

    setState(() => _bulkRunning = true);
    var ok = 0;
    var failed = 0;
    for (final o in todo) {
      try {
        await action(o);
        ok++;
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    ref.invalidate(_ordersProvider);
    setState(() {
      _bulkRunning = false;
      _selected.clear();
    });
    final parts = <String>[
      '$ok order${ok == 1 ? '' : 's'} $verb',
      if (skipped > 0) '$skipped skipped',
      if (failed > 0) '$failed failed',
    ];
    _snack(parts.join(' · '), error: failed > 0);
  }

  bool _matchesPayment(PrivateOrderSummary o) {
    switch (_paymentFilter) {
      case 'PAID':
        return o.paymentStatus == 'COMPLETED';
      case 'PAY_LATER':
        return o.paymentStatus == 'PENDING' && o.status != 'CANCELLED';
      case 'REFUND_PENDING':
        return o.refundStatus == 'REFUND_PENDING';
      default:
        return true;
    }
  }

  List<_FilteredDay> _filterDays(PrivateOrdersResult data) {
    final search = _customerSearch.trim().toLowerCase();
    if (!_hasClientFilter) {
      return [
        for (final d in data.days)
          (
            date: d.date,
            orders: d.orders,
            active: d.active,
            cancelled: d.cancelled,
            amount: d.amount,
          ),
      ];
    }
    final out = <_FilteredDay>[];
    for (final day in data.days) {
      final orders = day.orders.where((o) {
        if (search.isNotEmpty) {
          final name = (o.customer.name ?? '').toLowerCase();
          final phone = (o.customer.phone ?? '').toLowerCase();
          if (!name.contains(search) && !phone.contains(search)) return false;
        }
        if (_statusFilter == 'OVERDUE') {
          if (!_isOverdue(o)) return false;
        } else if (_statusFilter.isNotEmpty && o.status != _statusFilter) {
          return false;
        }
        return _matchesPayment(o);
      }).toList();
      if (orders.isEmpty) continue;
      out.add((
        date: day.date,
        orders: orders,
        active: orders
            .where((o) => o.status != 'CANCELLED' && o.status != 'DELIVERED')
            .length,
        cancelled: orders.where((o) => o.status == 'CANCELLED').length,
        amount: orders
            .where((o) => o.status != 'CANCELLED')
            .fold<num>(0, (s, o) => s + o.total),
      ));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final ordersAsync = ref.watch(_ordersProvider(_query));
    final data = ordersAsync.valueOrNull;
    final filteredDays = data == null ? const <_FilteredDay>[] : _filterDays(data);

    final monthOrders =
        filteredDays.fold<int>(0, (s, d) => s + d.orders.length);
    final monthAmount = filteredDays.fold<num>(0, (s, d) => s + d.amount);
    final overdueTotal = data == null
        ? 0
        : data.days
            .fold<int>(0, (s, d) => s + d.orders.where(_isOverdue).length);

    // Selected orders resolved against the full (unfiltered) dataset, so a
    // selection kept across a soft client-side filter still drives the bar.
    final selectedOrders = <PrivateOrderSummary>[
      if (data != null)
        for (final d in data.days)
          for (final o in d.orders)
            if (_selected.contains(o.id)) o,
    ];

    return Scaffold(
      bottomNavigationBar:
          selectedOrders.isEmpty ? null : _bulkBar(selectedOrders),
      body: RefreshIndicator(
        onRefresh: _pullRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          children: [
            Text('Pre-Orders', style: AppTypography.display(size: 26)),
            const SizedBox(height: 2),
            const Text(
              'Grouped by the day the food is for',
              style: TextStyle(color: AppColors.charcoal500),
            ),
            const SizedBox(height: 16),
            _filterBar(),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                '$monthOrders order(s) · ${Formatters.money(monthAmount)} expected',
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
              ),
            ),
            if (overdueTotal > 0 && _statusFilter != 'OVERDUE') ...[
              const SizedBox(height: 12),
              _overdueBanner(overdueTotal),
            ],
            const SizedBox(height: 12),
            ..._ordersSection(ordersAsync, filteredDays),
          ],
        ),
      ),
    );
  }

  // ---- filter bar ----

  Widget _filterBar() {
    final links = ref.watch(preOrdersLinksProvider).valueOrNull ?? const [];
    // Guard against a stale selection after links reload.
    final linkValue = links.any((l) => l.id == _linkId) ? _linkId : null;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _monthSelector(),
        _dateFilterControl(),
        _dropdown<String?>(
          value: linkValue,
          onChanged: (v) => _changeDataset(() => _linkId = v),
          items: [
            const DropdownMenuItem(value: null, child: Text('All links')),
            for (final l in links)
              DropdownMenuItem(value: l.id, child: Text(l.name)),
          ],
        ),
        _searchField(),
        _dropdown<String>(
          value: _statusFilter,
          onChanged: (v) => setState(() => _statusFilter = v ?? ''),
          items: [
            const DropdownMenuItem(value: '', child: Text('All statuses')),
            const DropdownMenuItem(
                value: 'OVERDUE', child: Text('⚠ Overdue')),
            for (final s in DeliveryOrderStatus.values)
              DropdownMenuItem(value: s.wire, child: Text(s.label)),
          ],
        ),
        _dropdown<String>(
          value: _paymentFilter,
          onChanged: (v) => setState(() => _paymentFilter = v ?? ''),
          items: const [
            DropdownMenuItem(value: '', child: Text('All payments')),
            DropdownMenuItem(value: 'PAID', child: Text('Paid')),
            DropdownMenuItem(value: 'PAY_LATER', child: Text('Pay later')),
            DropdownMenuItem(
                value: 'REFUND_PENDING', child: Text('Refund pending')),
          ],
        ),
      ],
    );
  }

  Widget _shell({required Widget child, EdgeInsetsGeometry? padding}) =>
      Container(
        padding: padding ?? const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.cream100),
        ),
        child: child,
      );

  Widget _dropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) =>
      _shell(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            items: items,
            onChanged: onChanged,
            isDense: true,
            borderRadius: BorderRadius.circular(12),
            style: const TextStyle(fontSize: 14, color: AppColors.charcoal900),
          ),
        ),
      );

  Widget _monthSelector() {
    final disabled = _dateFilter.isNotEmpty;
    return Opacity(
      opacity: disabled ? 0.4 : 1,
      child: IgnorePointer(
        ignoring: disabled,
        child: _shell(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                onPressed: () =>
                    _changeDataset(() => _month = _shiftMonth(_month, -1)),
                icon: const Icon(Icons.chevron_left_rounded),
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(),
                visualDensity: VisualDensity.compact,
                tooltip: 'Previous month',
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  _monthLabel(_month),
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
              IconButton(
                onPressed: () =>
                    _changeDataset(() => _month = _shiftMonth(_month, 1)),
                icon: const Icon(Icons.chevron_right_rounded),
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(),
                visualDensity: VisualDensity.compact,
                tooltip: 'Next month',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dateFilterControl() => _shell(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _pickDate,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.event_rounded,
                        size: 16, color: AppColors.charcoal500),
                    const SizedBox(width: 6),
                    Text(
                      _dateFilter.isEmpty ? 'Any date' : _dateFilter,
                      style: const TextStyle(fontSize: 14),
                    ),
                  ],
                ),
              ),
            ),
            if (_dateFilter.isNotEmpty)
              IconButton(
                onPressed: () => _changeDataset(() => _dateFilter = ''),
                icon: const Icon(Icons.close_rounded, size: 16),
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(),
                visualDensity: VisualDensity.compact,
                tooltip: 'Clear date',
              ),
          ],
        ),
      );

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final initial =
        _dateFilter.isEmpty ? now : (DateTime.tryParse(_dateFilter) ?? now);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 2),
    );
    if (picked != null) {
      final iso =
          '${picked.year.toString().padLeft(4, '0')}-${_pad2(picked.month)}-${_pad2(picked.day)}';
      _changeDataset(() => _dateFilter = iso);
    }
  }

  Widget _searchField() => SizedBox(
        width: 220,
        child: TextField(
          controller: _searchCtrl,
          onChanged: (v) => setState(() => _customerSearch = v),
          textInputAction: TextInputAction.search,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            hintText: 'Name or phone…',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: AppColors.cream100),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: AppColors.cream100),
            ),
          ),
        ),
      );

  // ---- overdue banner ----

  Widget _overdueBanner(int overdueTotal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFF8E3E3),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x33C23B3B)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '⚠ $overdueTotal pre-order${overdueTotal > 1 ? 's' : ''} '
                'past the delivery day and not fulfilled or cancelled.',
                style: const TextStyle(
                    color: AppColors.danger, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(
              onPressed: () => setState(() => _statusFilter = 'OVERDUE'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.danger,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Show overdue'),
            ),
          ],
        ),
      );

  // ---- bulk-action bar ----

  static const _barBtnText =
      TextStyle(fontSize: 13, fontWeight: FontWeight.w600);

  // Pinned bottom bar shown while a selection is active. Buttons that can't act
  // on any selected order are disabled; a fuller target list lives in the
  // "Set status" menu. Actions reflow (Wrap) so the bar stays usable on phones.
  Widget _bulkBar(List<PrivateOrderSummary> selected) {
    final running = _bulkRunning;
    final anyConfirmable =
        selected.any((o) => _canSetStatus(o, DeliveryOrderStatus.confirmed));
    final anyPayable = selected.any(_canMarkPaid);

    return Material(
      elevation: 8,
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.cream100)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.brand50,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${selected.length} selected',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.brand700),
                    ),
                  ),
                  const Spacer(),
                  if (running)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    TextButton.icon(
                      onPressed: _clearSelection,
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('Clear'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.charcoal500,
                        textStyle: _barBtnText,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: (running || !anyConfirmable)
                        ? null
                        : () => _bulkSetStatus(DeliveryOrderStatus.confirmed),
                    icon: const Icon(Icons.check_rounded, size: 16),
                    label: const Text('Confirm'),
                    style: FilledButton.styleFrom(
                      textStyle: _barBtnText,
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  _bulkStatusMenu(running),
                  OutlinedButton.icon(
                    onPressed: (running || !anyPayable) ? null : _bulkMarkPaid,
                    icon: const Icon(Icons.payments_outlined, size: 16),
                    label: const Text('Mark paid'),
                    style: OutlinedButton.styleFrom(
                      textStyle: _barBtnText,
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bulkStatusMenu(bool running) {
    const options = <DeliveryOrderStatus>[
      DeliveryOrderStatus.confirmed,
      DeliveryOrderStatus.preparing,
      DeliveryOrderStatus.ready,
      DeliveryOrderStatus.dispatched,
      DeliveryOrderStatus.delivered,
    ];
    return PopupMenuButton<DeliveryOrderStatus>(
      enabled: !running,
      tooltip: 'Set status for selected',
      onSelected: _bulkSetStatus,
      itemBuilder: (_) => [
        for (final s in options)
          PopupMenuItem<DeliveryOrderStatus>(
            value: s,
            child: Text('→ ${s.label}'),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: running ? AppColors.charcoal200 : AppColors.charcoal300,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Set status',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: running ? AppColors.charcoal300 : AppColors.charcoal900,
              ),
            ),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 18,
              color: running ? AppColors.charcoal300 : AppColors.charcoal700,
            ),
          ],
        ),
      ),
    );
  }

  // ---- orders section ----

  List<Widget> _ordersSection(
    AsyncValue<PrivateOrdersResult> ordersAsync,
    List<_FilteredDay> filteredDays,
  ) {
    if (ordersAsync.isLoading && !ordersAsync.hasValue) {
      return [
        const SkeletonList(items: 4, padding: EdgeInsets.zero),
      ];
    }
    if (ordersAsync.hasError && !ordersAsync.hasValue) {
      final err = ordersAsync.error;
      final message = err is ApiException
          ? err.message
          : "We couldn't load pre-orders right now.";
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Column(
            children: [
              const Icon(Icons.error_outline_rounded,
                  size: 40, color: AppColors.danger),
              const SizedBox(height: 12),
              Text(message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.charcoal700)),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      ];
    }
    if (filteredDays.isEmpty) {
      final message = _hasClientFilter
          ? 'No pre-orders match the current filters.'
          : 'No pre-orders for ${_dateFilter.isNotEmpty ? _dateFilter : _monthLabel(_month)}.';
      return [
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
          child: SizedBox(
            width: double.infinity,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal500),
            ),
          ),
        ),
      ];
    }
    return [
      for (final day in filteredDays) ...[
        _dayCard(day),
        const SizedBox(height: 12),
      ],
    ];
  }

  Widget _dayCard(_FilteredDay day) {
    final overdue = day.orders.where(_isOverdue).length;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 28,
                child: Checkbox(
                  tristate: true,
                  value: _dayCheckState(day),
                  onChanged: _bulkRunning ? null : (_) => _toggleDay(day),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              Expanded(
                child: Text(_dayLabel(day.date),
                    style: AppTypography.display(size: 18)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (overdue > 0)
                        TextSpan(
                          text: '$overdue overdue · ',
                          style: const TextStyle(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w700),
                        ),
                      TextSpan(text: '${day.active} active'),
                      if (day.cancelled > 0)
                        TextSpan(text: ' · ${day.cancelled} cancelled'),
                      TextSpan(text: ' · ${Formatters.money(day.amount)}'),
                    ],
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < day.orders.length; i++) ...[
            if (i > 0)
              const Divider(height: 1, thickness: 1, color: AppColors.cream100),
            _OrderRow(
              key: ValueKey(day.orders[i].id),
              order: day.orders[i],
              onChanged: _refresh,
              selected: _selected.contains(day.orders[i].id),
              selectionBusy: _bulkRunning,
              onSelectChanged: (v) => _toggleOne(day.orders[i].id, v),
            ),
          ],
        ],
      ),
    );
  }
}

/// One pre-order line with its inline actions. Stateful so the two-step
/// "Mark paid" and the cancel/refund panel keep their local UI state.
class _OrderRow extends ConsumerStatefulWidget {
  const _OrderRow({
    super.key,
    required this.order,
    required this.onChanged,
    required this.selected,
    required this.selectionBusy,
    required this.onSelectChanged,
  });

  final PrivateOrderSummary order;
  final VoidCallback onChanged;

  /// Whether this row is part of the current bulk selection.
  final bool selected;

  /// Locks the checkbox while a bulk run is in flight.
  final bool selectionBusy;
  final ValueChanged<bool?> onSelectChanged;

  @override
  ConsumerState<_OrderRow> createState() => _OrderRowState();
}

class _OrderRowState extends ConsumerState<_OrderRow> {
  static const _btnText = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
  static const _btnPad = EdgeInsets.symmetric(horizontal: 12, vertical: 8);

  bool _working = false;
  bool _confirmPaid = false;
  bool _confirmCancel = false;
  int _refundPct = 100;
  // Issue store credit (full amount paid) instead of a cash Paystack refund.
  bool _asStoreCredit = false;
  final _pctCtrl = TextEditingController(text: '100');

  @override
  void dispose() {
    _pctCtrl.dispose();
    super.dispose();
  }

  DeliveryRepository get _delivery => ref.read(deliveryRepositoryProvider);
  PreOrdersRepository get _preOrders => ref.read(preOrdersRepositoryProvider);

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.danger : null,
      ),
    );
  }

  void _err(Object e, String fallback) {
    final msg = e is ApiException && e.message.isNotEmpty ? e.message : fallback;
    _snack(msg, error: true);
  }

  Future<void> _advance(String nextWire) async {
    setState(() => _working = true);
    try {
      await _delivery.setStatus(
          widget.order.id, DeliveryOrderStatus.fromWire(nextWire));
      widget.onChanged();
    } catch (e) {
      _err(e, 'Could not update status');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  // Pay-later collection: pre-orders never reach the cashier's Online Orders
  // tab, so the register settle flow doesn't apply — collect the full total.
  Future<void> _markPaid() async {
    setState(() => _working = true);
    try {
      await _delivery.recordPayment(widget.order.id,
          amountPaid: widget.order.total, method: 'CASH');
      _snack('${widget.order.orderNumber} marked as paid');
      if (mounted) setState(() => _confirmPaid = false);
      widget.onChanged();
    } catch (e) {
      _err(e, 'Could not record payment');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _retryRefund() async {
    setState(() => _working = true);
    try {
      final refunded = await _preOrders.retryRefund(widget.order.id);
      _snack(
        refunded
            ? 'Refund sent via Paystack'
            : 'Refund failed again — still pending',
        error: !refunded,
      );
      widget.onChanged();
    } catch (e) {
      _err(e, 'Refund retry failed');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _markManual() async {
    setState(() => _working = true);
    try {
      await _preOrders.markManualRefund(widget.order.id);
      _snack('Marked as refunded manually');
      widget.onChanged();
    } catch (e) {
      _err(e, 'Could not mark refund');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  // Staff cancel: outside the customer policy windows. Staff pick the refund %
  // of the amount actually paid; the Paystack refund runs server-side.
  Future<void> _cancel() async {
    final isPaid = widget.order.paymentStatus == 'COMPLETED';
    setState(() => _working = true);
    try {
      final res = await _preOrders.cancelOrder(
        widget.order.id,
        refundPct: isPaid ? _refundPct : 0,
        storeCredit: isPaid && _asStoreCredit,
      );
      if (res.storeCreditAmount > 0) {
        _snack(
          '${widget.order.orderNumber} cancelled — ${Formatters.money(res.storeCreditAmount)} added as store credit',
        );
      } else if (res.refundAmount > 0) {
        _snack(
          res.refunded
              ? '${widget.order.orderNumber} cancelled — ${Formatters.money(res.refundAmount)} refunded via Paystack'
              : '${widget.order.orderNumber} cancelled — refund of ${Formatters.money(res.refundAmount)} is PENDING (retry below)',
          error: !res.refunded,
        );
      } else {
        _snack('${widget.order.orderNumber} cancelled');
      }
      if (mounted) setState(() => _confirmCancel = false);
      widget.onChanged();
    } catch (e) {
      _err(e, 'Could not cancel the order');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _onPctChanged(String v) {
    final digits = v.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) {
      setState(() => _refundPct = 0);
      return;
    }
    var n = int.parse(digits);
    if (n > 100) {
      n = 100;
      _pctCtrl.value = const TextEditingValue(
        text: '100',
        selection: TextSelection.collapsed(offset: 3),
      );
    }
    setState(() => _refundPct = n);
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final overdue = _isOverdue(o);
    final curIdx = _statusFlow.indexOf(o.status);
    final nextWire = (curIdx >= 0 && curIdx < _statusFlow.length - 1)
        ? _statusFlow[curIdx + 1]
        : null;
    final isPaid = o.paymentStatus == 'COMPLETED';
    final refundAmount = o.amountPaid * _refundPct / 100;

    final paymentLabel = o.paymentStatus == 'COMPLETED'
        ? 'Paid'
        : o.paymentStatus == 'REFUNDED'
            ? 'Refunded'
            : 'Pay later';

    final customerName =
        (o.customer.name?.trim().isNotEmpty ?? false) ? o.customer.name! : 'Customer';
    final phonePart = (o.customer.phone?.trim().isNotEmpty ?? false)
        ? ' · ${o.customer.phone}'
        : '';
    final itemsPart =
        o.items.map((i) => '${i.quantity}× ${i.productName}').join(', ');

    return Container(
      color: widget.selected ? AppColors.brand50 : null,
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 4),
            child: SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: widget.selected,
                onChanged:
                    widget.selectionBusy ? null : widget.onSelectChanged,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(o.orderNumber,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.charcoal900)),
                          StatusChip(_statusLabel(o.status),
                              tone: _statusTone(o.status)),
                          if (overdue) _overduePill(),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    MoneyText(o.total, size: 15),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(paymentLabel,
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal400)),
                    if (o.refundStatus == 'REFUND_PENDING')
                      const StatusChip('Refund pending',
                          tone: StatusTone.danger),
                    if (o.refundStatus == 'REFUNDED')
                      const StatusChip('Refund sent', tone: StatusTone.success),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '$customerName$phonePart · $itemsPart',
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.charcoal500),
                ),
                if (o.formResponses != null &&
                    o.formResponses!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    o.formResponses!.map(_formResponseLabel).join(' · '),
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400),
                  ),
                ],
                if (o.refundStatus == 'REFUND_PENDING' &&
                    (o.refundFailReason?.isNotEmpty ?? false)) ...[
                  const SizedBox(height: 2),
                  Text(o.refundFailReason!,
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.danger)),
                ],
                const SizedBox(height: 8),
                _actions(o, nextWire),
                if (_confirmCancel) ...[
                  const SizedBox(height: 8),
                  _cancelPanel(o, isPaid, refundAmount),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formResponseLabel(PrivateFormResponse r) {
    final v = r.value;
    final vs = v == true
        ? 'Yes'
        : v == false
            ? 'No'
            : '${v ?? ''}';
    return '${r.label}: $vs';
  }

  Widget _overduePill() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: AppColors.danger,
          borderRadius: BorderRadius.circular(999),
        ),
        child: const Text(
          'OVERDUE',
          style: TextStyle(
              color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
        ),
      );

  Widget _actions(PrivateOrderSummary o, String? nextWire) {
    final buttons = <Widget>[];

    if (o.status != 'CANCELLED' && nextWire != null) {
      buttons.add(OutlinedButton(
        onPressed: _working ? null : () => _advance(nextWire),
        style: OutlinedButton.styleFrom(
          textStyle: _btnText,
          padding: _btnPad,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text('→ ${_statusLabel(nextWire)}'),
      ));
    }

    if (o.status != 'CANCELLED' && o.paymentStatus == 'PENDING') {
      if (_confirmPaid) {
        buttons.add(FilledButton(
          onPressed: _working ? null : _markPaid,
          style: FilledButton.styleFrom(
            textStyle: _btnText,
            padding: _btnPad,
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text('Confirm ${Formatters.money(o.total)} received'),
        ));
        buttons.add(TextButton(
          onPressed: _working ? null : () => setState(() => _confirmPaid = false),
          style: TextButton.styleFrom(
            textStyle: _btnText,
            padding: _btnPad,
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: const Text('Back'),
        ));
      } else {
        buttons.add(FilledButton.tonalIcon(
          onPressed: _working ? null : () => setState(() => _confirmPaid = true),
          icon: const Icon(Icons.payments_outlined, size: 16),
          label: const Text('Mark paid'),
          style: FilledButton.styleFrom(
            textStyle: _btnText,
            padding: _btnPad,
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ));
      }
    }

    if (o.refundStatus == 'REFUND_PENDING') {
      buttons.add(OutlinedButton.icon(
        onPressed: _working ? null : _retryRefund,
        icon: const Icon(Icons.refresh_rounded, size: 16),
        label: const Text('Retry refund'),
        style: OutlinedButton.styleFrom(
          textStyle: _btnText,
          padding: _btnPad,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ));
      buttons.add(TextButton(
        onPressed: _working ? null : _markManual,
        style: TextButton.styleFrom(
          textStyle: _btnText,
          padding: _btnPad,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: const Text('Refunded manually'),
      ));
    }

    if (o.status != 'CANCELLED' && o.status != 'DELIVERED' && !_confirmCancel) {
      buttons.add(TextButton.icon(
        onPressed: _working ? null : () => setState(() => _confirmCancel = true),
        icon: const Icon(Icons.close_rounded, size: 16),
        label: const Text('Cancel'),
        style: TextButton.styleFrom(
          foregroundColor: AppColors.charcoal500,
          textStyle: _btnText,
          padding: _btnPad,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ));
    }

    if (_working) {
      buttons.add(const SizedBox(
        width: 18,
        height: 18,
        child: Padding(
          padding: EdgeInsets.all(2),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ));
    }

    if (buttons.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: buttons,
    );
  }

  Widget _cancelPanel(PrivateOrderSummary o, bool isPaid, num refundAmount) =>
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF8E3E3),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x33C23B3B)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Cancel ${o.orderNumber}?',
                style: const TextStyle(
                    color: AppColors.danger, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (isPaid) ...[
              if (!_asStoreCredit)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Refund',
                        style: TextStyle(fontSize: 13, color: AppColors.danger)),
                    SizedBox(
                      width: 60,
                      child: TextField(
                        controller: _pctCtrl,
                        onChanged: _onPctChanged,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 8),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide:
                                const BorderSide(color: Color(0x33C23B3B)),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide:
                                const BorderSide(color: Color(0x33C23B3B)),
                          ),
                        ),
                      ),
                    ),
                    Text(
                      '% = ${Formatters.money(refundAmount)} back to the customer via Paystack',
                      style:
                          const TextStyle(fontSize: 13, color: AppColors.danger),
                    ),
                  ],
                )
              else
                Text(
                  'Store credit of ${Formatters.money(o.amountPaid)} will be added '
                  'to the customer instead of a refund.',
                  style: const TextStyle(fontSize: 13, color: AppColors.danger),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: AppColors.danger,
                value: _asStoreCredit,
                onChanged: (v) => setState(() => _asStoreCredit = v ?? false),
                title: const Text('Issue store credit instead of a refund',
                    style: TextStyle(fontSize: 13, color: AppColors.danger)),
              ),
            ] else
              const Text('Unpaid order — nothing to refund.',
                  style: TextStyle(fontSize: 13, color: AppColors.danger)),
            const SizedBox(height: 10),
            Row(
              children: [
                const Spacer(),
                FilledButton(
                  onPressed: _working ? null : _cancel,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.danger,
                    textStyle: _btnText,
                    padding: _btnPad,
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Confirm cancel'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _working
                      ? null
                      : () => setState(() => _confirmCancel = false),
                  style: TextButton.styleFrom(
                    textStyle: _btnText,
                    padding: _btnPad,
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Keep order'),
                ),
              ],
            ),
          ],
        ),
      );
}
