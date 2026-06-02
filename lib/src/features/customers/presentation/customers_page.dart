import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/customer.dart';
import '../data/customers_repository.dart';

class CustomersPage extends ConsumerStatefulWidget {
  const CustomersPage({super.key});

  @override
  ConsumerState<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends ConsumerState<CustomersPage> {
  final _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(customerSearchProvider.notifier).state = value.trim();
    });
  }

  @override
  Widget build(BuildContext context) {
    final customers = ref.watch(customersListProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context),
        icon: const Icon(Icons.person_add_alt_rounded),
        label: const Text('Customer'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Text('Customers', style: AppTypography.display(size: 26)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: TextField(
              controller: _controller,
              onChanged: _onChanged,
              decoration: const InputDecoration(
                hintText: 'Search by name or phone',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(
            child: AsyncValueView<Paginated<Customer>>(
              value: customers,
              onRetry: () => ref.invalidate(customersListProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No customers',
                message: 'Add customers to track orders and loyalty.',
                icon: Icons.people_outline_rounded,
              ),
              data: (page) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _CustomerTile(
                  customer: page.items[i],
                  onTap: () => _showProfile(context, page.items[i]),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showProfile(BuildContext context, Customer customer) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CustomerSheet(customer: customer, onEdit: () {
        Navigator.pop(context);
        _edit(context, existing: customer);
      }),
    );
  }

  Future<void> _edit(BuildContext context, {Customer? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CustomerEditor(existing: existing),
    );
  }
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({required this.customer, required this.onTap});
  final Customer customer;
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
            CircleAvatar(
              backgroundColor: AppColors.brand50,
              child: Text(
                customer.name.isNotEmpty ? customer.name[0].toUpperCase() : '?',
                style: const TextStyle(
                    color: AppColors.brand700, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(customer.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    if (customer.tierName != null) ...[
                      const SizedBox(width: 8),
                      StatusChip(customer.tierName!, tone: StatusTone.brand),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text(customer.phone,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500)),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                MoneyText(customer.totalSpent, size: 14),
                Text('${customer.totalOrders} orders',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomerSheet extends ConsumerWidget {
  const _CustomerSheet({required this.customer, required this.onEdit});
  final Customer customer;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(customer.name, style: AppTypography.display(size: 22)),
              ),
              IconButton(
                  onPressed: onEdit, icon: const Icon(Icons.edit_outlined)),
            ],
          ),
          Text(customer.phone, style: const TextStyle(color: AppColors.charcoal500)),
          if (customer.email != null) Text(customer.email!),
          if (customer.defaultAddress != null) ...[
            const SizedBox(height: 8),
            Row(children: [
              const Icon(Icons.location_on_outlined,
                  size: 16, color: AppColors.charcoal400),
              const SizedBox(width: 6),
              Expanded(child: Text(customer.defaultAddress!)),
            ]),
          ],
          const Divider(height: 28),
          Row(
            children: [
              _stat('Orders', customer.totalOrders.toString()),
              _stat('Spent', Formatters.money(customer.totalSpent)),
              if (customer.lastOrderAt != null)
                _stat('Last order', Formatters.date(customer.lastOrderAt!)),
            ],
          ),
          const SizedBox(height: 12),
          _TierSelector(customer: customer),
        ],
      ),
    );
  }

  Widget _stat(String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: AppTypography.display(size: 18)),
            Text(label,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.charcoal500)),
          ],
        ),
      );
}

class _TierSelector extends ConsumerWidget {
  const _TierSelector({required this.customer});
  final Customer customer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tiers = ref.watch(customerTiersProvider);
    return tiers.maybeWhen(
      data: (list) => Wrap(
        spacing: 8,
        children: [
          for (final tier in list)
            ChoiceChip(
              label: Text(tier.name),
              selected: customer.tierName == tier.name,
              onSelected: (_) async {
                try {
                  await ref
                      .read(customersRepositoryProvider)
                      .setTier(customer.id, tier.id);
                  ref.invalidate(customersListProvider);
                  if (context.mounted) Navigator.pop(context);
                } on ApiException catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(e.message)));
                  }
                }
              },
            ),
        ],
      ),
      orElse: () => const SizedBox.shrink(),
    );
  }
}

class _CustomerEditor extends ConsumerStatefulWidget {
  const _CustomerEditor({this.existing});
  final Customer? existing;

  @override
  ConsumerState<_CustomerEditor> createState() => _CustomerEditorState();
}

class _CustomerEditorState extends ConsumerState<_CustomerEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _phone = TextEditingController(text: widget.existing?.phone ?? '');
  late final _email = TextEditingController(text: widget.existing?.email ?? '');
  late final _address =
      TextEditingController(text: widget.existing?.defaultAddress ?? '');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _phone, _email, _address]) {
      c.dispose();
    }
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
    final repo = ref.read(customersRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.create(
          name: _name.text.trim(),
          phone: _phone.text.trim(),
          email: _email.text.trim(),
          defaultAddress: _address.text.trim(),
        );
      } else {
        await repo.update(widget.existing!.id, {
          'name': _name.text.trim(),
          'phone': _phone.text.trim(),
          'email': _email.text.trim(),
          'defaultAddress': _address.text.trim(),
        });
      }
      ref.invalidate(customersListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.existing == null ? 'New customer' : 'Edit customer',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 18),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 14),
            TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone')),
            const SizedBox(height: 14),
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration:
                    const InputDecoration(labelText: 'Email (optional)')),
            const SizedBox(height: 14),
            TextField(
                controller: _address,
                decoration: const InputDecoration(
                    labelText: 'Default address (optional)')),
            const SizedBox(height: 22),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
