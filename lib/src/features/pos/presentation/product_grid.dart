import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/product.dart';

/// Responsive tappable product grid used on the POS register.
class ProductGrid extends StatelessWidget {
  const ProductGrid({
    super.key,
    required this.products,
    required this.onTap,
    this.stockTrackingEnabled = true,
  });

  final List<Product> products;
  final void Function(Product) onTap;

  /// Tenant-wide stock-tracking master switch. Combined per-product so untracked
  /// items are never greyed out / blocked for being "out of stock".
  final bool stockTrackingEnabled;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 170).floor().clamp(2, 6);
        return GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.82,
          ),
          itemCount: products.length,
          itemBuilder: (_, i) => _ProductCard(
            product: products[i],
            onTap: onTap,
            stockTrackingEnabled: stockTrackingEnabled,
          ),
        );
      },
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({
    required this.product,
    required this.onTap,
    required this.stockTrackingEnabled,
  });
  final Product product;
  final void Function(Product) onTap;
  final bool stockTrackingEnabled;

  @override
  Widget build(BuildContext context) {
    // Untracked products (master switch off or per-product off) stay sellable
    // even at zero stock.
    final disabled =
        product.tracksStock(stockTrackingEnabled) && product.isOutOfStock;
    final cat = _categoryColor();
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
                Expanded(
                  child: product.image != null && product.image!.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: product.image!,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => _placeholder(cat),
                          placeholder: (_, __) => _placeholder(cat),
                        )
                      : _placeholder(cat),
                ),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(product.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              height: 1.2,
                              color: AppColors.charcoal950)),
                      const SizedBox(height: 4),
                      MoneyText(product.sellingPrice,
                          size: 15,
                          weight: FontWeight.w700,
                          color: AppColors.brand700),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Colored stand-in for products without a photo: a category-tinted gradient
  /// with a white icon, so empty cards read as vivid tiles instead of white
  /// boxes. Falls back to the brand color when the category has no color.
  Widget _placeholder([Color? cat]) {
    final c = cat ?? AppColors.brand400;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.withValues(alpha: 0.55), c.withValues(alpha: 0.85)],
        ),
      ),
      child: const Center(
        child: Icon(Icons.restaurant_menu_rounded, color: Colors.white, size: 32),
      ),
    );
  }

  /// Parses the denormalized `category.color` hex (e.g. `#F59E0B`) to a [Color].
  Color? _categoryColor() {
    final hex = product.category?.color;
    if (hex == null) return null;
    var h = hex.replaceFirst('#', '');
    if (h.length == 6) h = 'FF$h';
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }
}
