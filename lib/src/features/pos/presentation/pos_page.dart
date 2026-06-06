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
import '../../settings/data/settings_repository.dart';
import '../application/cart_controller.dart';
import '../application/online_order_alert_controller.dart';
import '../data/pos_repository.dart';
import 'checkout_sheet.dart';
import 'main_menu_landing.dart';
import 'online_orders_view.dart';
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

    // Drill-down menu is opt-in per tenant (store setting) and only meaningful
    // when the tenant splits its categories across ≥2 main groups.
    final groupedSetting = ref.watch(storeSettingsProvider).maybeWhen(
          data: (s) => s.posGroupedMenu,
          orElse: () => false,
        );
    final distinctGroups = ref.watch(posCategoriesProvider).maybeWhen(
          data: (cs) => <String>{
            for (final c in cs)
              if ((c.group ?? '').trim().isNotEmpty) c.group!.trim(),
          }.length,
          orElse: () => 0,
        );
    final drilldown = groupedSetting && distinctGroups >= 2;
    final searching = ref.watch(posSearchProvider).isNotEmpty;
    final group = ref.watch(posGroupProvider);

    // At the main-menu landing (grouped, nothing drilled into yet) we show the
    // group cards; once a group is picked (or in flat mode) we show the chips +
    // product grid. A search bypasses the drill-down and queries everything.
    final showLanding = drilldown && !searching && group == null;
    final showGroupChips = drilldown && !searching && group != null;
    final showFlatChips = !drilldown;

    final grid = AsyncValueView<List<Product>>(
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
    );

    final catalog = Column(
      children: [
        const _OrderTabs(),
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
        if (showGroupChips) _DrilldownBackBar(group: group),
        if (showFlatChips || showGroupChips) const _CategoryChips(),
        Expanded(child: showLanding ? const MainMenuLanding() : grid),
      ],
    );

    final register = LayoutBuilder(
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

    // Header (session bar + Register/Online Orders toggle) stays pinned while
    // the body switches between the register and the online-orders queue.
    final view = ref.watch(posViewProvider);
    // A new online order rings on either tab, so the "Stop" banner is pinned
    // above the body regardless of which face is showing.
    final alarmActive =
        ref.watch(onlineOrderAlertControllerProvider).alarmActive;
    return Column(
      children: [
        SessionHeaderBar(session: widget.session),
        const PosViewToggle(),
        if (alarmActive) const _OnlineOrderAlarmBanner(),
        Expanded(
          child: view == PosView.onlineOrders
              ? const OnlineOrdersView()
              : register,
        ),
      ],
    );
  }
}

/// Loud "new online order" banner shown across both POS tabs while the alert is
/// ringing. "Stop" silences the loop and jumps to the Online Orders queue so the
/// cashier can act on the order.
class _OnlineOrderAlarmBanner extends ConsumerWidget {
  const _OnlineOrderAlarmBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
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
            child: Text('New online order',
                style: TextStyle(
                    fontWeight: FontWeight.w700, color: AppColors.danger)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () {
              ref
                  .read(onlineOrderAlertControllerProvider.notifier)
                  .acknowledge();
              ref.read(posViewProvider.notifier).state = PosView.onlineOrders;
            },
            child: const Text('Stop'),
          ),
        ],
      ),
    );
  }
}

/// Multiple open orders ("tabs"): a cashier can park one customer's order and
/// start another, switching between them. Always shows the active tab(s) and a
/// "+" to open a new one. Closing a non-empty tab asks to confirm.
class _OrderTabs extends ConsumerWidget {
  const _OrderTabs();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartControllerProvider);
    final notifier = ref.read(cartControllerProvider.notifier);
    final tabs = cart.tabs;

    Future<void> close(PosTab tab) async {
      if (tab.lines.isNotEmpty) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Discard order?'),
            content: Text('${tab.label} has ${tab.itemCount} item(s). Discard it?'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Discard'),
              ),
            ],
          ),
        );
        if (ok != true) return;
      }
      notifier.closeTab(tab.id);
    }

    return Container(
      height: 52,
      decoration: const BoxDecoration(
        color: AppColors.cream100,
        border: Border(bottom: BorderSide(color: AppColors.cream200)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: tabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final t = tabs[i];
                return _OrderTab(
                  tab: t,
                  active: t.id == cart.activeTabId,
                  showClose: tabs.length > 1,
                  onTap: () => notifier.switchTab(t.id),
                  onClose: () => close(t),
                );
              },
            ),
          ),
          // Clearly labelled affordance to park the current order and start a
          // new one (pinned at the end so it's always visible).
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 10, 8),
            child: OutlinedButton.icon(
              onPressed: notifier.newTab,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New order'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.brand700,
                side: const BorderSide(color: AppColors.brand400),
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderTab extends StatelessWidget {
  const _OrderTab({
    required this.tab,
    required this.active,
    required this.showClose,
    required this.onTap,
    required this.onClose,
  });
  final PosTab tab;
  final bool active;
  final bool showClose;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : AppColors.charcoal700;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: EdgeInsets.fromLTRB(14, 0, showClose ? 6 : 14, 0),
        decoration: BoxDecoration(
          color: active ? AppColors.brand700 : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: active ? AppColors.brand700 : AppColors.cream200),
        ),
        child: Row(
          children: [
            Text(tab.label,
                style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
            if (tab.itemCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: active ? Colors.white24 : AppColors.brand50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('${tab.itemCount}',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: active ? Colors.white : AppColors.brand700)),
              ),
            ],
            if (showClose)
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                onPressed: onClose,
                icon: Icon(Icons.close_rounded, size: 16, color: fg),
              ),
          ],
        ),
      ),
    );
  }
}

/// Drill-down header shown once a main category is selected: a "Main menu" back
/// affordance (returns to the [MainMenuLanding] by clearing [posGroupProvider] +
/// [posCategoryProvider]) and the current group's name.
class _DrilldownBackBar extends ConsumerWidget {
  const _DrilldownBackBar({required this.group});
  final String group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 4),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: () {
              ref.read(posGroupProvider.notifier).state = null;
              ref.read(posCategoryProvider.notifier).state = null;
            },
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('Main menu'),
            style: TextButton.styleFrom(foregroundColor: AppColors.brand700),
          ),
          const SizedBox(width: 4),
          const Text('/', style: TextStyle(color: AppColors.charcoal500)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              group,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.charcoal900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Horizontal subcategory filter for the POS catalog: an "All" chip followed by
/// one chip per active category in the selected group.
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
