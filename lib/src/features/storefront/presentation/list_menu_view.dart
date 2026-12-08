import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../application/storefront_cart_controller.dart';
import '../application/storefront_list_geometry.dart';
import '../application/storefront_menu_tree.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import 'menu_parts.dart';
import 'modifier_sheet.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Storefront layout 4 · "List": the whole menu on one long page, the way the
/// delivery apps show a restaurant. Category tabs stay pinned at the top; a tab
/// jumps to its heading and the highlighted tab follows the scroll. Each item
/// is a row — name, description and price on the left, its photo on the right
/// with the Add button on it — and tapping a row opens the item page.
///
/// The sections come from [buildListSections]: the same tree "Menu sections"
/// uses (the POS categories, or the shop's custom menu), flattened. Items the
/// shop features (Marketing › Storefront showcase) carry a "Popular" badge.
/// Only the look differs from the other designs — the cart, the item page and
/// checkout are the shared ones.
class ListMenuView extends ConsumerStatefulWidget {
  const ListMenuView({
    super.key,
    required this.slug,
    required this.onViewCart,
    this.onBack,
  });

  final String slug;
  final VoidCallback onViewCart;

  /// Back to the welcome screen (header arrow).
  final VoidCallback? onBack;

  @override
  ConsumerState<ListMenuView> createState() => _ListMenuViewState();
}

class _ListMenuViewState extends ConsumerState<ListMenuView> {
  final _searchController = TextEditingController();
  final _scroll = ScrollController();
  final _tabsScroll = ScrollController();

  /// The header + search block that scrolls away above the tabs. Measured
  /// after layout: a section's scroll position is this plus its own offset.
  final _topKey = GlobalKey();
  double _topExtent = 132;

  String _query = '';

  /// The highlighted tab.
  int _active = 0;

  /// A tab was tapped and the page is still travelling to it: the scroll must
  /// not drag the highlight through every section on the way, and a section
  /// too short to reach the top must keep the tab the customer tapped.
  bool _travelling = false;

  ListMenuGeometry? _geometry;
  List<GlobalKey> _tabKeys = const [];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    _tabsScroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  void _measureTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _topKey.currentContext?.findRenderObject();
      if (box is RenderBox && box.hasSize) _topExtent = box.size.height;
    });
  }

  void _onScroll() {
    final g = _geometry;
    if (g == null || g.length == 0 || _travelling || !_scroll.hasClients) {
      return;
    }
    final position = _scroll.position;
    // At the very bottom the last sections can never reach the top, so the
    // last one is where the customer is.
    final atBottom =
        position.maxScrollExtent > 0 &&
        position.pixels >= position.maxScrollExtent - 1;
    final next = atBottom
        ? g.length - 1
        // A few pixels of grace so a heading sitting right under the tabs
        // already counts as reached.
        : g.sectionAt(position.pixels - _topExtent + 8);
    if (next != _active) {
      setState(() => _active = next);
      _revealTab(next);
    }
  }

  Future<void> _goTo(int index) async {
    final g = _geometry;
    if (g == null || !_scroll.hasClients) return;
    setState(() {
      _active = index;
      _travelling = true;
    });
    _revealTab(index);
    final position = _scroll.position;
    final target = (_topExtent + g.offsets[index]).clamp(
      0.0,
      position.maxScrollExtent,
    );
    await _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
    if (mounted) _travelling = false;
  }

  /// Keep the highlighted tab on screen in the strip.
  void _revealTab(int index) {
    if (index >= _tabKeys.length) return;
    final ctx = _tabKeys[index].currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: .5,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final menuAsync = ref.watch(storeMenuProvider(widget.slug));
    final branding = ref.watch(storeBrandingProvider(widget.slug)).valueOrNull;
    final cart = ref.watch(storeCartProvider);

    final symbol = branding?.currencySymbol ?? '₵';
    final browseOnly = branding != null && !branding.takeOrders;
    final searching = _query.trim().isNotEmpty;
    _measureTop();

    // Device / browser Back clears a search before it ever leaves the store.
    return PopScope(
      canPop: !searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _clearSearch();
      },
      child: ColoredBox(
        color: Sf.cream50,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sf.contentMaxWidth),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final columns = ListMenuGeometry.columnsFor(
                    constraints.maxWidth,
                  );
                  return Stack(
                    children: [
                      Positioned.fill(
                        child: menuAsync.when(
                          loading: () {
                            _geometry = null;
                            return _page(branding, browseOnly, cart, const [
                              _RowsSkeleton(),
                            ]);
                          },
                          error: (_, __) {
                            _geometry = null;
                            return _page(branding, browseOnly, cart, [
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: SfMenuError(
                                  onRetry: () => ref.invalidate(
                                    storeMenuProvider(widget.slug),
                                  ),
                                ),
                              ),
                            ]);
                          },
                          data: (menu) => RefreshIndicator(
                            color: BrandScope.of(context).brand500,
                            onRefresh: () => ref.refresh(
                              storeMenuProvider(widget.slug).future,
                            ),
                            child: _page(
                              branding,
                              browseOnly,
                              cart,
                              _content(
                                menu,
                                branding,
                                symbol,
                                browseOnly,
                                columns,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (browseOnly)
                        Positioned(
                          left: 18,
                          right: 18,
                          bottom: 18,
                          child: SfCallBar(phone: branding.phone),
                        )
                      else if (!cart.isEmpty)
                        Positioned(
                          left: 18,
                          right: 18,
                          bottom: 18,
                          child: SfCartBar(
                            count: cart.itemCount,
                            subtotal: cart.subtotal,
                            symbol: symbol,
                            onTap: widget.onViewCart,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Header + search scroll away; the tab strip in [slivers] stays pinned.
  Widget _page(
    StoreBranding? branding,
    bool browseOnly,
    StoreCartState cart,
    List<Widget> slivers,
  ) {
    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            key: _topKey,
            mainAxisSize: MainAxisSize.min,
            children: [
              SfMenuHeader(
                storeName: branding?.name ?? 'Menu',
                logoUrl: branding?.logo,
                cartCount: cart.itemCount,
                onCart: widget.onViewCart,
                onBack: widget.onBack,
                subtitle: sfStatusLine(branding),
                statusDot: true,
                trailing: browseOnly
                    ? SfCallButton(phone: branding?.phone)
                    : null,
              ),
              SfSearchField(
                controller: _searchController,
                onChanged: (v) => setState(() => _query = v),
              ),
            ],
          ),
        ),
        ...slivers,
        // Room for the floating cart / call bar.
        const SliverToBoxAdapter(child: SizedBox(height: 116)),
      ],
    );
  }

  List<Widget> _content(
    MenuResponse menu,
    StoreBranding? branding,
    String symbol,
    bool browseOnly,
    int columns,
  ) {
    final sections = buildListSections(
      menu,
      branding?.menuSource ?? StoreMenuSource.pos,
    );
    if (sections.isEmpty) {
      _geometry = null;
      return const [
        SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty()),
      ];
    }
    final popular = menu.featuredIds.toSet();

    // Search ignores the sections: flat rows across every product.
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      _geometry = null;
      final seen = <String>{};
      final hits = [
        for (final s in sections)
          for (final p in s.products)
            if (p.name.toLowerCase().contains(q) && seen.add(p.id)) p,
      ];
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
            child: Text(
              hits.length == 1 ? '1 result' : '${hits.length} results',
              style: Sf.body(13, weight: FontWeight.w600, color: Sf.ink600),
            ),
          ),
        ),
        if (hits.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty())
        else
          _rows(hits, symbol, browseOnly, columns, popular),
      ];
    }

    final geometry = ListMenuGeometry(
      itemCounts: [for (final s in sections) s.products.length],
      columns: columns,
    );
    _geometry = geometry;
    if (_tabKeys.length != sections.length) {
      _tabKeys = [for (final _ in sections) GlobalKey()];
    }
    final active = _active.clamp(0, sections.length - 1);

    return [
      // One section needs no tabs: its heading already says what it is.
      if (sections.length > 1)
        SliverPersistentHeader(
          pinned: true,
          delegate: _PinnedTabs(
            child: _Tabs(
              controller: _tabsScroll,
              names: [for (final s in sections) s.name],
              keys: _tabKeys,
              active: active,
              onTap: _goTo,
            ),
          ),
        ),
      for (final s in sections) ...[
        SliverToBoxAdapter(
          child: SizedBox(
            height: ListMenuGeometry.headingExtent,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
                child: Semantics(
                  header: true,
                  child: Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.display(21),
                  ),
                ),
              ),
            ),
          ),
        ),
        _rows(s.products, symbol, browseOnly, columns, popular),
        const SliverToBoxAdapter(
          child: SizedBox(height: ListMenuGeometry.sectionGap),
        ),
      ],
    ];
  }

  Widget _rows(
    List<MenuProduct> products,
    String symbol,
    bool browseOnly,
    int columns,
    Set<String> popular,
  ) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 32,
          mainAxisExtent: ListMenuGeometry.rowExtent,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => _ListRow(
            product: products[i],
            symbol: symbol,
            canAdd: !browseOnly,
            popular: popular.contains(products[i].id),
          ),
          childCount: products.length,
        ),
      ),
    );
  }
}

/// Opens the item page and puts what the customer chose in the cart.
Future<void> _openItem(
  BuildContext context,
  WidgetRef ref,
  MenuProduct product,
  String symbol, {
  required bool popular,
}) async {
  final result = await showItemSheet(
    context,
    product,
    symbol: symbol,
    popular: popular,
  );
  if (result == null) return;
  ref
      .read(storeCartProvider.notifier)
      .add(
        product,
        modifiers: result.modifiers,
        quantity: result.quantity,
        notes: result.notes,
      );
}

// ---------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------

class _PinnedTabs extends SliverPersistentHeaderDelegate {
  _PinnedTabs({required this.child});

  final Widget child;

  @override
  double get minExtent => ListMenuGeometry.tabsExtent;
  @override
  double get maxExtent => ListMenuGeometry.tabsExtent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Sf.cream50,
        border: const Border(bottom: BorderSide(color: Sf.cream200)),
        boxShadow: overlapsContent
            ? const [
                BoxShadow(
                  color: Color(0x14183424),
                  blurRadius: 12,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: child,
    );
  }

  @override
  bool shouldRebuild(_PinnedTabs old) => old.child != child;
}

/// The strip of section names. Text tabs with an underline, not chips: a chip
/// filters, a tab takes you somewhere on the same page.
class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.controller,
    required this.names,
    required this.keys,
    required this.active,
    required this.onTap,
  });

  final ScrollController controller;
  final List<String> names;
  final List<GlobalKey> keys;
  final int active;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return SingleChildScrollView(
      controller: controller,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          for (var i = 0; i < names.length; i++)
            Semantics(
              key: keys[i],
              button: true,
              selected: i == active,
              child: InkWell(
                onTap: () => onTap(i),
                child: Container(
                  height: ListMenuGeometry.tabsExtent,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: i == active
                            ? brand.brand500
                            : Colors.transparent,
                        width: 2.5,
                      ),
                    ),
                  ),
                  child: Text(
                    names[i],
                    maxLines: 1,
                    style: Sf.body(
                      14.5,
                      weight: i == active ? FontWeight.w700 : FontWeight.w500,
                      color: i == active ? Sf.ink900 : Sf.ink600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Row
// ---------------------------------------------------------------------------

/// One item: name, description and price on the left; its photo on the right
/// with the Add button on its corner. No photo, no box — the text takes the
/// room and the Add button stands alone.
class _ListRow extends ConsumerWidget {
  const _ListRow({
    required this.product,
    required this.symbol,
    required this.canAdd,
    required this.popular,
  });

  static const _photo = 104.0;

  final MenuProduct product;
  final String symbol;
  final bool canAdd;
  final bool popular;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desc = product.description?.trim() ?? '';
    final hasPhoto = product.image != null && product.image!.isNotEmpty;
    final add = canAdd
        ? _ListAdd(product: product, symbol: symbol, popular: popular)
        : null;

    final row = Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Sf.cream200)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (popular) ...[
                  const SfPopularBadge(),
                  const SizedBox(height: 5),
                ],
                Text(
                  product.name,
                  // The badge takes a line's worth of room when there is a
                  // description to fit as well.
                  maxLines: popular && desc.isNotEmpty ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: Sf.body(15, weight: FontWeight.w700, height: 1.25),
                ),
                if (desc.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.body(
                      12.8,
                      weight: FontWeight.w400,
                      color: Sf.ink600,
                      height: 1.35,
                    ),
                  ),
                ],
                const Spacer(),
                SfPriceText(product.sellingPrice, symbol: symbol, size: 15.5),
              ],
            ),
          ),
          const SizedBox(width: 14),
          if (hasPhoto)
            Center(
              child: SizedBox(
                width: _photo,
                height: _photo,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: SfProductImage(
                        url: product.image,
                        seed: product.name,
                        height: _photo,
                        borderRadius: 14,
                      ),
                    ),
                    if (add != null)
                      Positioned(right: 6, bottom: 6, child: add),
                  ],
                ),
              ),
            )
          else if (add != null)
            Align(alignment: Alignment.bottomRight, child: add),
        ],
      ),
    );

    if (!canAdd) return row;
    // The whole row opens the item page — the photo, the full description,
    // the options, a note and how many.
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => _openItem(context, ref, product, symbol, popular: popular),
        child: row,
      ),
    );
  }
}

/// The Add control on a row. A plain item gets the quick `+` that grows into
/// `− qty +`; an item with options opens its page, and shows how many are in
/// the cart once there are some (they may be different plates).
class _ListAdd extends ConsumerWidget {
  const _ListAdd({
    required this.product,
    required this.symbol,
    required this.popular,
  });

  final MenuProduct product;
  final String symbol;
  final bool popular;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!product.hasModifiers) {
      return SfAddControl(product: product, symbol: symbol);
    }
    final qty = ref.watch(
      storeCartProvider.select(
        (s) => s.lines
            .where((l) => l.product.id == product.id)
            .fold<int>(0, (sum, l) => sum + l.quantity),
      ),
    );
    void open() => _openItem(context, ref, product, symbol, popular: popular);
    if (qty == 0) return SfAddButton(onTap: open);

    final brand = BrandScope.of(context);
    return Semantics(
      button: true,
      label: '$qty in cart. Add another',
      child: Material(
        color: brand.brand500,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: open,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: ExcludeSemantics(
                child: Text(
                  '$qty',
                  style: Sf.body(
                    14.5,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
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
// Loading
// ---------------------------------------------------------------------------

/// Row-shaped shimmer while the menu loads, so nothing jumps when it lands.
class _RowsSkeleton extends StatelessWidget {
  const _RowsSkeleton();

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 40, 18, 0),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (_, __) => Skeletonizer(
            enabled: true,
            effect: const ShimmerEffect(
              baseColor: Sf.cream200,
              highlightColor: Sf.cream50,
              duration: Duration(milliseconds: 1100),
            ),
            child: Container(
              height: ListMenuGeometry.rowExtent,
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // One line each, whatever the width: a wrapped
                        // placeholder would overflow the fixed row.
                        Text('Product name', maxLines: 1),
                        SizedBox(height: 6),
                        Text('A short description', maxLines: 1),
                        Spacer(),
                        Text('₵00.00', maxLines: 1),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Container(
                    width: 104,
                    height: 104,
                    decoration: BoxDecoration(
                      color: Sf.cream100,
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ],
              ),
            ),
          ),
          childCount: 5,
        ),
      ),
    );
  }
}
