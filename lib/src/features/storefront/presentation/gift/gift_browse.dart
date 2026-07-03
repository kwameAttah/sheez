import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/formatters.dart';
import '../../application/storefront_providers.dart';
import '../../data/storefront_models.dart';
import '../storefront_theme.dart';
import '../storefront_widgets.dart';
import 'gift_flow.dart';
import 'gift_widgets.dart';

/// Step 1 — BROWSE. Shows the store's gift packages with an occasion filter, an
/// add/stepper control per card, and a floating "View gift cart" bar once the
/// gift cart has something in it. Mirrors `GiftPackagesView.tsx`.
class GiftBrowse extends ConsumerStatefulWidget {
  const GiftBrowse({
    super.key,
    required this.slug,
    required this.quantityOf,
    required this.onAdd,
    required this.onBump,
    required this.cartCount,
    required this.cartSubtotal,
    required this.onViewCart,
    required this.onExit,
  });

  final String slug;
  final int Function(String packageId) quantityOf;
  final void Function(PublicGiftPackage pkg) onAdd;
  final void Function(String packageId, int delta) onBump;
  final int cartCount;
  final double cartSubtotal;
  final VoidCallback onViewCart;
  final VoidCallback onExit;

  @override
  ConsumerState<GiftBrowse> createState() => _GiftBrowseState();
}

class _GiftBrowseState extends ConsumerState<GiftBrowse> {
  String? _occasion; // null = "All"

  /// Unique occasions across all packages, sorted (the filter pill row).
  List<String> _allOccasions(List<PublicGiftPackage> packages) {
    final set = <String>{};
    for (final p in packages) {
      set.addAll(p.occasions);
    }
    final list = set.toList()..sort();
    return list;
  }

  List<PublicGiftPackage> _filtered(List<PublicGiftPackage> packages) {
    if (_occasion == null) return packages;
    return packages.where((p) => p.occasions.contains(_occasion)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final packagesAsync = ref.watch(storeGiftPackagesProvider(widget.slug));
    final symbol = ref.watch(storeBrandingProvider(widget.slug)).maybeWhen(
          data: (b) => b.currencySymbol,
          orElse: () => '₵',
        );

    return Column(
      children: [
        _Header(onExit: widget.onExit),
        Expanded(
          child: packagesAsync.when(
            loading: () => Center(
              child: CircularProgressIndicator(color: brand.brand500),
            ),
            error: (err, _) => _ErrorState(
              onRetry: () =>
                  ref.invalidate(storeGiftPackagesProvider(widget.slug)),
            ),
            data: (packages) => _content(packages, symbol, brand),
          ),
        ),
      ],
    );
  }

  Widget _content(
    List<PublicGiftPackage> packages,
    String symbol,
    BrandPalette brand,
  ) {
    if (packages.isEmpty) {
      return const _EmptyState(
        title: 'No gift packages yet',
        message: 'This store has not published any gift packages.',
      );
    }

    final occasions = _allOccasions(packages);
    final filtered = _filtered(packages);

    // Floating cart bar reserves bottom space so the last card isn't covered.
    final bottomPad = widget.cartCount > 0 ? 104.0 : 24.0;

    return Stack(
      children: [
        CustomScrollView(
          slivers: [
            if (occasions.isNotEmpty)
              SliverToBoxAdapter(child: _occasionFilters(occasions)),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, occasions.isEmpty ? 4 : 0, 16, bottomPad),
              sliver: filtered.isEmpty
                  ? const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: 48),
                        child: _EmptyState(
                          title: 'No packages found',
                          message: 'Try a different occasion.',
                        ),
                      ),
                    )
                  : SliverList.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 14),
                      itemBuilder: (_, i) =>
                          _packageCard(filtered[i], symbol, brand),
                    ),
            ),
          ],
        ),
        if (widget.cartCount > 0)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: _CartBar(
              count: widget.cartCount,
              subtotal: widget.cartSubtotal,
              symbol: symbol,
              onTap: widget.onViewCart,
            ),
          ),
      ],
    );
  }

  Widget _occasionFilters(List<String> occasions) {
    return SizedBox(
      height: 64,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        children: [
          GiftFilterPill(
            label: 'All',
            selected: _occasion == null,
            onTap: () => setState(() => _occasion = null),
          ),
          for (final o in occasions) ...[
            const SizedBox(width: 8),
            GiftFilterPill(
              label: o,
              selected: _occasion == o,
              onTap: () => setState(() => _occasion = o),
            ),
          ],
        ],
      ),
    );
  }

  Widget _packageCard(
    PublicGiftPackage pkg,
    String symbol,
    BrandPalette brand,
  ) {
    final qty = widget.quantityOf(pkg.id);
    final discounted =
        pkg.compareAtPrice != null && pkg.compareAtPrice! > pkg.price;
    final savePct = discounted
        ? (((pkg.compareAtPrice! - pkg.price) / pkg.compareAtPrice!) * 100)
            .round()
        : 0;

    return SfCard(
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Sf.radiusCard),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              children: [
                SfProductImage(
                  url: pkg.image,
                  seed: pkg.name,
                  height: 150,
                ),
                if (discounted)
                  Positioned(
                    top: 12,
                    left: 12,
                    child: GiftSaveBadge(percent: savePct),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    pkg.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Sf.display(18),
                  ),
                  if (pkg.description != null &&
                      pkg.description!.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      pkg.description!.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.body(13.5, color: Sf.ink600, height: 1.4),
                    ),
                  ],
                  if (pkg.occasions.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final o in pkg.occasions) _occasionTag(o),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      SfPriceText(pkg.price, symbol: symbol, size: 20, color: brand.brand600),
                      if (discounted) ...[
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text(
                            Formatters.money(pkg.compareAtPrice!, symbol: symbol),
                            style: Sf.body(
                              13,
                              color: Sf.ink400,
                            ).copyWith(decoration: TextDecoration.lineThrough),
                          ),
                        ),
                      ],
                      const Spacer(),
                      _itemCountChip(pkg.items.length),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _addControl(pkg, qty, brand),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _addControl(PublicGiftPackage pkg, int qty, BrandPalette brand) {
    if (qty == 0) {
      return SfPrimaryButton(
        label: 'Add to cart',
        icon: Icons.add_rounded,
        onPressed: () => widget.onAdd(pkg),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Sf.cream50,
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        border: Border.all(color: Sf.cream200),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          GiftStepperButton(
            icon: Icons.remove_rounded,
            onTap: () => widget.onBump(pkg.id, -1),
          ),
          Expanded(
            child: Text(
              '$qty in cart',
              textAlign: TextAlign.center,
              style: Sf.body(14.5, weight: FontWeight.w700, color: brand.brand600),
            ),
          ),
          GiftStepperButton(
            icon: Icons.add_rounded,
            filled: true,
            onTap: () => widget.onAdd(pkg),
          ),
        ],
      ),
    );
  }

  Widget _occasionTag(String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Sf.plum50,
          borderRadius: BorderRadius.circular(Sf.radiusPill),
        ),
        child: Text(
          label,
          style: Sf.body(11.5, weight: FontWeight.w600, color: Sf.plum600),
        ),
      );

  Widget _itemCountChip(int count) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.inventory_2_outlined, size: 15, color: Sf.ink400),
          const SizedBox(width: 5),
          Text(
            '$count ${count == 1 ? 'item' : 'items'}',
            style: Sf.body(12.5, color: Sf.ink600),
          ),
        ],
      );
}

/// Sticky gift-flow header: a title + an "exit gifts" affordance.
class _Header extends StatelessWidget {
  const _Header({required this.onExit});

  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 4),
      child: Row(
        children: [
          IconButton(
            onPressed: onExit,
            icon: const Icon(Icons.arrow_back_rounded, color: Sf.ink700),
            tooltip: 'Back to store',
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Send a gift', style: Sf.display(20)),
                Text(
                  'Curated packages, delivered with care',
                  style: Sf.body(12.5, color: Sf.ink400),
                ),
              ],
            ),
          ),
          const GiftGlyph(icon: Icons.card_giftcard_rounded),
        ],
      ),
    );
  }
}

/// The floating "view cart" bar shown over the browse list.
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
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        boxShadow: brand.ctaShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
            child: Row(
              children: [
                _countBubble(count),
                const SizedBox(width: 12),
                Text(
                  'View gift cart',
                  style: Sf.body(15.5, weight: FontWeight.w700, color: Colors.white),
                ),
                const Spacer(),
                SfPriceText(subtotal, symbol: symbol, size: 17, color: Colors.white),
                const SizedBox(width: 6),
                const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _countBubble(int count) => Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.22),
          shape: BoxShape.circle,
        ),
        child: Text(
          '$count',
          style: Sf.body(13.5, weight: FontWeight.w700, color: Colors.white),
        ),
      );
}

// ---------------------------------------------------------------------------
// Step 2 — CART
// ---------------------------------------------------------------------------

/// Step 2 — CART. The selected packages with qty steppers + line totals, a
/// subtotal, and a "Proceed to checkout" CTA. Mirrors `GiftCartView.tsx`.
class GiftCart extends ConsumerWidget {
  const GiftCart({
    super.key,
    required this.slug,
    required this.lines,
    required this.subtotal,
    required this.onBump,
    required this.onRemove,
    required this.onCheckout,
    required this.onBack,
  });

  final String slug;
  final List<GiftCartLine> lines;
  final double subtotal;
  final void Function(String packageId, int delta) onBump;
  final void Function(String packageId) onRemove;
  final VoidCallback onCheckout;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brand = BrandScope.of(context);
    final symbol = ref.watch(storeBrandingProvider(slug)).maybeWhen(
          data: (b) => b.currencySymbol,
          orElse: () => '₵',
        );

    if (lines.isEmpty) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: GiftBackLink(label: 'Back to packages', onTap: onBack),
          ),
          const Expanded(
            child: _EmptyState(
              title: 'Your gift cart is empty',
              message: 'Browse the packages and add something special.',
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: GiftBackLink(label: 'Back to packages', onTap: onBack),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Text('Your gift order', style: Sf.display(24)),
              const SizedBox(height: 16),
              for (final line in lines) ...[
                _cartLine(line, symbol, brand),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 4),
              _summary(symbol),
            ],
          ),
        ),
      ],
    );
  }

  Widget _cartLine(GiftCartLine line, String symbol, BrandPalette brand) {
    final pkg = line.package;
    return SfCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 76,
              height: 76,
              child: SfProductImage(
                url: pkg.image,
                seed: pkg.name,
                height: 76,
                borderRadius: 14,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        pkg.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.body(15, weight: FontWeight.w700, color: Sf.ink900),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => onRemove(pkg.id),
                      behavior: HitTestBehavior.opaque,
                      child: const Padding(
                        padding: EdgeInsets.only(left: 8, bottom: 4),
                        child: Icon(Icons.close_rounded, size: 18, color: Sf.ink400),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${Formatters.money(pkg.price, symbol: symbol)} each',
                  style: Sf.body(12.5, color: Sf.ink600),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    GiftStepperButton(
                      icon: Icons.remove_rounded,
                      onTap: () => onBump(pkg.id, -1),
                    ),
                    SizedBox(
                      width: 38,
                      child: Text(
                        '${line.quantity}',
                        textAlign: TextAlign.center,
                        style: Sf.body(15, weight: FontWeight.w700, color: Sf.ink900),
                      ),
                    ),
                    GiftStepperButton(
                      icon: Icons.add_rounded,
                      filled: true,
                      onTap: () => onBump(pkg.id, 1),
                    ),
                    const Spacer(),
                    SfPriceText(line.lineTotal, symbol: symbol, size: 16, color: brand.brand600),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _summary(String symbol) {
    return SfCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('Subtotal', style: Sf.body(15, color: Sf.ink600)),
              const Spacer(),
              SfPriceText(subtotal, symbol: symbol, size: 22),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Delivery is arranged with the store after you place the order.',
            style: Sf.body(12, color: Sf.ink400, height: 1.4),
          ),
          const SizedBox(height: 16),
          SfPrimaryButton(
            label: 'Proceed to checkout',
            icon: Icons.arrow_forward_rounded,
            onPressed: onCheckout,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared small states
// ---------------------------------------------------------------------------

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Sf.plum50,
              ),
              child: const Icon(Icons.card_giftcard_rounded, size: 38, color: Sf.plum500),
            ),
            const SizedBox(height: 18),
            Text(title, textAlign: TextAlign.center, style: Sf.display(19)),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Sf.body(14, color: Sf.ink600, height: 1.5),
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
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 44, color: Sf.ink400),
            const SizedBox(height: 14),
            Text(
              "Couldn't load gift packages",
              textAlign: TextAlign.center,
              style: Sf.display(18),
            ),
            const SizedBox(height: 6),
            Text(
              'Check your connection and try again.',
              textAlign: TextAlign.center,
              style: Sf.body(14, color: Sf.ink600),
            ),
            const SizedBox(height: 18),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: brand.brand600,
                side: const BorderSide(color: Sf.cream300),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Sf.radiusInput),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
              ),
              child: Text('Retry', style: Sf.body(14.5, weight: FontWeight.w600, color: brand.brand600)),
            ),
          ],
        ),
      ),
    );
  }
}
