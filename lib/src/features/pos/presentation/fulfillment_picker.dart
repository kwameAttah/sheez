import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/enums.dart';
import '../../tables/data/tables_repository.dart';

/// Dine-in / Pickup / Delivery selector recorded on the sale.
///
/// Shown at checkout for an online order when the kitchen display is OFF: with
/// no KDS in the loop the cashier is the one deciding how the order leaves the
/// counter. (Kitchen on, the order's own type rides along untouched.)
class FulfillmentPicker extends StatelessWidget {
  const FulfillmentPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final OrderType value;
  final ValueChanged<OrderType> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _ChoiceTile(
            label: 'Dine-in',
            icon: Icons.restaurant_rounded,
            selected: value == OrderType.dineIn,
            onTap: () => onChanged(OrderType.dineIn),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _ChoiceTile(
            label: 'Pickup',
            icon: Icons.shopping_bag_rounded,
            selected: value == OrderType.takeAway,
            onTap: () => onChanged(OrderType.takeAway),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _ChoiceTile(
            label: 'Delivery',
            icon: Icons.delivery_dining_rounded,
            selected: value == OrderType.delivery,
            onTap: () => onChanged(OrderType.delivery),
          ),
        ),
      ],
    );
  }
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? AppColors.brand700 : AppColors.charcoal600;
    return Material(
      color: selected ? AppColors.brand50 : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppColors.brand400 : AppColors.cream300,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(color: fg, fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Optional table to seat a dine-in order at. Renders nothing when the tenant
/// has no active tables.
class TablePicker extends ConsumerWidget {
  const TablePicker({
    super.key,
    required this.selectedId,
    required this.onChanged,
  });
  final String? selectedId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tables = ref.watch(tablesProvider);
    return tables.maybeWhen(
      data: (list) {
        final active = list.where((t) => t.isActive).toList();
        if (active.isEmpty) return const SizedBox.shrink();
        return DropdownButtonFormField<String?>(
          initialValue: selectedId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Table (optional)',
            prefixIcon: Icon(Icons.table_restaurant_rounded),
          ),
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Text('No table'),
            ),
            for (final t in active)
              DropdownMenuItem<String?>(
                value: t.id,
                child: Text(
                  t.name != null && t.name!.isNotEmpty
                      ? '${t.number} · ${t.name}'
                      : 'Table ${t.number}',
                ),
              ),
          ],
          onChanged: onChanged,
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}
