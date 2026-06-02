import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/product.dart';
import '../../../models/session.dart';
import '../application/cart_controller.dart';
import '../data/pos_repository.dart';
import 'checkout_sheet.dart';
import 'open_session_view.dart';
import 'product_grid.dart';

class PosPage extends ConsumerWidget {
  const PosPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(currentSessionProvider);

    return AsyncValueView<POSSession?>(
      value: session,
      onRetry: () => ref.invalidate(currentSessionProvider),
      data: (s) {
        if (s == null || !s.isOpen) return const OpenSessionView();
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
