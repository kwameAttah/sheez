import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/pos_design.dart';
import '../../../models/product.dart';

/// Responsive tappable product grid used on the POS register.
///
/// [design] is the shop's "POS design" (Settings): photo cards or compact
/// tiles, how big the text is and how big the photos are. The default design
/// renders exactly what the till always showed.
class ProductGrid extends StatelessWidget {
  const ProductGrid({
    super.key,
    required this.products,
    required this.onTap,
    this.stockTrackingEnabled = true,
    this.design = const PosDesign(),
    this.shrinkWrap = false,
    this.physics,
    this.padding = const EdgeInsets.all(16),
  });

  final List<Product> products;
  final void Function(Product) onTap;

  /// Tenant-wide stock-tracking master switch. Combined per-product so untracked
  /// items are never greyed out / blocked for being "out of stock".
  final bool stockTrackingEnabled;

  final PosDesign design;

  /// For embedding in a scrolling page (the settings preview).
  final bool shrinkWrap;
  final ScrollPhysics? physics;
  final EdgeInsets padding;

  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    final scale = design.textSize.scale;
    // Bigger text gets a little more room sideways, so names still fit.
    final widen = scale > 1 ? 1 + (scale - 1) * 0.5 : 1.0;
    final tiles = design.itemStyle == PosItemStyle.tiles;
    return LayoutBuilder(
      builder: (context, c) {
        final int cols;
        final SliverGridDelegate delegate;
        if (tiles) {
          cols = (c.maxWidth / (280 * widen)).floor().clamp(1, 4);
          delegate = SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 8,
            crossAxisSpacing: _gap,
            mainAxisExtent: _ProductTile.heightFor(design),
          );
        } else {
          cols = (c.maxWidth / (170 * widen)).floor().clamp(2, 6);
          final unchanged = design.textSize == PosTextSize.normal &&
              design.imageSize == PosImageSize.normal;
          final tileWidth =
              (c.maxWidth - padding.horizontal - _gap * (cols - 1)) / cols;
          delegate = unchanged
              // The original geometry, kept as it was.
              ? SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: _gap,
                  crossAxisSpacing: _gap,
                  childAspectRatio: 0.82,
                )
              : SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: _gap,
                  crossAxisSpacing: _gap,
                  mainAxisExtent: _ProductCard.heightFor(design, tileWidth),
                );
        }
        return GridView.builder(
          padding: padding,
          shrinkWrap: shrinkWrap,
          physics: physics,
          gridDelegate: delegate,
          itemCount: products.length,
          itemBuilder: (_, i) => tiles
              ? _ProductTile(
                  product: products[i],
                  onTap: onTap,
                  stockTrackingEnabled: stockTrackingEnabled,
                  design: design,
                )
              : _ProductCard(
                  product: products[i],
                  onTap: onTap,
                  stockTrackingEnabled: stockTrackingEnabled,
                  design: design,
                ),
        );
      },
    );
  }
}

/// Height of a name (up to two lines) over a price, at this text size.
double _textBlockHeight(double scale) =>
    (14 * scale * 1.2 * 2) + 4 + (15 * scale * 1.45);

/// Untracked products (master switch off or per-product off) stay sellable
/// even at zero stock.
bool _soldOut(Product p, bool stockTrackingEnabled) =>
    p.tracksStock(stockTrackingEnabled) && p.isOutOfStock;

/// Parses the denormalized `category.color` hex (e.g. `#F59E0B`) to a [Color].
Color? _categoryColor(Product product) {
  final hex = product.category?.color;
  if (hex == null) return null;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(v);
}

/// Colored stand-in for products without a photo: a category-tinted gradient
/// with a white icon, so empty cards read as vivid tiles instead of white
/// boxes. Falls back to the brand color when the category has no color.
Widget _placeholder(Color? cat, {double iconSize = 32}) {
  final c = cat ?? AppColors.brand400;
  return DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [c.withValues(alpha: 0.55), c.withValues(alpha: 0.85)],
      ),
    ),
    child: Center(
      child: Icon(Icons.restaurant_menu_rounded,
          color: Colors.white, size: iconSize),
    ),
  );
}

Widget _photo(Product product, Color? cat, {double iconSize = 32}) {
  final url = product.image;
  if (url == null || url.isEmpty) return _placeholder(cat, iconSize: iconSize);
  return CachedNetworkImage(
    imageUrl: url,
    fit: BoxFit.cover,
    errorWidget: (_, __, ___) => _placeholder(cat, iconSize: iconSize),
    placeholder: (_, __) => _placeholder(cat, iconSize: iconSize),
  );
}

Widget _nameAndPrice(Product product, double scale) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(product.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14 * scale,
                height: 1.2,
                color: AppColors.charcoal950)),
        const SizedBox(height: 4),
        // A long price at a large text size shrinks to fit rather than wrap:
        // the item heights are sized for one price line.
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: MoneyText(product.sellingPrice,
              size: 15 * scale,
              weight: FontWeight.w700,
              color: AppColors.brand700),
        ),
      ],
    );

/// The photo card (the original look): photo on top, name and price under it.
class _ProductCard extends StatelessWidget {
  const _ProductCard({
    required this.product,
    required this.onTap,
    required this.stockTrackingEnabled,
    required this.design,
  });
  final Product product;
  final void Function(Product) onTap;
  final bool stockTrackingEnabled;
  final PosDesign design;

  /// With no photo a thin strip of the category colour keeps the colour coding.
  static const _stripHeight = 6.0;

  static double _photoHeight(PosImageSize size, double tileWidth) {
    switch (size) {
      case PosImageSize.normal:
        // What the original 0.82 card gives its photo at normal text.
        return (tileWidth / 0.82 - 78).clamp(60.0, 400.0);
      case PosImageSize.small:
        return (tileWidth * 0.34).clamp(44.0, 110.0);
      case PosImageSize.none:
        return _stripHeight;
    }
  }

  static double heightFor(PosDesign d, double tileWidth) =>
      _photoHeight(d.imageSize, tileWidth) +
      20 +
      _textBlockHeight(d.textSize.scale) +
      4;

  @override
  Widget build(BuildContext context) {
    final disabled = _soldOut(product, stockTrackingEnabled);
    final cat = _categoryColor(product);
    final noPhoto = design.imageSize == PosImageSize.none;
    return Opacity(
      opacity: disabled ? 0.5 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: cat?.withValues(alpha: 0.55) ?? AppColors.cream400,
            width: 1.4,
          ),
          // Pronounced lift so cards clearly stand out from the cream page.
          boxShadow: const [
            BoxShadow(color: Color(0x1A000000), blurRadius: 8, offset: Offset(0, 3)),
            BoxShadow(color: Color(0x38000000), blurRadius: 28, offset: Offset(0, 14)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: disabled ? null : () => onTap(product),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (noPhoto)
                  Container(
                    height: _stripHeight,
                    color: cat ?? AppColors.brand400,
                  )
                else
                  Expanded(child: _photo(product, cat)),
                if (noPhoto)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _nameAndPrice(product, design.textSize.scale),
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: _nameAndPrice(product, design.textSize.scale),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The compact row: a small photo beside the name and price. Fits far more
/// items on a screen than the photo card.
class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.product,
    required this.onTap,
    required this.stockTrackingEnabled,
    required this.design,
  });
  final Product product;
  final void Function(Product) onTap;
  final bool stockTrackingEnabled;
  final PosDesign design;

  static double _thumb(PosImageSize size) {
    switch (size) {
      case PosImageSize.normal:
        return 64;
      case PosImageSize.small:
        return 44;
      case PosImageSize.none:
        return 0;
    }
  }

  static double heightFor(PosDesign d) {
    final text = _textBlockHeight(d.textSize.scale);
    final thumb = _thumb(d.imageSize);
    return (text > thumb ? text : thumb) + 20;
  }

  @override
  Widget build(BuildContext context) {
    final disabled = _soldOut(product, stockTrackingEnabled);
    final cat = _categoryColor(product);
    final thumb = _thumb(design.imageSize);
    return Opacity(
      opacity: disabled ? 0.5 : 1,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: cat?.withValues(alpha: 0.55) ?? AppColors.cream400,
            width: 1.2,
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: disabled ? null : () => onTap(product),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (thumb == 0)
                  // No photo: a bar of the category colour keeps the coding.
                  Container(width: 6, color: cat ?? AppColors.brand400)
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
                    child: Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: thumb,
                          height: thumb,
                          child: _photo(product, cat, iconSize: thumb * 0.45),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _nameAndPrice(product, design.textSize.scale),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
