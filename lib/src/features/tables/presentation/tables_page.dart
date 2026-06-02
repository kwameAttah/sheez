import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../../models/restaurant_table.dart';
import '../data/tables_repository.dart';

class TablesPage extends ConsumerWidget {
  const TablesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tables = ref.watch(tablesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Table'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Text('Tables', style: AppTypography.display(size: 26)),
          ),
          Expanded(
            child: AsyncValueView<List<RestaurantTable>>(
              value: tables,
              onRetry: () => ref.invalidate(tablesProvider),
              isEmpty: (d) => d.isEmpty,
              empty: const EmptyState(
                title: 'No tables',
                message: 'Add tables to manage dine-in seating.',
                icon: Icons.table_restaurant_outlined,
              ),
              data: (items) => GridView.builder(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                gridDelegate:
                    const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.1,
                ),
                itemCount: items.length,
                itemBuilder: (_, i) =>
                    _TableCard(table: items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final numberCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final capacityCtrl = TextEditingController(text: '4');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New table'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: numberCtrl,
                decoration: const InputDecoration(labelText: 'Number')),
            const SizedBox(height: 10),
            TextField(
                controller: nameCtrl,
                decoration:
                    const InputDecoration(labelText: 'Name (optional)')),
            const SizedBox(height: 10),
            TextField(
                controller: capacityCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Capacity')),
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
    if (ok != true || numberCtrl.text.trim().isEmpty) return;
    try {
      await ref.read(tablesRepositoryProvider).create(
            number: numberCtrl.text.trim(),
            name: nameCtrl.text.trim().isEmpty ? null : nameCtrl.text.trim(),
            capacity: int.tryParse(capacityCtrl.text.trim()) ?? 1,
          );
      ref.invalidate(tablesProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

class _TableCard extends ConsumerWidget {
  const _TableCard({required this.table});
  final RestaurantTable table;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (bg, fg) = switch (table.status) {
      TableStatus.available => (AppColors.sage100, AppColors.sage700),
      TableStatus.occupied => (const Color(0xFFF8E3E3), AppColors.danger),
      TableStatus.reserved => (const Color(0xFFFBF1DD), const Color(0xFF9A6B14)),
      TableStatus.cleaning => (const Color(0xFFE3EEF8), AppColors.info),
    };
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => _changeStatus(context, ref),
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.table_restaurant_rounded, color: fg, size: 30),
            const SizedBox(height: 8),
            Text('Table ${table.number}',
                style: AppTypography.display(size: 18, color: fg)),
            Text('${table.capacity} seats',
                style: TextStyle(fontSize: 12, color: fg.withValues(alpha: 0.8))),
            const SizedBox(height: 4),
            Text(table.status.label,
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
          ],
        ),
      ),
    );
  }

  Future<void> _changeStatus(BuildContext context, WidgetRef ref) async {
    final status = await showModalBottomSheet<TableStatus>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Table ${table.number}',
                  style: AppTypography.display(size: 18)),
            ),
            for (final s in TableStatus.values)
              ListTile(
                title: Text(s.label),
                trailing: table.status == s
                    ? const Icon(Icons.check_rounded, color: AppColors.brand600)
                    : null,
                onTap: () => Navigator.pop(context, s),
              ),
          ],
        ),
      ),
    );
    if (status == null || status == table.status) return;
    try {
      await ref.read(tablesRepositoryProvider).setStatus(table.id, status);
      ref.invalidate(tablesProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
