import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/customer.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../customers/data/customers_repository.dart';
import '../../pos/data/pos_repository.dart';
import '../../pos/presentation/product_grid.dart';
import '../../settings/data/settings_repository.dart';
import '../data/delivery_repository.dart';

/// In-store "New delivery order" flow (phone / walk-in). Mirrors the backend
/// `POST /delivery-orders` contract: an existing customer is required and the
/// delivery fee is derived server-side from the chosen zone.
class DeliveryOrderCreatePage extends ConsumerStatefulWidget {
  const DeliveryOrderCreatePage({super.key});

  @override
  ConsumerState<DeliveryOrderCreatePage> createState() =>
      _DeliveryOrderCreatePageState();
}

class _DeliveryOrderCreatePageState
    extends ConsumerState<DeliveryOrderCreatePage> {
  Customer? _customer;
  final _address = TextEditingController();
  final _notes = TextEditingController();
  String? _zoneId;
  OrderChannel _channel = OrderChannel.phone;
  PaymentMethod _payment = PaymentMethod.cash;
  final Map<String, ({Product product, int qty})> _cart = {};
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    _notes.dispose();
    super.dispose();
  }

  double get _subtotal =>
      _cart.values.fold(0, (s, l) => s + l.product.sellingPrice * l.qty);

  double _zoneFee(List<DeliveryZone> zones) {
    if (_zoneId == null) return 0;
    for (final z in zones) {
      if (z.id == _zoneId) return z.deliveryFee;
    }
    return 0;
  }

  bool get _canSubmit =>
      _customer != null &&
      _cart.isNotEmpty &&
      _address.text.trim().isNotEmpty &&
      !_saving;

  Future<void> _pickCustomer() async {
    final picked = await showModalBottomSheet<Customer>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _CustomerPickerSheet(),
    );
    if (picked != null) {
      setState(() {
        _customer = picked;
        if (_address.text.trim().isEmpty &&
            (picked.defaultAddress ?? '').isNotEmpty) {
          _address.text = picked.defaultAddress!;
        }
      });
    }
  }

  Future<void> _addProducts() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ProductPickerSheet(
        inCart: (id) => _cart[id]?.qty ?? 0,
        onAdd: (p) => setState(() {
          final cur = _cart[p.id];
          _cart[p.id] = (product: p, qty: (cur?.qty ?? 0) + 1);
        }),
        onRemove: (p) => setState(() {
          final cur = _cart[p.id];
          if (cur == null) return;
          if (cur.qty <= 1) {
            _cart.remove(p.id);
          } else {
            _cart[p.id] = (product: p, qty: cur.qty - 1);
          }
        }),
      ),
    );
    setState(() {}); // reflect cart changes after the sheet closes
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(deliveryRepositoryProvider)
          .createOrder(
            customerId: _customer!.id,
            deliveryAddress: _address.text.trim(),
            channel: _channel,
            paymentMethod: _payment,
            deliveryZoneId: _zoneId,
            customerNotes: _notes.text.trim(),
            items: [
              for (final l in _cart.values)
                (productId: l.product.id, quantity: l.qty, notes: null),
            ],
          );
      ref.invalidate(deliveryOrdersProvider);
      ref.invalidate(deliveryStatsProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Delivery order created')));
        Navigator.of(context).pop();
      }
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zones = ref.watch(deliveryZonesProvider);
    final zoneList = zones.valueOrNull ?? const <DeliveryZone>[];
    final deliveryFee = _zoneFee(zoneList);

    return Scaffold(
      appBar: AppBar(title: const Text('New delivery order')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
        children: [
          if (_error != null) ...[
            _ErrorBanner(_error!),
            const SizedBox(height: 12),
          ],
          _section('Customer'),
          _CustomerCard(customer: _customer, onTap: _pickCustomer),
          const SizedBox(height: 18),
          _section('Delivery address'),
          TextField(
            controller: _address,
            minLines: 1,
            maxLines: 3,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Street / area / landmark',
              prefixIcon: Icon(Icons.location_on_outlined),
            ),
          ),
          const SizedBox(height: 18),
          _section('Zone (optional)'),
          _ZoneSelector(
            zones: zoneList,
            selectedId: _zoneId,
            onSelected: (id) => setState(() => _zoneId = id),
          ),
          const SizedBox(height: 18),
          _section('Channel'),
          SegmentedButton<OrderChannel>(
            segments: const [
              ButtonSegment(value: OrderChannel.phone, label: Text('Phone')),
              ButtonSegment(value: OrderChannel.walkIn, label: Text('Walk-in')),
            ],
            selected: {_channel},
            onSelectionChanged: (s) => setState(() => _channel = s.first),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(child: _section('Items')),
              TextButton.icon(
                onPressed: _addProducts,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add products'),
              ),
            ],
          ),
          if (_cart.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No items yet.',
                style: TextStyle(color: AppColors.charcoal500),
              ),
            )
          else
            for (final l in _cart.values)
              _CartRow(
                line: l,
                onInc: () => setState(
                  () => _cart[l.product.id] = (
                    product: l.product,
                    qty: l.qty + 1,
                  ),
                ),
                onDec: () => setState(() {
                  if (l.qty <= 1) {
                    _cart.remove(l.product.id);
                  } else {
                    _cart[l.product.id] = (product: l.product, qty: l.qty - 1);
                  }
                }),
              ),
          const SizedBox(height: 18),
          _section('Payment method'),
          SegmentedButton<PaymentMethod>(
            segments: const [
              ButtonSegment(value: PaymentMethod.cash, label: Text('Cash')),
              ButtonSegment(value: PaymentMethod.card, label: Text('Card')),
              ButtonSegment(
                value: PaymentMethod.mobileMoney,
                label: Text('Mobile'),
              ),
            ],
            selected: {_payment},
            onSelectionChanged: (s) => setState(() => _payment = s.first),
          ),
          const SizedBox(height: 18),
          _section('Notes (optional)'),
          TextField(
            controller: _notes,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(hintText: 'Customer notes'),
          ),
        ],
      ),
      bottomNavigationBar: _SummaryBar(
        subtotal: _subtotal,
        deliveryFee: deliveryFee,
        saving: _saving,
        enabled: _canSubmit,
        onSubmit: _submit,
      ),
    );
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(title, style: AppTypography.display(size: 16)),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.message);
  final String message;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.danger.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(message, style: const TextStyle(color: AppColors.danger)),
  );
}

class _CustomerCard extends StatelessWidget {
  const _CustomerCard({required this.customer, required this.onTap});
  final Customer? customer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cream100),
        ),
        child: Row(
          children: [
            const Icon(Icons.person_outline_rounded, color: AppColors.brand700),
            const SizedBox(width: 12),
            Expanded(
              child: customer == null
                  ? const Text(
                      'Select customer',
                      style: TextStyle(color: AppColors.charcoal500),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          customer!.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          customer!.phone,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.charcoal500,
                          ),
                        ),
                      ],
                    ),
            ),
            Text(
              customer == null ? 'Choose' : 'Change',
              style: const TextStyle(
                color: AppColors.brand700,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ZoneSelector extends StatelessWidget {
  const _ZoneSelector({
    required this.zones,
    required this.selectedId,
    required this.onSelected,
  });
  final List<DeliveryZone> zones;
  final String? selectedId;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    if (zones.isEmpty) {
      return const Text(
        'No zones configured.',
        style: TextStyle(color: AppColors.charcoal500),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: const Text('No zone'),
          selected: selectedId == null,
          onSelected: (_) => onSelected(null),
        ),
        for (final z in zones)
          ChoiceChip(
            label: Text('${z.name} · ${Formatters.money(z.deliveryFee)}'),
            selected: selectedId == z.id,
            onSelected: (_) => onSelected(z.id),
          ),
      ],
    );
  }
}

class _CartRow extends StatelessWidget {
  const _CartRow({
    required this.line,
    required this.onInc,
    required this.onDec,
  });
  final ({Product product, int qty}) line;
  final VoidCallback onInc;
  final VoidCallback onDec;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.product.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                MoneyText(line.product.sellingPrice * line.qty, size: 13),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline_rounded),
            onPressed: onDec,
          ),
          Text('${line.qty}', style: AppTypography.mono(size: 15)),
          IconButton(
            icon: const Icon(Icons.add_circle_outline_rounded),
            onPressed: onInc,
          ),
        ],
      ),
    );
  }
}

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({
    required this.subtotal,
    required this.deliveryFee,
    required this.saving,
    required this.enabled,
    required this.onSubmit,
  });
  final double subtotal;
  final double deliveryFee;
  final bool saving;
  final bool enabled;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Total',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                MoneyText(subtotal + deliveryFee, size: 18),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 50,
              width: double.infinity,
              child: FilledButton(
                onPressed: enabled ? onSubmit : null,
                child: saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Create order'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Customer picker (search existing + quick-create) ───────────────────────

class _CustomerPickerSheet extends ConsumerStatefulWidget {
  const _CustomerPickerSheet();
  @override
  ConsumerState<_CustomerPickerSheet> createState() =>
      _CustomerPickerSheetState();
}

class _CustomerPickerSheetState extends ConsumerState<_CustomerPickerSheet> {
  final _search = TextEditingController();
  Timer? _debounce;
  Future<List<Customer>>? _results;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _results = ref
        .read(customersRepositoryProvider)
        .list()
        .then((p) => p.items);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      setState(() {
        _results = ref
            .read(customersRepositoryProvider)
            .list(search: q.trim())
            .then((p) => p.items);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: _creating
          ? _QuickCreateCustomer(
              onCancel: () => setState(() => _creating = false),
              onCreated: (c) => Navigator.of(context).pop(c),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Select customer',
                        style: AppTypography.display(size: 20),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => setState(() => _creating = true),
                      icon: const Icon(
                        Icons.person_add_alt_1_rounded,
                        size: 18,
                      ),
                      label: const Text('New'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: _onSearch,
                  decoration: const InputDecoration(
                    hintText: 'Search name or phone',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 320,
                  child: FutureBuilder<List<Customer>>(
                    future: _results,
                    builder: (context, snap) {
                      if (snap.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final list = snap.data ?? const <Customer>[];
                      if (list.isEmpty) {
                        return const Center(
                          child: Text(
                            'No customers found',
                            style: TextStyle(color: AppColors.charcoal500),
                          ),
                        );
                      }
                      return ListView.separated(
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final c = list[i];
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: AppColors.brand50,
                              child: Text(
                                c.name.isNotEmpty
                                    ? c.name[0].toUpperCase()
                                    : '?',
                                style: const TextStyle(
                                  color: AppColors.brand700,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            title: Text(c.name),
                            subtitle: Text(c.phone),
                            onTap: () => Navigator.of(context).pop(c),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

class _QuickCreateCustomer extends ConsumerStatefulWidget {
  const _QuickCreateCustomer({required this.onCancel, required this.onCreated});
  final VoidCallback onCancel;
  final ValueChanged<Customer> onCreated;
  @override
  ConsumerState<_QuickCreateCustomer> createState() =>
      _QuickCreateCustomerState();
}

class _QuickCreateCustomerState extends ConsumerState<_QuickCreateCustomer> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _phone.text.trim().isEmpty) {
      setState(() => _error = 'Name and phone are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final c = await ref
          .read(customersRepositoryProvider)
          .create(name: _name.text.trim(), phone: _phone.text.trim());
      widget.onCreated(c);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              onPressed: widget.onCancel,
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Text('New customer', style: AppTypography.display(size: 20)),
          ],
        ),
        const SizedBox(height: 12),
        if (_error != null) ...[
          Text(_error!, style: const TextStyle(color: AppColors.danger)),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone'),
        ),
        const SizedBox(height: 18),
        SizedBox(
          height: 50,
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    height: 22,
                    width: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: Colors.white,
                    ),
                  )
                : const Text('Create & select'),
          ),
        ),
      ],
    );
  }
}

// ─── Product picker (search + grid, multi-add) ──────────────────────────────

class _ProductPickerSheet extends ConsumerStatefulWidget {
  const _ProductPickerSheet({
    required this.inCart,
    required this.onAdd,
    required this.onRemove,
  });
  final int Function(String productId) inCart;
  final ValueChanged<Product> onAdd;
  final ValueChanged<Product> onRemove;

  @override
  ConsumerState<_ProductPickerSheet> createState() =>
      _ProductPickerSheetState();
}

class _ProductPickerSheetState extends ConsumerState<_ProductPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(posCatalogProvider);
    final stockTrackingEnabled = ref.watch(stockTrackingEnabledProvider);
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.85,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Add products',
                    style: AppTypography.display(size: 20),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              decoration: const InputDecoration(
                hintText: 'Search products',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: AsyncValueView<List<Product>>(
                value: catalog,
                onRetry: () => ref.invalidate(posCatalogProvider),
                data: (all) {
                  final products = _query.isEmpty
                      ? all
                      : all
                            .where(
                              (p) =>
                                  p.name.toLowerCase().contains(_query) ||
                                  (p.sku ?? '').toLowerCase().contains(_query),
                            )
                            .toList();
                  if (products.isEmpty) {
                    return const Center(
                      child: Text(
                        'No products',
                        style: TextStyle(color: AppColors.charcoal500),
                      ),
                    );
                  }
                  // ProductGrid is itself a scrollable GridView; an Expanded
                  // parent bounds its height so it scrolls internally.
                  return ProductGrid(
                    products: products,
                    stockTrackingEnabled: stockTrackingEnabled,
                    onTap: (p) {
                      widget.onAdd(p);
                      ScaffoldMessenger.of(context)
                        ..clearSnackBars()
                        ..showSnackBar(
                          SnackBar(
                            duration: const Duration(milliseconds: 700),
                            content: Text(
                              'Added ${p.name} (${widget.inCart(p.id)})',
                            ),
                          ),
                        );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
