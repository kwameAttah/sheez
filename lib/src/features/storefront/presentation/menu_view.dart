import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../application/storefront_cart_controller.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import 'modifier_sheet.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Screen "2 · Menu" from `design/storefront-prototype.html`: a warm storefront
/// menu with a sticky header, search, category chips, a two-column product
/// grid, and a floating "View cart" bar.
class MenuView extends ConsumerStatefulWidget {
  const MenuView({
    super.key,
    required this.slug,
    required this.onViewCart,
    this.bucketsOnly = false,
    this.onBack,
  });

  final String slug;
  final VoidCallback onViewCart;

  /// When true, show ONLY the tenant's buckets categories (the "Soups & Stew
  /// Buckets" section). When false (the regular menu), buckets categories are
  /// hidden — they live in their own storefront section.
  final bool bucketsOnly;

  /// Optional back affordance shown in the header (used by the buckets section
  /// to return to the welcome screen).
  final VoidCallback? onBack;

  @override
  ConsumerState<MenuView> createState() => _MenuViewState();
}

class _MenuViewState extends ConsumerState<MenuView> {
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
    final menuAsync = ref.watch(storeMenuProvider(widget.slug));
    final brandingAsync = ref.watch(storeBrandingProvider(widget.slug));
    final cart = ref.watch(storeCartProvider);

    final branding = brandingAsync.asData?.value;
    final storeName = branding?.name ?? 'Menu';
    final symbol = branding?.currencySymbol ?? '₵';
    final logoUrl = branding?.logo;

    return ColoredBox(
      color: Sf.cream50,
      child: SafeArea(
        bottom: false,
        child: menuAsync.when(
          loading: () => _Frame(
            storeName: storeName,
            logoUrl: logoUrl,
            symbol: symbol,
            cart: cart,
            onCart: widget.onViewCart,
            onSearch: _onSearch,
            searchController: _searchController,
            onBack: widget.onBack,
            body: const _MenuSkeleton(),
          ),
          error: (_, __) => _Frame(
            storeName: storeName,
            logoUrl: logoUrl,
            symbol: symbol,
            cart: cart,
            onCart: widget.onViewCart,
            onSearch: _onSearch,
            searchController: _searchController,
            onBack: widget.onBack,
            body: _ErrorState(
              onRetry: () => ref.invalidate(storeMenuProvider(widget.slug)),
            ),
          ),
          data: (menu) => _MenuBody(
            menu: menu,
            storeName: storeName,
            logoUrl: logoUrl,
            symbol: symbol,
            cart: cart,
            query: _query,
            categoryId: _categoryId,
            bucketsOnly: widget.bucketsOnly,
            onBack: widget.onBack,
            searchController: _searchController,
            onSearch: _onSearch,
            onSelectCategory: (id) => setState(() => _categoryId = id),
            onCart: widget.onViewCart,
          ),
        ),
      ),
    );
  }

  void _onSearch(String value) => setState(() => _query = value);
}

/// Shared chrome (header + search) wrapped around an arbitrary [body], used for
/// the loading and error states so the screen never looks empty.
class _Frame extends StatelessWidget {
  const _Frame({
    required this.storeName,
    required this.logoUrl,
    required this.symbol,
    required this.cart,
    required this.onCart,
    required this.onSearch,
    required this.searchController,
    required this.body,
    this.onBack,
  });

  final String storeName;
  final String? logoUrl;
  final String symbol;
  final StoreCartState cart;
  final VoidCallback onCart;
  final ValueChanged<String> onSearch;
  final TextEditingController searchController;
  final Widget body;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _Header(
          storeName: storeName,
          logoUrl: logoUrl,
          cartCount: cart.itemCount,
          onCart: onCart,
          onBack: onBack,
        ),
        _SearchField(controller: searchController, onChanged: onSearch),
        const SizedBox(height: 12),
        Expanded(child: body),
      ],
    );
  }
}

class _MenuBody extends ConsumerWidget {
  const _MenuBody({
    required this.menu,
    required this.storeName,
    required this.logoUrl,
    required this.symbol,
    required this.cart,
    required this.query,
    required this.categoryId,
    required this.bucketsOnly,
    this.onBack,
    required this.searchController,
    required this.onSearch,
    required this.onSelectCategory,
    required this.onCart,
  });

  final MenuResponse menu;
  final String storeName;
  final String? logoUrl;
  final String symbol;
  final StoreCartState cart;
  final String query;
  final String? categoryId;
  final bool bucketsOnly;
  final VoidCallback? onBack;
  final TextEditingController searchController;
  final ValueChanged<String> onSearch;
  final ValueChanged<String?> onSelectCategory;
  final VoidCallback onCart;

  /// Categories shown in this view: buckets-only mode keeps just the buckets
  /// categories; the regular menu hides them (they have their own section).
  List<MenuCategory> get _cats => menu.categories
      .where((c) => bucketsOnly ? c.isBuckets : !c.isBuckets)
      .toList();

  /// The "All"/search product pool for this view. Uncategorized items belong to
  /// the regular menu only, never the buckets section.
  List<MenuProduct> get _pool => bucketsOnly
      ? _cats.expand((c) => c.products).toList()
      : [..._cats.expand((c) => c.products), ...menu.uncategorized];

  /// Visible products: a search filters across this view's pool; otherwise the
  /// selected category (or everything when "All").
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

    return Stack(
      children: [
        Column(
          children: [
            _Header(
              storeName: storeName,
              logoUrl: logoUrl,
              cartCount: cart.itemCount,
              onCart: onCart,
              onBack: onBack,
            ),
            _SearchField(controller: searchController, onChanged: onSearch),
            _CategoryChips(
              categories: _cats,
              selectedId: categoryId,
              onSelect: onSelectCategory,
            ),
            Expanded(
              child: products.isEmpty
                  ? const _EmptyState()
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        // 2 columns on phones, 3 on tablets, 4 on desktop.
                        final columns = constraints.maxWidth >= 980
                            ? 4
                            : constraints.maxWidth >= 640
                                ? 3
                                : 2;
                        return GridView.builder(
                          padding: const EdgeInsets.fromLTRB(18, 2, 18, 120),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            mainAxisSpacing: 13,
                            crossAxisSpacing: 13,
                            // Tuned so the image + name (2 lines) + price
                            // row fit.
                            mainAxisExtent: 188,
                          ),
                          itemCount: products.length,
                          itemBuilder: (_, i) => _ProductCard(
                            product: products[i],
                            symbol: symbol,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
        if (!cart.isEmpty)
          Positioned(
            left: 16,
            right: 16,
            bottom: 18,
            child: _CartBar(
              count: cart.itemCount,
              subtotal: cart.subtotal,
              symbol: symbol,
              onTap: onCart,
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Header / search / chips
// ---------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({
    required this.storeName,
    required this.logoUrl,
    required this.cartCount,
    required this.onCart,
    this.onBack,
  });

  final String storeName;
  final String? logoUrl;
  final int cartCount;
  final VoidCallback onCart;
  final VoidCallback? onBack;

  /// First letters of the first two words, e.g. "Africon Kitchen" -> "AK".
  String get _monogram {
    final words = storeName
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      final w = words.first;
      return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  Widget _monogramBox(BrandPalette brand) {
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: brand.gradient,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Text(
        _monogram,
        style: Sf.display(16, color: Colors.white),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
      child: Row(
        children: [
          if (onBack != null) ...[
            InkWell(
              onTap: onBack,
              borderRadius: BorderRadius.circular(12),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child:
                    Icon(Icons.arrow_back_rounded, size: 22, color: Sf.ink700),
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (logoUrl != null && logoUrl!.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Image.network(
                logoUrl!,
                width: 40,
                height: 40,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => _monogramBox(brand),
              ),
            )
          else
            _monogramBox(brand),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  storeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Sf.display(16.5, height: 1.1),
                ),
                Text('Pickup · Delivery', style: Sf.body(11.5, color: Sf.ink400)),
              ],
            ),
          ),
          const SizedBox(width: 11),
          _CartButton(count: cartCount, onTap: onCart),
        ],
      ),
    );
  }
}

class _CartButton extends StatelessWidget {
  const _CartButton({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return SizedBox(
      width: 48,
      height: 48,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(13),
            child: InkWell(
              borderRadius: BorderRadius.circular(13),
              onTap: onTap,
              child: Ink(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: Sf.surface,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: Sf.cream200),
                  boxShadow: Sf.warmShadow,
                ),
                child: const Icon(
                  Icons.shopping_cart_outlined,
                  size: 18,
                  color: Sf.ink700,
                ),
              ),
            ),
          ),
          if (count > 0)
            Positioned(
              top: -2,
              right: -2,
              child: Container(
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: brand.brand600,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$count',
                  style: Sf.body(11, weight: FontWeight.w700, color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        decoration: BoxDecoration(
          color: Sf.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Sf.cream200),
          boxShadow: Sf.warmShadow,
        ),
        child: Row(
          children: [
            const Icon(Icons.search_rounded, size: 20, color: Sf.ink400),
            const SizedBox(width: 9),
            Expanded(
              child: TextField(
                controller: controller,
                onChanged: onChanged,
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
          ],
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
  const _ProductCard({required this.product, required this.symbol});

  final MenuProduct product;
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Sf.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Sf.cream200),
        boxShadow: Sf.warmShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SfProductImage(
              url: product.image,
              seed: product.name,
              height: 96,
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
                        style: Sf.body(13.8, weight: FontWeight.w600, height: 1.25),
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
                        _AddControl(product: product, symbol: symbol),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The add affordance in a product card: opens the modifier sheet for products
/// with options, otherwise a quick `+` that grows into a `− qty +` stepper.
class _AddControl extends ConsumerWidget {
  const _AddControl({required this.product, required this.symbol});

  final MenuProduct product;
  final String symbol;

  /// Cart line signature for a no-modifier product (empty modifier set).
  String get _sig => '${product.id}#';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (product.hasModifiers) {
      return _AddButton(
        onTap: () async {
          final result = await showModifierSheet(context, product, symbol: symbol);
          if (result != null) {
            ref.read(storeCartProvider.notifier).add(product, modifiers: result);
          }
        },
      );
    }

    final qty = ref.watch(
      storeCartProvider.select((s) => s.lines
          .where((l) => l.product.id == product.id)
          .fold<int>(0, (sum, l) => sum + l.quantity)),
    );

    if (qty == 0) {
      return _AddButton(
        onTap: () => ref.read(storeCartProvider.notifier).add(product),
      );
    }
    return _Stepper(
      quantity: qty,
      onIncrement: () => ref.read(storeCartProvider.notifier).incrementSig(_sig),
      onDecrement: () => ref.read(storeCartProvider.notifier).decrementSig(_sig),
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
              style: Sf.body(14, weight: FontWeight.w700, color: brand.brand700),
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
  });

  final int count;
  final double subtotal;
  final String symbol;
  final VoidCallback onTap;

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
                    style:
                        Sf.body(12.5, weight: FontWeight.w700, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 9),
                Text(
                  'View cart',
                  style: Sf.body(14, weight: FontWeight.w600, color: Colors.white),
                ),
                const Spacer(),
                SfPriceText(
                  subtotal,
                  symbol: symbol,
                  size: 15,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right_rounded,
                    size: 22, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / error states
// ---------------------------------------------------------------------------

/// Shimmer placeholder for the product grid while the menu loads — a warm
/// skeleton in place of a bare spinner.
class _MenuSkeleton extends StatelessWidget {
  const _MenuSkeleton();

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: const ShimmerEffect(
        baseColor: Sf.cream200,
        highlightColor: Sf.cream50,
        duration: Duration(milliseconds: 1100),
      ),
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(18, 2, 18, 120),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 220,
          mainAxisSpacing: 13,
          crossAxisSpacing: 13,
          mainAxisExtent: 188,
        ),
        itemCount: 6,
        itemBuilder: (_, __) => DecoratedBox(
          decoration: BoxDecoration(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Sf.cream200),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  decoration: const BoxDecoration(
                    color: Sf.cream100,
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                ),
              ),
              const Padding(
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
            ],
          ),
        ),
      ),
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
            const Icon(Icons.search_off_rounded, size: 44, color: Sf.ink400),
            const SizedBox(height: 12),
            Text(
              'Nothing on the menu here yet',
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
              icon: Icon(Icons.refresh_rounded, size: 18, color: brand.brand600),
              label: Text(
                'Try again',
                style: Sf.body(14.5, weight: FontWeight.w600, color: brand.brand600),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Sf.cream300),
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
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
