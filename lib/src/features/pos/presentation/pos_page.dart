import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/pos_design.dart';
import '../../../models/product.dart';
import '../../../models/session.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/cart_controller.dart';
import '../application/customer_display_snapshot.dart';
import '../application/secondary_display_provider.dart';
import '../data/pos_repository.dart';
import 'checkout_sheet.dart';
import 'main_menu_landing.dart';
import 'online_orders_view.dart';
import 'open_session_view.dart';
import 'pos_category_cards.dart';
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

    // Mirror the live cart onto a customer-facing secondary display when the
    // tenant enabled it and the platform supports it (native dual-screen POS).
    // The whole block is skipped on web/desktop (isSupported == false), so it
    // adds zero overhead there.
    final secondaryDisplay = ref.watch(secondaryDisplayControllerProvider);
    if (secondaryDisplay.isSupported) {
      final dispSettings = ref.watch(storeSettingsProvider).valueOrNull;
      if ((dispSettings?.customerDisplayEnabled ?? false) &&
          dispSettings != null) {
        secondaryDisplay.ensureRunning(
            CustomerDisplaySnapshot.fromCart(cart, dispSettings));
      } else {
        secondaryDisplay.stop();
      }
      ref.listen<CartState>(cartControllerProvider, (_, next) {
        final s = ref.read(storeSettingsProvider).valueOrNull;
        if (s == null || !s.customerDisplayEnabled) return;
        secondaryDisplay.push(CustomerDisplaySnapshot.fromCart(next, s));
      });
    }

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
    final stockTrackingEnabled = ref.watch(stockTrackingEnabledProvider);

    // The shop's "POS design" (Settings). With categories as CARDS the cashier
    // taps a category card before its products, and the chip row is replaced by
    // a back bar that walks up one level. Fewer than two categories in scope
    // leaves nothing to choose, so that case keeps the chips and opens on the
    // products.
    final design = ref.watch(posDesignProvider);
    final category = ref.watch(posCategoryProvider);
    final browseAll = ref.watch(posBrowseAllProvider);
    final wantsCards = design.categoryStyle == PosCategoryStyle.cards;
    // Only looked up when it is used, so a till on the default design makes
    // exactly the requests it always did.
    final scoped =
        wantsCards ? posScopedCategories(ref) : const <PosCategoryEntry>[];
    final cardCats = wantsCards && scoped.length >= 2;
    final inCategory = category != null || browseAll;
    final showCategoryCards =
        cardCats && !searching && !showLanding && !inCategory;
    final showCategoryBack = cardCats && !showLanding && inCategory;
    final groupLabel = posGroupLabel(group);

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
        stockTrackingEnabled: stockTrackingEnabled,
        design: design,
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
        if (showCategoryBack)
          PosCategoryBackBar(
            backLabel: drilldown && groupLabel != null
                ? groupLabel
                : 'Categories',
            current: category == null
                ? (groupLabel == null ? 'All items' : 'All $groupLabel')
                : scoped
                        .where((c) => c.id == category)
                        .map((c) => c.name)
                        .firstOrNull ??
                    'Category',
          )
        else if (showGroupChips)
          _DrilldownBackBar(group: group),
        if ((showFlatChips || showGroupChips) && !cardCats)
          const _CategoryChips(),
        Expanded(
          child: showLanding
              ? const MainMenuLanding()
              : showCategoryCards
                  ? PosCategoryCards(categories: scoped)
                  : grid,
        ),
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
    // the body switches between the register and the online-orders queue. The
    // ringing alarm banner is app-wide now (see OnlineOrderAlarmBar in AppShell).
    final view = ref.watch(posViewProvider);
    return Column(
      children: [
        SessionHeaderBar(session: widget.session),
        const PosViewToggle(),
        Expanded(
          child: view == PosView.onlineOrders
              ? const OnlineOrdersView()
              : register,
        ),
      ],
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
        // Nothing has been settled, so closing an online tab simply hands the
        // order back to the Online Orders list — say so, rather than warning
        // about discarding something that isn't lost.
        final isOnline = tab.isOnlineOrder;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(isOnline ? 'Put the order back?' : 'Discard order?'),
            content: Text(isOnline
                ? '${tab.label} goes back to the Online Orders list. Nothing is '
                    'charged and any changes you made here are dropped.'
                : '${tab.label} has ${tab.itemCount} item(s). Discard it?'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor:
                        isOnline ? AppColors.brand700 : AppColors.danger),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(isOnline ? 'Put it back' : 'Discard'),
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
              ref.read(posBrowseAllProvider.notifier).state = false;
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
    final selected = ref.watch(posCategoryProvider);
    final group = ref.watch(posGroupProvider);
    final cats = posScopedCategories(ref);
    // The shop's POS design text size (1.0 unless they changed it).
    final scale = ref.watch(posDesignProvider).textSize.scale;
    if (cats.isEmpty) return const SizedBox.shrink();

    final groupLabel = posGroupLabel(group);

    return SizedBox(
      height: scale > 1 ? 44 + (scale - 1) * 30 : 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: cats.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          if (i == 0) {
            return _CategoryChip(
              label: group == null ? 'All' : 'All $groupLabel',
              selected: selected == null,
              scale: scale,
              onSelected: () =>
                  ref.read(posCategoryProvider.notifier).state = null,
            );
          }
          final c = cats[i - 1];
          return _CategoryChip(
            label: c.name,
            color: parsePosColor(c.color),
            selected: selected == c.id,
            scale: scale,
            onSelected: () =>
                ref.read(posCategoryProvider.notifier).state = c.id,
          );
        },
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.color,
    this.scale = 1.0,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;
  final Color? color;
  final double scale;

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
        // Only set when the shop changed the text size, so the default chip
        // keeps the theme's own size.
        fontSize: scale == 1.0 ? null : 14 * scale,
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
              Text(cart.activeTab.isOnlineOrder
                  ? cart.activeTab.label
                  : 'View cart'),
              MoneyText(cart.onlineTotals?.total ?? cart.subtotal,
                  color: Colors.white, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

/// The cart panel — line items, quantity steppers, totals, checkout button.
///
/// An accepted online order is served from this exact panel: its lines land in
/// the cart at the prices the customer was quoted, the cashier can adjust them
/// or add from the grid, and Charge settles the order.
class CartPanel extends ConsumerWidget {
  const CartPanel({super.key, required this.session});
  final POSSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartControllerProvider);
    final notifier = ref.read(cartControllerProvider.notifier);
    final order = cart.activeOnlineOrder;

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
                // Restoring the customer's own line-up is the undo for an edit
                // that went wrong — offered as soon as the cart differs.
                if (order != null && cart.activeTab.isEditedFromOnlineOrder)
                  TextButton.icon(
                    // Whatever catalog is already loaded; the order's own line
                    // snapshots stand in for anything missing, so this never
                    // waits on the network to undo a mis-tap.
                    onPressed: () => notifier.resetOnlineOrder(
                      ref.read(posCatalogProvider).valueOrNull ?? const [],
                    ),
                    icon: const Icon(Icons.undo_rounded, size: 18),
                    label: const Text('Reset'),
                  ),
                if (!cart.isEmpty)
                  TextButton.icon(
                    onPressed: notifier.clear,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('Clear'),
                  ),
              ],
            ),
          ),
          if (order != null) _OnlineOrderBanner(order: order),
          Expanded(
            child: cart.isEmpty
                ? EmptyState(
                    title: 'Cart is empty',
                    message: order == null
                        ? 'Tap products to add them to the sale.'
                        : 'Every line was removed. Add products, or tap Reset to '
                            'put the customer’s order back.',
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
                        onAdd: () => notifier.increment(line.key),
                        onRemove: () => notifier.decrement(line.key),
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

/// Who the online order in the cart belongs to and how it leaves the counter —
/// the details the cashier needs while serving it, without leaving the register.
class _OnlineOrderBanner extends StatelessWidget {
  const _OnlineOrderBanner({required this.order});
  final DeliveryOrder order;

  @override
  Widget build(BuildContext context) {
    final name = (order.customer?.name.trim().isNotEmpty ?? false)
        ? order.customer!.name.trim()
        : 'Online customer';
    final phone = order.customer?.phone?.trim() ?? '';
    final address = order.deliveryAddress.trim();
    final note = order.customerNotes?.trim() ?? '';
    final fulfillment = switch (order.orderType) {
      OrderType.delivery => (label: 'Delivery', tone: StatusTone.info),
      OrderType.takeAway => (label: 'Pickup', tone: StatusTone.warning),
      OrderType.dineIn => (label: 'Dine-in', tone: StatusTone.neutral),
      null => (label: 'Online', tone: StatusTone.neutral),
    };

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.cream300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(order.orderNumber,
                  style: AppTypography.mono(size: 13, weight: FontWeight.w700)),
              const SizedBox(width: 6),
              StatusChip(fulfillment.label, tone: fulfillment.tone),
              const Spacer(),
              StatusChip(
                order.isPaid ? 'Paid online' : 'Unpaid',
                tone: order.isPaid ? StatusTone.success : StatusTone.warning,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            phone.isEmpty ? name : '$name · $phone',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.charcoal800,
            ),
          ),
          // Only a delivery carries a real address (the storefront stores
          // 'PICKUP' / 'DINE_IN' in that field otherwise).
          if (order.orderType == OrderType.delivery && address.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              address,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
          if (note.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.sticky_note_2_outlined,
                    size: 14, color: AppColors.warning),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    note,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal700),
                  ),
                ),
              ],
            ),
          ],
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
        // A line with options or a note is taller: keep its buttons level with
        // the dish's name rather than floating in the middle. A plain line is
        // unchanged.
        crossAxisAlignment: line.isPlain
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(line.product.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                // The QUOTED price for a line that came from an online order —
                // what the customer will actually be charged — not today's
                // catalog price.
                MoneyText(line.unitPrice,
                    size: 13, weight: FontWeight.w400, color: AppColors.charcoal500),
                // What the customer chose and wrote online: the cashier packs
                // from this screen once the order is on the register.
                if (line.modifierNames.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  for (final name in line.modifierNames)
                    Text(
                      '+ $name',
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: AppColors.charcoal500,
                      ),
                    ),
                ],
                if (line.note != null) ...[
                  const SizedBox(height: 3),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.sticky_note_2_outlined,
                          size: 14, color: AppColors.warning),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          line.note!,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: AppColors.charcoal700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          // One group, centred within itself, so the total stays level with
          // the buttons on a tall line too.
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StepperButton(icon: Icons.remove_rounded, onTap: onRemove),
              SizedBox(
                width: 32,
                child: Text('${line.quantity}',
                    textAlign: TextAlign.center,
                    style:
                        AppTypography.mono(size: 15, weight: FontWeight.w700)),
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
    // An online order brings its own tax, delivery fee and coupon, so the
    // register shows the customer's full bill rather than just the goods.
    final online = cart.onlineTotals;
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
            if (online != null) ...[
              _totalRow('Subtotal', online.subtotal),
              if (online.couponDiscount > 0)
                _totalRow('Coupon', -online.couponDiscount,
                    color: AppColors.sage600),
              if (online.tax > 0) _totalRow('Tax', online.tax),
              if (online.deliveryFee > 0)
                _totalRow('Delivery fee', online.deliveryFee),
              const Divider(height: 18),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Total', style: AppTypography.display(size: 20)),
                MoneyText(online?.total ?? cart.subtotal, size: 22),
              ],
            ),
            if (online != null && online.alreadyPaid > 0) ...[
              const SizedBox(height: 6),
              _totalRow('Paid online', -online.alreadyPaid,
                  color: AppColors.sage600),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(online.needsRefund ? 'Refund due' : 'Amount due',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  MoneyText(
                    online.needsRefund ? -online.amountDue : online.amountDue,
                    size: 18,
                    color: online.needsRefund
                        ? AppColors.danger
                        : AppColors.charcoal900,
                  ),
                ],
              ),
            ],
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
                  builder: (_) => CheckoutSheet(
                    total: online?.total ?? cart.subtotal,
                    onlineOrder: cart.activeOnlineOrder,
                    alreadyPaid: online?.alreadyPaid ?? 0,
                  ),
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

  Widget _totalRow(String label, double amount, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 13, color: AppColors.charcoal600)),
            Text(
              '${amount < 0 ? '− ' : ''}${Formatters.money(amount.abs())}',
              style: AppTypography.mono(
                size: 13,
                weight: FontWeight.w600,
                color: color ?? AppColors.charcoal800,
              ),
            ),
          ],
        ),
      );
}
