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
import '../../../models/enums.dart';
import '../../../models/finance.dart';
import '../data/finance_repository.dart';

/// Suppliers and their bills — the vendors + invoices tabs carried over from
/// the old combined Finance page, behaviour unchanged.
class VendorsPage extends StatelessWidget {
  const VendorsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Vendors & Invoices',
                    style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Vendors'),
                  Tab(text: 'Invoices'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _VendorsTab(),
              _InvoicesTab(),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- Vendors ----------------

class _VendorsTab extends ConsumerWidget {
  const _VendorsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vendors = ref.watch(vendorsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Vendor'),
      ),
      body: AsyncValueView<Paginated<Vendor>>(
        value: vendors,
        onRetry: () => ref.invalidate(vendorsProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No vendors',
          message: 'Add suppliers to track bills and payables.',
          icon: Icons.store_outlined,
        ),
        data: (page) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: page.items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final v = page.items[i];
            return ListTile(
              tileColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.cream100),
              ),
              title: Text(v.name,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(v.contactPerson ?? v.phone ?? '—'),
              trailing: !v.isActive
                  ? const StatusChip('Inactive')
                  : Text(
                      v.invoiceCount == 1
                          ? '1 invoice'
                          : '${v.invoiceCount} invoices',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal400),
                    ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final contact = TextEditingController();
    final phone = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New vendor'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 10),
            TextField(
                controller: contact,
                decoration:
                    const InputDecoration(labelText: 'Contact person')),
            const SizedBox(height: 10),
            TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      await ref.read(financeRepositoryProvider).createVendor(
            name: name.text.trim(),
            contactPerson: contact.text.trim(),
            phone: phone.text.trim(),
          );
      ref.invalidate(vendorsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

// ---------------- Invoices ----------------

class _InvoicesTab extends ConsumerWidget {
  const _InvoicesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invoices = ref.watch(vendorInvoicesProvider);
    return AsyncValueView<Paginated<VendorInvoice>>(
      value: invoices,
      onRetry: () => ref.invalidate(vendorInvoicesProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No invoices',
        message: 'Vendor bills and their balances appear here.',
        icon: Icons.request_quote_outlined,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final inv = page.items[i];
          final tone = switch (inv.status) {
            InvoiceStatus.paid => StatusTone.success,
            InvoiceStatus.overdue => StatusTone.danger,
            InvoiceStatus.partiallyPaid => StatusTone.warning,
            InvoiceStatus.cancelled => StatusTone.neutral,
            _ => StatusTone.info,
          };
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cream100),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Text(inv.invoiceNumber,
                            style: AppTypography.mono(
                                size: 13, weight: FontWeight.w700)),
                        const SizedBox(width: 8),
                        StatusChip(inv.status.label, tone: tone),
                      ]),
                      const SizedBox(height: 3),
                      Text(
                        '${inv.vendorName ?? 'Vendor'} · due ${Formatters.date(inv.dueDate)}',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    MoneyText(inv.total, size: 14),
                    if (inv.balance > 0)
                      Text('${Formatters.money(inv.balance)} due',
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.danger)),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
