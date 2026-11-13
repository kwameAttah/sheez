import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../application/pre_order_cart_controller.dart';
import '../../storefront/presentation/modifier_sheet.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../application/pre_order_providers.dart';
import '../data/pre_order_models.dart';

/// The per-day menu for a link-only pre-order — forked from the storefront
/// `menu_view.dart`, with the menu sourced from [preOrderMenuProvider] and the
/// (separate) [preOrderCartProvider]. The store header is dropped (the
/// [PreOrderPage] owns the page chrome); a "Ordering for {date}" banner with a
/// Change → calendar action takes its place.
class PreOrderMenuView extends ConsumerStatefulWidget {
  const PreOrderMenuView({
    super.key,
    required this.creds,
    required this.date,
    required this.symbol,
    required this.onViewCart,
    required this.onChangeDate,
  });

  final PreOrderCreds creds;

  /// The selected day, UTC `YYYY-MM-DD`.
  final String date;
  final String symbol;
  final VoidCallback onViewCart;
  final VoidCallback onChangeDate;

  @override
  ConsumerState<PreOrderMenuView> createState() => _PreOrderMenuViewState();
}

class _PreOrderMenuViewState extends ConsumerState<PreOrderMenuView> {
  final _searchController = TextEditingController();

  /// `null` == the "All" chip; otherwise the selected category id.
  String? _categoryId;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final menuAsync = ref.watch(
      preOrderMenuProvider((creds: widget.creds, date: widget.date)),
    );
    final cart = ref.watch(preOrderCartProvider);

    return ColoredBox(
      color: Sf.cream50,
      // Cap the whole menu experience on wide screens; date banner, search,
      // chips, grid, and the floating cart bar share the same centered column.
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Sf.contentMaxWidth),
          child: menuAsync.when(
            loading: () => _Frame(
              date: widget.date,
              onChangeDate: widget.onChangeDate,
              searchController: _searchController,
              onSearch: _onSearch,
              body: const _MenuSkeleton(),
            ),
            error: (_, __) => _Frame(
              date: widget.date,
              onChangeDate: widget.onChangeDate,
              searchController: _searchController,
              onSearch: _onSearch,
              body: _ErrorState(
                onRetry: () => ref.invalidate(
                  preOrderMenuProvider((
                    creds: widget.creds,
                    date: widget.date,
                  )),
                ),
              ),
            ),
            data: (dayMenu) => _MenuBody(
              menu: dayMenu.menu,
              date: widget.date,
              symbol: widget.symbol,
              cart: cart,
              query: _query,
              categoryId: _categoryId,
              onChangeDate: widget.onChangeDate,
              searchController: _searchController,
              onSearch: _onSearch,
              onSelectCategory: (id) => setState(() => _categoryId = id),
              onCart: widget.onViewCart,
            ),
          ),
        ),
      ),
    );
  }

  void _onSearch(String value) => setState(() => _query = value);
}

/// Shared chrome (banner + search) wrapped around an arbitrary [body], used for
/// the loading and error states so the screen never looks empty.
class _Frame extends StatelessWidget {
  const _Frame({
    required this.date,
    required this.onChangeDate,
    required this.searchController,
    required this.onSearch,
    required this.body,
  });

  final String date;
  final VoidCallback onChangeDate;
  final TextEditingController searchController;
  final ValueChanged<String> onSearch;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 840;
        return Column(
          children: [
            if (wide)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: _OrderingForBanner(
                        date: date,
                        onChange: onChangeDate,
                        margin: EdgeInsets.zero,
                      ),
                    ),
                    const SizedBox(width: 14),
                    SizedBox(
                      width: 380,
                      child: _SearchField(
                        controller: searchController,
                        onChanged: onSearch,
                        margin: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              _OrderingForBanner(date: date, onChange: onChangeDate),
              _SearchField(controller: searchController, onChanged: onSearch),
              const SizedBox(height: 12),
            ],
            Expanded(child: body),
          ],
        );
      },
    );
  }
}

class _MenuBody extends ConsumerWidget {
  const _MenuBody({
    required this.menu,
    required this.date,
    required this.symbol,
    required this.cart,
    required this.query,
    required this.categoryId,
    required this.onChangeDate,
    required this.searchController,
    required this.onSearch,
    required this.onSelectCategory,
    required this.onCart,
  });

  final MenuResponse menu;
  final String date;
  final String symbol;
  final PreOrderCartState cart;
  final String query;
  final String? categoryId;
  final VoidCallback onChangeDate;
  final TextEditingController searchController;
  final ValueChanged<String> onSearch;
  final ValueChanged<String?> onSelectCategory;
  final VoidCallback onCart;

  List<MenuCategory> get _cats => menu.categories;

  /// The "All"/search product pool: every category's products plus the
  /// uncategorized items.
  List<MenuProduct> get _pool => [
    ..._cats.expand((c) => c.products),
    ...menu.uncategorized,
  ];

  /// Visible products: a search filters across the pool; otherwise the selected
  /// category (or everything when "All").
  List<MenuProduct> get _visibleProducts {
    final q = query.trim().toLowerCase();
    if (q.isNotEmpty) {
      return _pool.where((p) => p.name.toLowerCase().contains(q)).toList();
    }
    if (categoryId == null) return _pool;
    final cat = _cats.where((c) => c.id == categoryId);
    return cat.isEmpty ? const [] : cat.first.products;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final products = _visibleProducts;

    return LayoutBuilder(
      builder: (context, constraints) {
        // On wide screens the date banner and search field share one row; grid
        // geometry (columns, tile size, photo height) comes from the shared
        // SfMenuGrid spec.
        final wide = constraints.maxWidth >= 840;
        final spec = SfMenuGrid.of(constraints.maxWidth);
        return Stack(
          children: [
            Column(
              children: [
                if (wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: _OrderingForBanner(
                            date: date,
                            onChange: onChangeDate,
                            margin: EdgeInsets.zero,
                          ),
                        ),
                        const SizedBox(width: 14),
                        SizedBox(
                          width: 380,
                          child: _SearchField(
                            controller: searchController,
                            onChanged: onSearch,
                            margin: EdgeInsets.zero,
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  _OrderingForBanner(date: date, onChange: onChangeDate),
                  _SearchField(
                    controller: searchController,
                    onChanged: onSearch,
                  ),
                ],
                _CategoryChips(
                  categories: _cats,
                  selectedId: categoryId,
                  onSelect: onSelectCategory,
                ),
                Expanded(
                  child: products.isEmpty
                      ? const _EmptyState()
                      : GridView.builder(
                          padding: SfMenuGrid.padding,
                          gridDelegate: spec.delegate,
                          itemCount: products.length,
                          itemBuilder: (_, i) => _ProductCard(
                            product: products[i],
                            symbol: symbol,
                            date: date,
                            imageHeight: spec.imageHeight,
                          ),
                        ),
                ),
              ],
            ),
            if (!cart.isEmpty)
              Positioned(
                left: 18,
                right: 18,
                bottom: 18,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AddAnotherDayButton(onTap: onChangeDate),
                    const SizedBox(height: 10),
                    _CartBar(
                      count: cart.totalItemCount,
                      subtotal: cart.grandSubtotal,
                      dayCount: cart.orderedDates.length,
                      symbol: symbol,
                      onTap: onCart,
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Banner / search / chips
// ---------------------------------------------------------------------------

/// The delivery-day context card: a brand-tinted calendar badge, an
/// "ORDERING FOR" eyebrow over the date in display type, and a Change pill
/// back to the calendar.
class _OrderingForBanner extends StatelessWidget {
  const _OrderingForBanner({
    required this.date,
    required this.onChange,
    this.margin = const EdgeInsets.fromLTRB(18, 14, 18, 12),
  });

  final String date;
  final VoidCallback onChange;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Padding(
      padding: margin,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: Sf.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Sf.cream200),
          boxShadow: Sf.warmShadow,
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: brand.brand50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(Icons.event_rounded, size: 18, color: brand.brand600),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('ORDERING FOR', style: Sf.label(10.5)),
                  const SizedBox(height: 1),
                  Text(
                    _formatDeliveryDate(date),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.display(15.5, height: 1.15),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Material(
              color: brand.brand50,
              borderRadius: BorderRadius.circular(Sf.radiusPill),
              child: InkWell(
                onTap: onChange,
                borderRadius: BorderRadius.circular(Sf.radiusPill),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Text(
                    'Change',
                    style: Sf.body(
                      13,
                      weight: FontWeight.w700,
                      color: brand.brand600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({
    required this.controller,
    required this.onChanged,
    this.margin = const EdgeInsets.fromLTRB(18, 0, 18, 12),
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final EdgeInsetsGeometry margin;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  final _focusNode = FocusNode();
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() => setState(() {});

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final focused = _focusNode.hasFocus;
    final borderColor = focused
        ? brand.brand400
        : _hovered
        ? Sf.cream300
        : Sf.cream200;
    return Padding(
      padding: widget.margin,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          decoration: BoxDecoration(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
            boxShadow: [
              ...Sf.warmShadow,
              if (focused)
                BoxShadow(
                  color: brand.brand500.withValues(alpha: 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          child: Row(
            children: [
              const Icon(Icons.search_rounded, size: 20, color: Sf.ink400),
              const SizedBox(width: 9),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  onChanged: widget.onChanged,
                  cursorColor: brand.brand500,
                  style: Sf.body(14.5, color: Sf.ink900),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: 'Search the menu',
                    hintStyle: Sf.body(14.5, color: Sf.ink400),
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: widget.controller,
                builder: (_, value, __) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : InkWell(
                        borderRadius: BorderRadius.circular(Sf.radiusPill),
                        onTap: () {
                          widget.controller.clear();
                          widget.onChanged('');
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: Sf.ink400,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryChips extends StatelessWidget {
  const _CategoryChips({
    required this.categories,
    required this.selectedId,
    required this.onSelect,
  });

  final List<MenuCategory> categories;
  final String? selectedId;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) return const SizedBox(height: 4);
    return SizedBox(
      height: 50,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        children: [
          _Chip(
            label: 'All',
            active: selectedId == null,
            onTap: () => onSelect(null),
          ),
          for (final c in categories) ...[
            const SizedBox(width: 8),
            _Chip(
              label: c.name,
              active: selectedId == c.id,
              onTap: () => onSelect(c.id),
            ),
          ],
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.active, required this.onTap});

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: active ? brand.brand500 : Sf.surface,
      borderRadius: BorderRadius.circular(Sf.radiusPill),
      child: InkWell(
        borderRadius: BorderRadius.circular(Sf.radiusPill),
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            color: active ? brand.brand500 : Sf.surface,
            borderRadius: BorderRadius.circular(Sf.radiusPill),
            border: Border.all(color: active ? brand.brand500 : Sf.cream200),
            boxShadow: active
                ? const [
                    BoxShadow(
                      color: Color(0x4DEE8420),
                      blurRadius: 14,
                      offset: Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            child: Center(
              child: Text(
                label,
                style: Sf.body(
                  13.5,
                  weight: FontWeight.w600,
                  color: active ? Colors.white : Sf.ink600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Product card
// ---------------------------------------------------------------------------

class _ProductCard extends ConsumerWidget {
  const _ProductCard({
    required this.product,
    required this.symbol,
    required this.date,
    required this.imageHeight,
  });

  final MenuProduct product;
  final String symbol;
  final String date;

  /// Photo height computed by [SfMenuGrid] so it scales 3:2 with tile width.
  final double imageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SfMenuCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SfProductImage(
            url: product.image,
            seed: product.name,
            height: imageHeight,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.body(
                        13.8,
                        weight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(
                        child: SfPriceText(
                          product.sellingPrice,
                          symbol: symbol,
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _AddControl(product: product, symbol: symbol, date: date),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The add affordance: opens the modifier sheet for products with options,
/// otherwise a quick `+` that grows into a `− qty +` stepper.
class _AddControl extends ConsumerWidget {
  const _AddControl({
    required this.product,
    required this.symbol,
    required this.date,
  });

  final MenuProduct product;
  final String symbol;
  final String date;

  /// Cart line signature for a no-modifier product (empty modifier set).
  String get _sig => '${product.id}#';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (product.hasModifiers) {
      return _AddButton(
        onTap: () async {
          final result = await showItemSheet(
            context,
            product,
            symbol: symbol,
          );
          if (result != null) {
            ref
                .read(preOrderCartProvider.notifier)
                .add(
                  date, product,
                  modifiers: result.modifiers,
                  quantity: result.quantity,
                  notes: result.notes,
                );
          }
        },
      );
    }

    final qty = ref.watch(
      preOrderCartProvider.select((s) => s.quantityOfProduct(date, product.id)),
    );

    if (qty == 0) {
      return _AddButton(
        onTap: () => ref.read(preOrderCartProvider.notifier).add(date, product),
      );
    }
    return _Stepper(
      quantity: qty,
      onIncrement: () =>
          ref.read(preOrderCartProvider.notifier).incrementSig(date, _sig),
      onDecrement: () =>
          ref.read(preOrderCartProvider.notifier).decrementSig(date, _sig),
    );
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: brand.brand500,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Ink(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: brand.brand500,
            borderRadius: BorderRadius.circular(11),
            boxShadow: const [
              BoxShadow(
                color: Color(0x57EE8420),
                blurRadius: 12,
                offset: Offset(0, 5),
              ),
            ],
          ),
          child: const Icon(Icons.add_rounded, size: 21, color: Colors.white),
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.quantity,
    required this.onIncrement,
    required this.onDecrement,
  });

  final int quantity;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      decoration: BoxDecoration(
        color: brand.brand50,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFF1D6B3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepButton(icon: Icons.remove_rounded, onTap: onDecrement),
          SizedBox(
            width: 22,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: Sf.body(
                14,
                weight: FontWeight.w700,
                color: brand.brand700,
              ),
            ),
          ),
          _StepButton(icon: Icons.add_rounded, onTap: onIncrement),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: SizedBox(
        width: 30,
        height: 32,
        child: Icon(icon, size: 18, color: brand.brand700),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Floating cart bar
// ---------------------------------------------------------------------------

class _CartBar extends StatelessWidget {
  const _CartBar({
    required this.count,
    required this.subtotal,
    required this.symbol,
    required this.onTap,
    this.dayCount = 1,
  });

  final int count;
  final double subtotal;
  final String symbol;
  final VoidCallback onTap;

  /// How many days the basket spans — appended to the label when >1.
  final int dayCount;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: brand.gradient,
        borderRadius: BorderRadius.circular(18),
        boxShadow: brand.ctaShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
            child: Row(
              children: [
                Container(
                  constraints: const BoxConstraints(minWidth: 22),
                  height: 22,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$count',
                    style: Sf.body(
                      12.5,
                      weight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Text(
                  dayCount > 1 ? 'View cart · $dayCount days' : 'View cart',
                  style: Sf.body(
                    14,
                    weight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                SfPriceText(
                  subtotal,
                  symbol: symbol,
                  size: 15,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 22,
                  color: Colors.white,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "+ Add another day" — jumps back to the calendar to build another day's
/// basket without losing the current ones.
class _AddAnotherDayButton extends StatelessWidget {
  const _AddAnotherDayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: Sf.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: brand.brand500.withValues(alpha: 0.35)),
            boxShadow: Sf.warmShadow,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_rounded, size: 18, color: brand.brand500),
              const SizedBox(width: 6),
              Text(
                'Add another day',
                style: Sf.body(
                  13.5,
                  weight: FontWeight.w600,
                  color: brand.brand500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / error / skeleton states
// ---------------------------------------------------------------------------

class _MenuSkeleton extends StatelessWidget {
  const _MenuSkeleton();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Same geometry as the loaded grid so nothing jumps when data lands.
        final spec = SfMenuGrid.of(constraints.maxWidth);
        return Skeletonizer(
          enabled: true,
          effect: const ShimmerEffect(
            baseColor: Sf.cream200,
            highlightColor: Sf.cream50,
            duration: Duration(milliseconds: 1100),
          ),
          child: GridView.builder(
            padding: SfMenuGrid.padding,
            gridDelegate: spec.delegate,
            itemCount: 8,
            itemBuilder: (_, __) => DecoratedBox(
              decoration: BoxDecoration(
                color: Sf.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Sf.cream200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: spec.imageHeight,
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Sf.cream100,
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(20),
                        ),
                      ),
                    ),
                  ),
                  const Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(12, 11, 12, 13),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Product name'),
                          SizedBox(height: 8),
                          Text('₵00'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_meals_rounded, size: 44, color: Sf.ink400),
            const SizedBox(height: 12),
            Text(
              'No menu items available for this day.',
              textAlign: TextAlign.center,
              style: Sf.body(14.5, color: Sf.ink600),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 48, color: Sf.ink400),
            const SizedBox(height: 14),
            Text(
              "We couldn't load the menu",
              textAlign: TextAlign.center,
              style: Sf.display(18),
            ),
            const SizedBox(height: 6),
            Text(
              'Check your connection and try again.',
              textAlign: TextAlign.center,
              style: Sf.body(13.5, color: Sf.ink600),
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: Icon(
                Icons.refresh_rounded,
                size: 18,
                color: brand.brand600,
              ),
              label: Text(
                'Try again',
                style: Sf.body(
                  14.5,
                  weight: FontWeight.w600,
                  color: brand.brand600,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Sf.cream300),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Sf.radiusInput),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Monday, 7 July" from a UTC `YYYY-MM-DD`.
String _formatDeliveryDate(String ymd) {
  final parts = ymd.split('-');
  if (parts.length < 3) return ymd;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return ymd;
  return DateFormat('EEEE, d MMMM').format(DateTime.utc(y, m, d));
}
