import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../application/storefront_cart_controller.dart';
import '../application/storefront_menu_tree.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import 'menu_parts.dart';
import 'modifier_sheet.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Storefront layout 2 · "Menu sections": it reads like the till. Main menus
/// first (a tile each), then — inside one — sub-menu chips and grouped rows.
///
/// The tree comes from [buildMenuSections]: the POS groups and categories, or
/// the shop's own custom menu. Only the look differs from Classic — the cart,
/// the Add control, the modifier sheet and checkout are the shared ones.
class MenuSectionsView extends ConsumerStatefulWidget {
  const MenuSectionsView({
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
  ConsumerState<MenuSectionsView> createState() => _MenuSectionsViewState();
}

class _MenuSectionsViewState extends ConsumerState<MenuSectionsView> {
  final _searchController = TextEditingController();
  String _query = '';

  /// The open main menu, or null on the landing.
  String? _sectionId;

  /// The selected sub-menu inside [_sectionId]: a chip (null = "All"), or —
  /// when categories are cards — the category card opened (null = the cards).
  String? _subId;

  /// The shop shows a main menu's categories as cards: one more step, so Back
  /// walks items → category cards → main menus.
  bool _categoryCards = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _open(String id) => setState(() {
    _sectionId = id;
    _subId = null;
  });

  void _closeSection() => setState(() {
    _sectionId = null;
    _subId = null;
  });

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final menuAsync = ref.watch(storeMenuProvider(widget.slug));
    final branding = ref.watch(storeBrandingProvider(widget.slug)).valueOrNull;
    final cart = ref.watch(storeCartProvider);

    final symbol = branding?.currencySymbol ?? '₵';
    final browseOnly = branding != null && !branding.takeOrders;
    final searching = _query.trim().isNotEmpty;

    // Device / browser Back returns to the main menus (or clears a search)
    // before it ever leaves the store.
    _categoryCards = branding?.categoryStyle == StorefrontCategoryStyle.cards;
    return PopScope(
      canPop: _sectionId == null && !searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (searching) {
          _clearSearch();
        } else if (_categoryCards && _subId != null) {
          setState(() => _subId = null);
        } else {
          _closeSection();
        }
      },
      child: ColoredBox(
        color: Sf.cream50,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sf.contentMaxWidth),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: menuAsync.when(
                      loading: () => _scroll(branding, browseOnly, cart, const [
                        _TilesSkeleton(),
                      ]),
                      error: (_, __) => _scroll(branding, browseOnly, cart, [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: SfMenuError(
                            onRetry: () =>
                                ref.invalidate(storeMenuProvider(widget.slug)),
                          ),
                        ),
                      ]),
                      data: (menu) => RefreshIndicator(
                        color: BrandScope.of(context).brand500,
                        onRefresh: () =>
                            ref.refresh(storeMenuProvider(widget.slug).future),
                        child: _scroll(
                          branding,
                          browseOnly,
                          cart,
                          _content(menu, branding, symbol, browseOnly),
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
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Header + search scroll away; whatever [slivers] add (a pinned menu bar
  /// inside a section) stays.
  Widget _scroll(
    StoreBranding? branding,
    bool browseOnly,
    StoreCartState cart,
    List<Widget> slivers,
  ) {
    return CustomScrollView(
      // A new main menu starts scrolled to the top.
      key: PageStorageKey(
        'sections-${_sectionId ?? 'landing'}-${_query.isNotEmpty}'
        // With category cards, opening a category is a new screen too.
        '${_categoryCards ? '-${_subId ?? 'cards'}' : ''}',
      ),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: SfMenuHeader(
            storeName: branding?.name ?? 'Menu',
            logoUrl: branding?.logo,
            cartCount: cart.itemCount,
            onCart: widget.onViewCart,
            onBack: widget.onBack,
            subtitle: sfStatusLine(branding),
            statusDot: true,
            trailing: browseOnly ? SfCallButton(phone: branding?.phone) : null,
          ),
        ),
        SliverToBoxAdapter(
          child: SfSearchField(
            controller: _searchController,
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        ...slivers,
        const SliverToBoxAdapter(child: SizedBox(height: 116)),
      ],
    );
  }

  List<Widget> _content(
    MenuResponse menu,
    StoreBranding? branding,
    String symbol,
    bool browseOnly,
  ) {
    final sections = buildMenuSections(
      menu,
      branding?.menuSource ?? StoreMenuSource.pos,
    );
    if (sections.isEmpty) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty()),
      ];
    }
    final cards = branding?.itemStyle == StorefrontItemStyle.cards;

    // Search ignores the tree: flat rows across every product.
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      final seen = <String>{};
      final hits = [
        for (final s in sections)
          for (final p in s.products)
            if (p.name.toLowerCase().contains(q) && seen.add(p.id)) p,
      ];
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
            child: Text(
              hits.length == 1 ? '1 result' : '${hits.length} results',
              style: Sf.body(13, weight: FontWeight.w600, color: Sf.ink600),
            ),
          ),
        ),
        if (hits.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty())
        else
          _rows(hits, symbol, browseOnly, cards: cards),
      ];
    }

    final open = sections.where((s) => s.id == _sectionId).firstOrNull;
    if (open == null) return _landing(sections);
    return _inside(open, symbol, browseOnly, cards: cards);
  }

  // ---- landing --------------------------------------------------------------

  List<Widget> _landing(List<MenuSection> sections) {
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text('Menu', style: Sf.display(26, letterSpacing: -.3)),
              ),
              Text(
                sections.length == 1
                    ? '1 section'
                    : '${sections.length} sections',
                style: Sf.body(12.5, color: Sf.ink400),
              ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        sliver: SliverLayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.crossAxisExtent;
            final columns = w >= 820
                ? 4
                : w >= 520
                ? 3
                : 2;
            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                mainAxisExtent: 150,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _StaggerIn(
                  index: i,
                  child: _SectionTile(
                    section: sections[i],
                    onTap: () => _open(sections[i].id),
                  ),
                ),
                childCount: sections.length,
              ),
            );
          },
        ),
      ),
    ];
  }

  // ---- inside a main menu ------------------------------------------------------

  List<Widget> _inside(
    MenuSection section,
    String symbol,
    bool browseOnly, {
    required bool cards,
  }) {
    final hasCategories =
        section.subs.length >= 2 ||
        (section.subs.isNotEmpty && section.lead.isNotEmpty);
    final sub = section.subs.where((s) => s.id == _subId).firstOrNull;
    if (hasCategories && _categoryCards) {
      return sub == null
          ? _categoryCardsFor(section, symbol, browseOnly, cards: cards)
          : _categoryItems(section, sub, symbol, browseOnly, cards: cards);
    }
    final showChips = hasCategories;

    final body = <Widget>[];
    if (sub != null) {
      body.add(_rows(sub.products, symbol, browseOnly, cards: cards));
    } else {
      if (section.lead.isNotEmpty) {
        body.add(_rows(section.lead, symbol, browseOnly, cards: cards));
      }
      for (final s in section.subs) {
        body.add(
          SliverToBoxAdapter(
            child: _GroupHeading(name: s.name, count: s.products.length),
          ),
        );
        body.add(_rows(s.products, symbol, browseOnly, cards: cards));
      }
    }

    return [
      SliverPersistentHeader(
        pinned: true,
        delegate: _PinnedBar(
          extent: showChips ? 108 : 58,
          child: Column(
            children: [
              _SectionBar(
                name: section.name,
                count: section.itemCount,
                onBack: _closeSection,
              ),
              if (showChips)
                SizedBox(
                  height: 50,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                    children: [
                      SfChip(
                        label: 'All',
                        count: section.itemCount,
                        active: sub == null,
                        onTap: () => setState(() => _subId = null),
                      ),
                      for (final s in section.subs) ...[
                        const SizedBox(width: 8),
                        SfChip(
                          label: s.name,
                          count: s.products.length,
                          active: sub?.id == s.id,
                          onTap: () => setState(() => _subId = s.id),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 6)),
      ...body,
    ];
  }

  /// Categories as cards: a tile per category (the main-menu tile design, so
  /// the two steps read as one system), then any items the menu holds
  /// directly, under "Other items".
  List<Widget> _categoryCardsFor(
    MenuSection section,
    String symbol,
    bool browseOnly, {
    required bool cards,
  }) {
    final tiles = [
      for (final s in section.subs)
        MenuSection(
          id: s.id,
          name: s.name,
          colorHex: s.colorHex,
          lead: s.products,
        ),
    ];
    return [
      SliverPersistentHeader(
        pinned: true,
        delegate: _PinnedBar(
          extent: 58,
          child: _SectionBar(
            name: section.name,
            count: section.itemCount,
            onBack: _closeSection,
          ),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 6)),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        sliver: SliverLayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.crossAxisExtent;
            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: w >= 820
                    ? 4
                    : w >= 520
                    ? 3
                    : 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                mainAxisExtent: 150,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _StaggerIn(
                  index: i,
                  child: _SectionTile(
                    section: tiles[i],
                    onTap: () => setState(() => _subId = tiles[i].id),
                  ),
                ),
                childCount: tiles.length,
              ),
            );
          },
        ),
      ),
      if (section.lead.isNotEmpty) ...[
        SliverToBoxAdapter(
          child: _GroupHeading(name: 'Other items', count: section.lead.length),
        ),
        _rows(section.lead, symbol, browseOnly, cards: cards),
      ],
    ];
  }

  /// One category's items, opened from its card. Back returns to the cards.
  List<Widget> _categoryItems(
    MenuSection section,
    MenuSubSection sub,
    String symbol,
    bool browseOnly, {
    required bool cards,
  }) {
    return [
      SliverPersistentHeader(
        pinned: true,
        delegate: _PinnedBar(
          extent: 58,
          child: _SectionBar(
            name: sub.name,
            count: sub.products.length,
            backLabel: section.name,
            onBack: () => setState(() => _subId = null),
          ),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 6)),
      _rows(sub.products, symbol, browseOnly, cards: cards),
    ];
  }

  /// Menu rows: one column on phones, two from 700px. Or, when the shop picked
  /// "Cards", Classic's card grid: 2 across on phones, up to 4 on wide screens.
  Widget _rows(
    List<MenuProduct> products,
    String symbol,
    bool browseOnly, {
    required bool cards,
  }) {
    if (cards) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        sliver: SliverLayoutBuilder(
          builder: (context, constraints) {
            // SfMenuGrid sizes from the width INCLUDING its 18px side padding.
            final spec = SfMenuGrid.of(
              constraints.crossAxisExtent + SfMenuGrid.padding.horizontal,
            );
            return SliverGrid(
              gridDelegate: spec.delegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) => SfProductCard(
                  product: products[i],
                  symbol: symbol,
                  imageHeight: spec.imageHeight,
                  canAdd: !browseOnly,
                ),
                childCount: products.length,
              ),
            );
          },
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) => SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: constraints.crossAxisExtent >= 700 ? 2 : 1,
            mainAxisSpacing: 10,
            crossAxisSpacing: 12,
            mainAxisExtent: 112,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, i) => _MenuRow(
              product: products[i],
              symbol: symbol,
              canAdd: !browseOnly,
            ),
            childCount: products.length,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Landing tile
// ---------------------------------------------------------------------------

class _SectionTile extends StatefulWidget {
  const _SectionTile({required this.section, required this.onTap});

  final MenuSection section;
  final VoidCallback onTap;

  @override
  State<_SectionTile> createState() => _SectionTileState();
}

class _SectionTileState extends State<_SectionTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.section;
    final accent = sfAccentFor(s.id, s.colorHex);
    final photo = s.imageUrl;
    final hasPhoto = photo != null;
    final n = s.itemCount;
    final detail = [
      n == 1 ? '1 item' : '$n items',
      if (s.subs.length >= 2) '${s.subs.length} sub-menus',
    ].join(' · ');
    final thumbs = hasPhoto
        ? const <String>[]
        : s.products
              .map((p) => p.image)
              .whereType<String>()
              .where((u) => u.isNotEmpty)
              .take(3)
              .toList();
    final more = n - thumbs.length;
    final ink = hasPhoto ? Colors.white : Sf.ink900;

    return Semantics(
      button: true,
      label: '${s.name}, $detail',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            transform: _hovered
                ? Matrix4.translationValues(0, -2, 0)
                : Matrix4.identity(),
            decoration: BoxDecoration(
              color: Sf.surface,
              borderRadius: BorderRadius.circular(20),
              border: hasPhoto
                  ? null
                  : Border.all(color: _hovered ? Sf.cream300 : Sf.cream200),
              boxShadow: _hovered ? Sf.warmShadowHover : Sf.warmShadow,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(
                children: [
                  if (hasPhoto) ...[
                    Positioned.fill(
                      child: SfProductImage(
                        url: photo,
                        seed: s.name,
                        height: 150,
                      ),
                    ),
                    const Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [.3, 1],
                            colors: [Color(0x001F2A24), Color(0xD12A2118)],
                          ),
                        ),
                      ),
                    ),
                  ] else
                    // The menu's initial, huge and faint, bleeding off the corner.
                    Positioned(
                      right: -8,
                      bottom: -46,
                      child: ExcludeSemantics(
                        child: Text(
                          s.name.trim().isEmpty
                              ? ''
                              : s.name.trim()[0].toUpperCase(),
                          style: Sf.display(
                            150,
                            weight: FontWeight.w700,
                            color: accent.withValues(alpha: .11),
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 13, 13, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            for (var i = 0; i < thumbs.length; i++)
                              Align(
                                widthFactor: .72,
                                alignment: Alignment.centerLeft,
                                child: _Thumb(url: thumbs[i]),
                              ),
                            if (thumbs.isNotEmpty) const SizedBox(width: 10),
                            // "+N more" after the photos; the count itself is
                            // already in the line under the name.
                            if (thumbs.isNotEmpty && more > 0)
                              _CountChip(
                                label: '+$more',
                                color: accent,
                                onPhoto: hasPhoto,
                              ),
                            const Spacer(),
                            _Arrow(onPhoto: hasPhoto),
                          ],
                        ),
                        const Spacer(),
                        Text(
                          s.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Sf.display(18, color: ink, height: 1.12),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Sf.body(
                            12,
                            color: hasPhoto
                                ? Colors.white.withValues(alpha: .85)
                                : Sf.ink400,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x262A2118),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: ClipOval(child: SfProductImage(url: url, height: 26)),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({
    required this.label,
    required this.color,
    required this.onPhoto,
  });

  final String label;
  final Color color;
  final bool onPhoto;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: onPhoto
            ? Colors.white.withValues(alpha: .92)
            : Color.alphaBlend(color.withValues(alpha: .13), Colors.white),
        borderRadius: BorderRadius.circular(Sf.radiusPill),
      ),
      child: Text(
        label,
        style: Sf.body(
          11.5,
          weight: FontWeight.w700,
          color: onPhoto ? Sf.ink900 : color,
        ),
      ),
    );
  }
}

class _Arrow extends StatelessWidget {
  const _Arrow({required this.onPhoto});

  final bool onPhoto;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: onPhoto ? Colors.white.withValues(alpha: .22) : Sf.cream100,
      ),
      child: Icon(
        Icons.north_east_rounded,
        size: 16,
        color: onPhoto ? Colors.white : Sf.ink600,
      ),
    );
  }
}

/// The landing's one orchestrated moment: tiles rise in, a beat apart. Off when
/// the device asks for reduced motion.
class _StaggerIn extends StatelessWidget {
  const _StaggerIn({required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return child;
    final ms = 260 + 45 * index.clamp(0, 8);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: ms),
      curve: Interval((ms - 260) / ms, 1, curve: Curves.easeOutCubic),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

// ---------------------------------------------------------------------------
// Inside a menu
// ---------------------------------------------------------------------------

class _SectionBar extends StatelessWidget {
  const _SectionBar({
    required this.name,
    required this.count,
    required this.onBack,
    this.backLabel = 'Menus',
  });

  final String name;
  final int count;
  final VoidCallback onBack;

  /// Where Back goes: "Menus", or the main menu a category card came from.
  final String backLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
      child: Row(
        children: [
          Material(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(Sf.radiusPill),
            child: InkWell(
              borderRadius: BorderRadius.circular(Sf.radiusPill),
              onTap: onBack,
              child: Ink(
                padding: const EdgeInsets.fromLTRB(9, 7, 13, 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Sf.radiusPill),
                  border: Border.all(color: Sf.cream200),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.arrow_back_rounded,
                      size: 18,
                      color: Sf.ink700,
                    ),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(
                        backLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.body(
                          13,
                          weight: FontWeight.w600,
                          color: Sf.ink700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 12),
            color: Sf.cream300,
          ),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Sf.display(20),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            count == 1 ? '1 item' : '$count items',
            style: Sf.body(12.5, color: Sf.ink400),
          ),
        ],
      ),
    );
  }
}

class _GroupHeading extends StatelessWidget {
  const _GroupHeading({required this.name, required this.count});

  final String name;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Sf.display(17),
            ),
          ),
          const SizedBox(width: 8),
          Text('$count', style: Sf.body(12.5, color: Sf.ink400)),
          const SizedBox(width: 10),
          const Expanded(
            child: Divider(height: 1, thickness: 1, color: Sf.cream200),
          ),
        ],
      ),
    );
  }
}

/// A menu row: photo left, name + description, price and Add at the bottom.
/// The border picks up the brand colour while the item is in the cart.
class _MenuRow extends ConsumerWidget {
  const _MenuRow({
    required this.product,
    required this.symbol,
    required this.canAdd,
  });

  final MenuProduct product;
  final String symbol;
  final bool canAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brand = BrandScope.of(context);
    final inCart = ref.watch(
      storeCartProvider.select(
        (s) => s.lines.any((l) => l.product.id == product.id),
      ),
    );
    final desc = product.description?.trim() ?? '';

    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Sf.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: inCart ? brand.brand400 : Sf.cream200,
          width: inCart ? 1.5 : 1,
        ),
        boxShadow: Sf.warmShadow,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 90,
            height: 90,
            child: SfProductImage(
              url: product.image,
              seed: product.name,
              height: 90,
              borderRadius: 14,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  maxLines: desc.isEmpty ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: Sf.body(14.5, weight: FontWeight.w600, height: 1.25),
                ),
                if (desc.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.body(
                      12.5,
                      weight: FontWeight.w400,
                      color: Sf.ink600,
                      height: 1.35,
                    ),
                  ),
                ],
                const Spacer(),
                Row(
                  children: [
                    // Price never wraps. (A Flexible next to the Spacer would split the
                    // free space with it and push Add off the right edge.)
                    SfPriceText(
                      product.sellingPrice,
                      symbol: symbol,
                      size: 15.5,
                    ),
                    if (product.hasModifiers) ...[
                      const SizedBox(width: 8),
                      Text(
                        'Options',
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: Sf.body(
                          11.5,
                          weight: FontWeight.w600,
                          color: brand.brand700,
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (canAdd) SfAddControl(product: product, symbol: symbol),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // An item with options opens its sheet from anywhere on the row — the same
    // thing its Add button does.
    if (!canAdd || !product.hasModifiers) return card;
    return GestureDetector(
      onTap: () async {
        final result = await showItemSheet(
          context,
          product,
          symbol: symbol,
        );
        if (result != null) {
          ref.read(storeCartProvider.notifier).add(
                  product,
                  modifiers: result.modifiers,
                  quantity: result.quantity,
                  notes: result.notes,
                );
        }
      },
      child: card,
    );
  }
}

/// A fixed-height header that stays pinned while the rows scroll under it.
class _PinnedBar extends SliverPersistentHeaderDelegate {
  _PinnedBar({required this.extent, required this.child});

  final double extent;
  final Widget child;

  @override
  double get minExtent => extent;
  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Sf.cream50,
        boxShadow: overlapsContent || shrinkOffset > 0
            ? const [
                BoxShadow(
                  color: Color(0x14183424),
                  blurRadius: 12,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Align(alignment: Alignment.topCenter, child: child),
    );
  }

  @override
  bool shouldRebuild(_PinnedBar old) =>
      old.extent != extent || old.child != child;
}

/// Tile-shaped shimmer while the menu loads, so nothing jumps when it lands.
class _TilesSkeleton extends StatelessWidget {
  const _TilesSkeleton();

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 52, 18, 0),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.crossAxisExtent;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: w >= 820
                  ? 4
                  : w >= 520
                  ? 3
                  : 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: 150,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, __) => Skeletonizer(
                enabled: true,
                effect: const ShimmerEffect(
                  baseColor: Sf.cream200,
                  highlightColor: Sf.cream50,
                  duration: Duration(milliseconds: 1100),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: Sf.surface,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  padding: const EdgeInsets.all(14),
                  alignment: Alignment.bottomLeft,
                  child: const Text('Menu name'),
                ),
              ),
              childCount: 6,
            ),
          );
        },
      ),
    );
  }
}
