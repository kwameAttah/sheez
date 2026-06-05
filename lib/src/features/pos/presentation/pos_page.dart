import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/product.dart';
import '../../../models/session.dart';
import '../../roles/data/roles_repository.dart';
import '../application/cart_controller.dart';
import '../data/pos_repository.dart';
import 'checkout_sheet.dart';
import 'open_session_view.dart';
import 'product_grid.dart';
import 'session_header_bar.dart';

class PosPage extends ConsumerWidget {
  const PosPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(currentSessionProvider);
    final canManage = ref.watch(permissionsProvider).can('pos.sessions.manage');

    return AsyncValueView<POSSession?>(
      value: session,
      onRetry: () => ref.invalidate(currentSessionProvider),
      data: (s) {
        if (s == null || !s.isOpen) {
          // Only privilege holders can open a register; everyone else waits for
          // one to be opened before they can start selling.
          if (!canManage) {
            return const Center(
              child: EmptyState(
                title: 'No open register',
                message: 'Ask a manager to open a register before selling.',
                icon: Icons.lock_clock_rounded,
              ),
            );
          }
          return const OpenSessionView();
        }
        return _PosRegister(session: s);
      },
    );
  }
}

class _PosRegister extends ConsumerStatefulWidget {
  const _PosRegister({required this.session});
  final POSSession session;

  @override
  ConsumerState<_PosRegister> createState() => _PosRegisterState();
}

class _PosRegisterState extends ConsumerState<_PosRegister> {
  final _searchController = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      ref.read(posSearchProvider.notifier).state = value.trim();
    });
  }

  @override
  Widget build(BuildContext context) {
    final products = ref.watch(posProductsProvider);
    final cart = ref.watch(cartControllerProvider);

    final catalog = Column(
      children: [
        SessionHeaderBar(session: widget.session),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            controller: _searchController,
            onChanged: _onSearch,
            decoration: const InputDecoration(
              hintText: 'Search products',
              prefixIcon: Icon(Icons.search_rounded),
            ),
          ),
        ),
        const _GroupTabs(),
        const _CategoryChips(),
        Expanded(
          child: AsyncValueView<List<Product>>(
            value: products,
            onRetry: () => ref.invalidate(posProductsProvider),
            isEmpty: (d) => d.isEmpty,
            empty: const EmptyState(
              title: 'No products',
              message: 'No products match your search.',
              icon: Icons.fastfood_rounded,
            ),
            data: (items) => ProductGrid(
              products: items,
              onTap: (p) => ref.read(cartControllerProvider.notifier).add(p),
            ),
          ),
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        if (wide) {
          return Row(
            children: [
              Expanded(child: catalog),
              const VerticalDivider(width: 1),
              SizedBox(
                width: 380,
                child: CartPanel(session: widget.session),
              ),
            ],
          );
        }
        return Scaffold(
          body: catalog,
          bottomNavigationBar:
              cart.isEmpty ? null : _CartBar(session: widget.session),
        );
      },
    );
  }
}

/// Top-level "main category" (group) filter for the POS catalog. Renders an
/// "All" chip followed by one chip per distinct group the tenant has defined on
/// its categories. Selecting one drives [posGroupProvider] (and clears the
/// subcategory selection). Renders nothing for tenants that don't use groups
/// (fewer than two distinct groups), so the flat layout is unchanged for them.
class _GroupTabs extends ConsumerWidget {
  const _GroupTabs();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(posCategoriesProvider);
    final selected = ref.watch(posGroupProvider);

    // Distinct, non-empty groups in first-appearance (sortOrder) order.
    final groups = categories.maybeWhen(
      data: (cs) {
        final seen = <String>{};
        final out = <String>[];
        for (final c in cs) {
          final g = c.group?.trim() ?? '';
          if (g.isNotEmpty && seen.add(g)) out.add(g);
        }
        return out;
      },
      orElse: () => const <String>[],
    );

    // Only worth a group row when the tenant actually groups categories.
    if (groups.length < 2) return const SizedBox.shrink();

    void select(String? group) {
      ref.read(posGroupProvider.notifier).state = group;
      // Switching the main category resets the subcategory selection.
      ref.read(posCategoryProvider.notifier).state = null;
    }

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        itemCount: groups.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          if (i == 0) {
            return _CategoryChip(
              label: 'All',
              selected: selected == null,
              onSelected: () => select(null),
            );
          }
          final g = groups[i - 1];
          return _CategoryChip(
            label: g,
            selected: selected == g,
            onSelected: () => select(g),
          );
        },
      ),
    );
  }
}

/// Horizontal subcategory filter for the POS catalog: an "All" chip followed by
/// one chip per active category in the selected group (see [_GroupTabs]).
/// Selecting a chip drives [posCategoryProvider], which [posProductsProvider]
/// watches to filter the grid. Renders nothing until categories load (the grid
/// still works on its own).
class _CategoryChips extends ConsumerWidget {
  const _CategoryChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(posCategoriesProvider);
    final catalog = ref.watch(posCatalogProvider);
    final selected = ref.watch(posCategoryProvider);
    final group = ref.watch(posGroupProvider);

    // Prefer the authoritative, sortOrder-ordered categories list; if it's
    // unavailable, derive (alphabetically) from the loaded products so the
    // chips still render.
    var cats = categories.maybeWhen(
      data: (cs) => cs.isNotEmpty
          ? [
              for (final c in cs)
                (id: c.id, name: c.name, color: c.color, group: c.group)
            ]
          : _fromCatalog(catalog),
      orElse: () => _fromCatalog(catalog),
    );
    // Narrow to the selected main category (group).
    if (group != null) {
      cats = [for (final c in cats) if (c.group == group) c];
    }
    if (cats.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: cats.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          if (i == 0) {
            return _CategoryChip(
              label: group == null ? 'All' : 'All $group',
              selected: selected == null,
              onSelected: () =>
                  ref.read(posCategoryProvider.notifier).state = null,
            );
          }
          final c = cats[i - 1];
          return _CategoryChip(
            label: c.name,
            color: _parseColor(c.color),
            selected: selected == c.id,
            onSelected: () =>
                ref.read(posCategoryProvider.notifier).state = c.id,
          );
        },
      ),
    );
  }

  /// Fallback chip source: distinct categories present on the loaded catalog,
  /// sorted by name. Each product carries its `category`, so chips still appear
  /// when [posCategoriesProvider] is unavailable (offline / endpoint error).
  /// The product's embedded category has no group, so these degrade to flat.
  List<({String id, String name, String? color, String? group})> _fromCatalog(
      AsyncValue<List<Product>> catalog) {
    return catalog.maybeWhen(
      data: (products) {
        final seen = <String>{};
        final out = <({String id, String name, String? color, String? group})>[];
        for (final p in products) {
          final c = p.category;
          if (c != null && c.id.isNotEmpty && seen.add(c.id)) {
            out.add((id: c.id, name: c.name, color: c.color, group: null));
          }
        }
        out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return out;
      },
      orElse: () => const [],
    );
  }

  Color? _parseColor(String? hex) {
    if (hex == null) return null;
    var h = hex.replaceFirst('#', '');
    if (h.length == 6) h = 'FF$h';
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.color,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      avatar: color == null
          ? null
          : CircleAvatar(backgroundColor: color, radius: 6),
      labelStyle: TextStyle(
        color: selected ? Colors.white : AppColors.charcoal700,
        fontWeight: FontWeight.w600,
      ),
      backgroundColor: Colors.white,
      selectedColor: AppColors.brand700,
      side: BorderSide(color: selected ? AppColors.brand700 : AppColors.cream200),
      shape: const StadiumBorder(),
    );
  }
}

/// Compact bottom bar (phones) that opens the cart sheet.
class _CartBar extends ConsumerWidget {
  const _CartBar({required this.session});
  final POSSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartControllerProvider);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: FilledButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            backgroundColor: Colors.white,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            builder: (_) => SizedBox(
              height: MediaQuery.of(context).size.height * 0.85,
              child: CartPanel(session: session),
            ),
          ),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 16),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${cart.itemCount} items'),
              const Text('View cart'),
              MoneyText(cart.subtotal, color: Colors.white, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

/// The cart panel — line items, quantity steppers, totals, checkout button.
class CartPanel extends ConsumerWidget {
  const CartPanel({super.key, required this.session});
  final POSSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartControllerProvider);
    final notifier = ref.read(cartControllerProvider.notifier);

    return Container(
      color: AppColors.cream50,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Text('Current sale', style: AppTypography.display(size: 20)),
                const Spacer(),
                if (!cart.isEmpty)
                  TextButton.icon(
                    onPressed: notifier.clear,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('Clear'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: cart.isEmpty
                ? const EmptyState(
                    title: 'Cart is empty',
                    message: 'Tap products to add them to the sale.',
                    icon: Icons.shopping_cart_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: cart.lines.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final line = cart.lines[i];
                      return _CartLineTile(
                        line: line,
                        onAdd: () => notifier.increment(line.product.id),
                        onRemove: () => notifier.decrement(line.product.id),
                      );
                    },
                  ),
          ),
          if (!cart.isEmpty) _CartFooter(session: session, cart: cart),
        ],
      ),
    );
  }
}

class _CartLineTile extends StatelessWidget {
  const _CartLineTile({required this.line, required this.onAdd, required this.onRemove});
  final CartLine line;
  final VoidCallback onAdd;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(line.product.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                MoneyText(line.product.sellingPrice,
                    size: 13, weight: FontWeight.w400, color: AppColors.charcoal500),
              ],
            ),
          ),
          _StepperButton(icon: Icons.remove_rounded, onTap: onRemove),
          SizedBox(
            width: 32,
            child: Text('${line.quantity}',
                textAlign: TextAlign.center,
                style: AppTypography.mono(size: 15, weight: FontWeight.w700)),
          ),
          _StepperButton(icon: Icons.add_rounded, onTap: onAdd),
          const SizedBox(width: 8),
          SizedBox(
            width: 70,
            child: Align(
              alignment: Alignment.centerRight,
              child: MoneyText(line.lineTotal, size: 14),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: AppColors.cream100,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 18, color: AppColors.brand700),
      ),
    );
  }
}

class _CartFooter extends ConsumerWidget {
  const _CartFooter({required this.session, required this.cart});
  final POSSession session;
  final CartState cart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Total', style: AppTypography.display(size: 20)),
                MoneyText(cart.subtotal, size: 22),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.white,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                  ),
                  builder: (_) => CheckoutSheet(total: cart.subtotal),
                ),
                icon: const Icon(Icons.point_of_sale_rounded),
                label: const Text('Charge'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
