import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../application/storefront_cart_controller.dart';
import '../application/storefront_menu_tree.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import 'menu_parts.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Storefront layout 3 · "Showcase": image-first. A full-width banner with the
/// shop's headline, a featured row the customer swipes, then one section of
/// large portrait photos per category.
///
/// Only the look differs from Classic — cart, Add control, modifier sheet and
/// checkout are the shared ones.
class ShowcaseView extends ConsumerStatefulWidget {
  const ShowcaseView({
    super.key,
    required this.slug,
    required this.onViewCart,
    this.onBack,
  });

  final String slug;
  final VoidCallback onViewCart;
  final VoidCallback? onBack;

  @override
  ConsumerState<ShowcaseView> createState() => _ShowcaseViewState();
}

class _ShowcaseViewState extends ConsumerState<ShowcaseView> {
  final _searchController = TextEditingController();
  String _query = '';

  /// Selected category chip; null = every section.
  String? _sectionId;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final menuAsync = ref.watch(storeMenuProvider(widget.slug));
    final branding = ref.watch(storeBrandingProvider(widget.slug)).valueOrNull;
    final cart = ref.watch(storeCartProvider);
    final symbol = branding?.currencySymbol ?? '₵';
    final browseOnly = branding != null && !branding.takeOrders;
    final menu = menuAsync.valueOrNull;

    return ColoredBox(
      color: Sf.cream50,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Sf.contentMaxWidth),
          child: Stack(
            children: [
              Positioned.fill(
                child: RefreshIndicator(
                  color: BrandScope.of(context).brand500,
                  onRefresh: () =>
                      ref.refresh(storeMenuProvider(widget.slug).future),
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(
                        child: _Hero(
                          branding: branding,
                          cartCount: cart.itemCount,
                          browseOnly: browseOnly,
                          onBack: widget.onBack,
                          onCart: widget.onViewCart,
                          search: SfSearchField(
                            controller: _searchController,
                            onChanged: (v) => setState(() => _query = v),
                            margin: EdgeInsets.zero,
                            shadow: const [
                              BoxShadow(
                                color: Color(0x29183424),
                                blurRadius: 30,
                                offset: Offset(0, 14),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 22)),
                      if (menu != null)
                        ..._content(menu, symbol, browseOnly)
                      else if (menuAsync.hasError)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: SfMenuError(
                            onRetry: () =>
                                ref.invalidate(storeMenuProvider(widget.slug)),
                          ),
                        )
                      else
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.all(40),
                            child: Center(
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                              ),
                            ),
                          ),
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: 116)),
                    ],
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
    );
  }

  List<Widget> _content(MenuResponse menu, String symbol, bool browseOnly) {
    final sections = showcaseSections(menu);
    if (sections.isEmpty) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty()),
      ];
    }

    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      final hits = [
        for (final s in sections)
          for (final p in s.products)
            if (p.name.toLowerCase().contains(q)) p,
      ];
      return [
        _SectionTitle(
          name: hits.length == 1 ? '1 result' : '${hits.length} results',
        ),
        if (hits.isEmpty)
          const SliverFillRemaining(hasScrollBody: false, child: SfMenuEmpty())
        else
          _PortraitGrid(products: hits, symbol: symbol, canAdd: !browseOnly),
      ];
    }

    final selected = sections.where((s) => s.id == _sectionId).firstOrNull;
    final featured = selected == null
        ? resolveFeatured(menu, menu.featuredIds)
        : const <MenuProduct>[];
    final shown = selected == null ? sections : [selected];

    return [
      if (featured.isNotEmpty) ...[
        SliverToBoxAdapter(
          child: _FeaturedRow(
            products: featured,
            symbol: symbol,
            canAdd: !browseOnly,
          ),
        ),
      ],
      if (sections.length >= 2)
        SliverPersistentHeader(
          pinned: true,
          delegate: _ChipsBar(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(18, 7, 18, 7),
              children: [
                SfChip(
                  label: 'All',
                  active: selected == null,
                  onTap: () => setState(() => _sectionId = null),
                ),
                for (final s in sections) ...[
                  const SizedBox(width: 8),
                  SfChip(
                    label: s.name,
                    count: s.products.length,
                    active: selected?.id == s.id,
                    onTap: () => setState(() => _sectionId = s.id),
                  ),
                ],
              ],
            ),
          ),
        ),
      for (final s in shown) ...[
        _SectionTitle(name: s.name, count: s.products.length),
        _PortraitGrid(
          products: s.products,
          symbol: symbol,
          canAdd: !browseOnly,
        ),
      ],
    ];
  }
}

// ---------------------------------------------------------------------------
// Hero
// ---------------------------------------------------------------------------

/// The banner. The search field is built INSIDE it, overlapping its lower edge
/// by 26px: a separate section pulled upward gets painted under the banner by
/// the scroll view, so the overlap must belong to one widget.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.branding,
    required this.cartCount,
    required this.browseOnly,
    required this.onCart,
    required this.search,
    this.onBack,
  });

  final StoreBranding? branding;
  final int cartCount;
  final bool browseOnly;
  final VoidCallback onCart;
  final VoidCallback? onBack;
  final Widget search;

  static const _overlap = 26.0;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final top = MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final heroH = (w * .66).clamp(320.0, 470.0) + top;
        final b = branding;
        final banner = b?.showcase.bannerUrl ?? b?.storefrontBackgroundUrl;
        final headline = (b?.showcase.headline?.trim().isNotEmpty ?? false)
            ? b!.showcase.headline!.trim()
            : (b?.name ?? '');
        final subline = b?.showcase.subline?.trim() ?? '';

        return SizedBox(
          height: heroH + _overlap,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: heroH,
                child: ShowcaseBanner(imageUrl: banner, brand: brand),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: top,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 14, 18, 0),
                  child: Row(
                    children: [
                      if (onBack != null)
                        IconButton(
                          onPressed: onBack,
                          tooltip: 'Back',
                          icon: const Icon(
                            Icons.arrow_back_rounded,
                            color: Colors.white,
                          ),
                        ),
                      _HeroLogo(branding: b, brand: brand),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          b?.name ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Sf.body(
                                14,
                                weight: FontWeight.w700,
                                color: Colors.white,
                              ).copyWith(
                                shadows: const [
                                  Shadow(
                                    color: Color(0x66000000),
                                    blurRadius: 8,
                                  ),
                                ],
                              ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      _GlassButton(
                        icon: browseOnly
                            ? Icons.call_rounded
                            : Icons.shopping_cart_outlined,
                        badge: browseOnly ? 0 : cartCount,
                        tooltip: browseOnly ? 'Call to order' : 'View cart',
                        onTap: browseOnly
                            ? () => sfCallStore(b?.phone)
                            : onCart,
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 18,
                right: 18,
                bottom: _overlap + 40,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.display(
                        (w * .088).clamp(30.0, 54.0),
                        color: Colors.white,
                        height: 1.04,
                        letterSpacing: -.6,
                      ),
                    ),
                    if (subline.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        subline,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.body(
                          14.5,
                          weight: FontWeight.w400,
                          color: Colors.white.withValues(alpha: .88),
                          height: 1.35,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: [
                        _GlassChip(
                          leading: Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFF9FE0B0),
                              shape: BoxShape.circle,
                            ),
                          ),
                          label: browseOnly
                              ? 'Open · Call to order'
                              : 'Open now',
                        ),
                        if ((b?.phone ?? '').trim().isNotEmpty)
                          _GlassChip(
                            leading: const Icon(
                              Icons.call_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                            label: b!.phone!.trim(),
                            onTap: () => sfCallStore(b.phone),
                          ),
                        if ((b?.address ?? '').trim().isNotEmpty)
                          _GlassChip(
                            leading: const Icon(
                              Icons.location_on_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                            label: b!.address!.trim(),
                            onTap: () => launchUrl(
                              Uri.https('www.google.com', '/maps/search/', {
                                'api': '1',
                                'query': b.address!.trim(),
                              }),
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Positioned(left: 18, right: 18, bottom: 0, child: search),
            ],
          ),
        );
      },
    );
  }
}

/// The banner photo under its scrim — or, with no photo, a drawn placeholder in
/// the shop's own colour (a deep wash, a "sun" from the top-right, a faint
/// ring bottom-left) so Showcase never looks broken. Public so the admin's
/// banner editor previews exactly what customers will see.
class ShowcaseBanner extends StatelessWidget {
  const ShowcaseBanner({super.key, this.imageUrl, required this.brand});

  final String? imageUrl;
  final BrandPalette brand;

  @override
  Widget build(BuildContext context) {
    final hasImage = imageUrl != null && imageUrl!.isNotEmpty;
    final hsl = HSLColor.fromColor(brand.brand500);
    final deep = hsl
        .withLightness(.16)
        .withSaturation((hsl.saturation * .55).clamp(0, 1))
        .toColor();
    final deeper = hsl
        .withLightness(.09)
        .withSaturation((hsl.saturation * .45).clamp(0, 1))
        .toColor();

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasImage)
            SfProductImage(url: imageUrl, height: double.infinity)
          else ...[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [deep, deeper],
                ),
              ),
            ),
            LayoutBuilder(
              builder: (context, c) {
                final sun = c.maxWidth * .72;
                return Stack(
                  children: [
                    Positioned(
                      right: -sun * .28,
                      top: -sun * .3,
                      child: Container(
                        width: sun,
                        height: sun,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: brand.brand500,
                        ),
                      ),
                    ),
                    Positioned(
                      left: -c.maxWidth * .2,
                      bottom: -c.maxWidth * .28,
                      child: Container(
                        width: c.maxWidth * .62,
                        height: c.maxWidth * .62,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Sf.cream50.withValues(alpha: .08),
                            width: 26,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, .34, 1],
                colors: [
                  Color(0x472A2118),
                  Color(0x0D2A2118),
                  Color(0xD62A2118),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroLogo extends StatelessWidget {
  const _HeroLogo({required this.branding, required this.brand});

  final StoreBranding? branding;
  final BrandPalette brand;

  @override
  Widget build(BuildContext context) {
    final name = branding?.name.trim() ?? '';
    final initial = name.isEmpty ? '' : name[0].toUpperCase();
    final logo = branding?.logo;
    final fallback = Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(gradient: brand.gradient),
      child: Text(initial, style: Sf.display(16, color: Colors.white)),
    );
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withValues(alpha: .5),
          width: 1.5,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10.5),
        child: logo != null && logo.isNotEmpty
            ? Image.network(
                logo,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback,
              )
            : fallback,
      ),
    );
  }
}

class _GlassButton extends StatelessWidget {
  const _GlassButton({
    required this.icon,
    required this.onTap,
    required this.tooltip,
    this.badge = 0,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: Colors.white.withValues(alpha: .18),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
              side: BorderSide(color: Colors.white.withValues(alpha: .3)),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(13),
              onTap: onTap,
              child: SizedBox(
                width: 42,
                height: 42,
                child: Icon(icon, size: 19, color: Colors.white),
              ),
            ),
          ),
          if (badge > 0)
            Positioned(
              top: -6,
              right: -6,
              child: Container(
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: brand.brand500,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$badge',
                  style: Sf.body(
                    11,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GlassChip extends StatelessWidget {
  const _GlassChip({required this.leading, required this.label, this.onTap});

  final Widget leading;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: .18),
      shape: StadiumBorder(
        side: BorderSide(color: Colors.white.withValues(alpha: .28)),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              leading,
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Sf.body(
                    12.5,
                    weight: FontWeight.w600,
                    color: Colors.white,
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

// ---------------------------------------------------------------------------
// Featured row
// ---------------------------------------------------------------------------

class _FeaturedRow extends StatelessWidget {
  const _FeaturedRow({
    required this.products,
    required this.symbol,
    required this.canAdd,
  });

  final List<MenuProduct> products;
  final String symbol;
  final bool canAdd;

  static const _cardW = 206.0;
  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        // "Swipe" only when there is actually more to swipe to.
        final overflows =
            products.length * (_cardW + _gap) - _gap + 36 > c.maxWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(child: Text('Featured', style: Sf.display(22))),
                  if (overflows) ...[
                    Text('Swipe', style: Sf.body(12.5, color: Sf.ink400)),
                    const SizedBox(width: 3),
                    const Icon(
                      Icons.arrow_forward_rounded,
                      size: 15,
                      color: Sf.ink400,
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(
              height: 288 + 26,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 26),
                clipBehavior: Clip.none,
                itemCount: products.length,
                separatorBuilder: (_, __) => const SizedBox(width: _gap),
                itemBuilder: (_, i) => _FeaturedCard(
                  product: products[i],
                  symbol: symbol,
                  canAdd: canAdd,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FeaturedCard extends StatelessWidget {
  const _FeaturedCard({
    required this.product,
    required this.symbol,
    required this.canAdd,
  });

  final MenuProduct product;
  final String symbol;
  final bool canAdd;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: _FeaturedRow._cardW,
      height: 288,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: const [
          BoxShadow(
            color: Color(0x29183424),
            blurRadius: 26,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            SfProductImage(url: product.image, seed: product.name, height: 288),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [.4, 1],
                  colors: [Color(0x001F2A24), Color(0xD92A2118)],
                ),
              ),
            ),
            if (product.hasModifiers)
              const Positioned(top: 14, left: 14, child: _OptionsTag()),
            Positioned(
              left: 16,
              right: 12,
              bottom: 14,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          product.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Sf.body(
                            16,
                            weight: FontWeight.w600,
                            color: Colors.white,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SfPriceText(
                          product.sellingPrice,
                          symbol: symbol,
                          size: 16,
                          color: Colors.white,
                        ),
                      ],
                    ),
                  ),
                  if (canAdd) ...[
                    const SizedBox(width: 8),
                    SfAddControl(product: product, symbol: symbol),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OptionsTag extends StatelessWidget {
  const _OptionsTag();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .92),
        borderRadius: BorderRadius.circular(Sf.radiusPill),
      ),
      child: Text(
        'Options',
        style: Sf.body(11, weight: FontWeight.w700, color: Sf.ink900),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sections
// ---------------------------------------------------------------------------

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.name, this.count});

  final String name;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Sf.display(23),
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 8),
              Text('$count', style: Sf.body(12.5, color: Sf.ink400)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Large portrait cards: 2 columns on phones, 3 from 620px, 4 from 900px. The
/// photo is ~1.12× the card width; name and price sit under it.
class _PortraitGrid extends StatelessWidget {
  const _PortraitGrid({
    required this.products,
    required this.symbol,
    required this.canAdd,
  });

  final List<MenuProduct> products;
  final String symbol;
  final bool canAdd;

  static const _gap = 13.0;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.crossAxisExtent;
          final columns = w >= 900
              ? 4
              : w >= 620
              ? 3
              : 2;
          final cardW = (w - (columns - 1) * _gap) / columns;
          final photoH = (cardW * 1.12).roundToDouble();
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: _gap,
              mainAxisSpacing: 18,
              mainAxisExtent: photoH + 54,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, i) => _PortraitCard(
                product: products[i],
                symbol: symbol,
                photoH: photoH,
                canAdd: canAdd,
              ),
              childCount: products.length,
            ),
          );
        },
      ),
    );
  }
}

class _PortraitCard extends ConsumerWidget {
  const _PortraitCard({
    required this.product,
    required this.symbol,
    required this.photoH,
    required this.canAdd,
  });

  final MenuProduct product;
  final String symbol;
  final double photoH;
  final bool canAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brand = BrandScope.of(context);
    final inCart = ref.watch(
      storeCartProvider.select(
        (s) => s.lines.any((l) => l.product.id == product.id),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: photoH,
          padding: EdgeInsets.all(inCart ? 3 : 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(inCart ? 23 : 20),
            border: inCart ? Border.all(color: brand.brand500, width: 2) : null,
          ),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              boxShadow: Sf.warmShadow,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(inCart ? 17 : 20),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  SfProductImage(
                    url: product.image,
                    seed: product.name,
                    height: photoH,
                  ),
                  if (product.hasModifiers)
                    const Positioned(top: 10, left: 10, child: _OptionsTag()),
                  if (canAdd)
                    Positioned(
                      right: 9,
                      bottom: 9,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: Colors.white,
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x33000000),
                              blurRadius: 12,
                              offset: Offset(0, 5),
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: SfAddControl(product: product, symbol: symbol),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 9),
        Text(
          product.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Sf.body(14, weight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        SfPriceText(
          product.sellingPrice,
          symbol: symbol,
          size: 15,
          color: brand.brand700,
        ),
      ],
    );
  }
}

class _ChipsBar extends SliverPersistentHeaderDelegate {
  _ChipsBar({required this.child});

  final Widget child;

  @override
  double get minExtent => 50;
  @override
  double get maxExtent => 50;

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
      child: child,
    );
  }

  @override
  bool shouldRebuild(_ChipsBar old) => old.child != child;
}
