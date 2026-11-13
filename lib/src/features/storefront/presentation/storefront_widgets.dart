import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import 'storefront_theme.dart';

/// Fraunces-styled money. Storefront prices are major-currency doubles, so they
/// go straight to [Formatters.money] (never treat them as cents).
class SfPriceText extends StatelessWidget {
  const SfPriceText(
    this.amount, {
    super.key,
    this.symbol = '₵',
    this.size = 16,
    this.color = Sf.ink900,
    this.weight = FontWeight.w600,
  });

  final num amount;
  final String symbol;
  final double size;
  final Color color;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) => Text(
    Formatters.money(amount, symbol: symbol),
    style: Sf.display(size, weight: weight, color: color, letterSpacing: 0),
  );
}

/// Primary terracotta gradient CTA with optional loading state.
class SfPrimaryButton extends StatelessWidget {
  const SfPrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.loading = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final enabled = onPressed != null && !loading;
    return Opacity(
      opacity: enabled ? 1 : .55,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: brand.gradient,
          borderRadius: BorderRadius.circular(Sf.radiusInput),
          boxShadow: enabled ? brand.ctaShadow : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(Sf.radiusInput),
            onTap: enabled ? onPressed : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (loading) ...[
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(Colors.white),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ] else if (icon != null) ...[
                    Icon(icon, color: Colors.white, size: 20),
                    const SizedBox(width: 10),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: Sf.body(
                        16.5,
                        weight: FontWeight.w700,
                        color: Colors.white,
                      ),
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

/// White rounded card with the warm shadow + hairline border.
class SfCard extends StatelessWidget {
  const SfCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: Sf.surface,
      borderRadius: BorderRadius.circular(Sf.radiusCard),
      border: Border.all(color: Sf.cream200),
      boxShadow: Sf.warmShadow,
    ),
    child: child,
  );
}

/// Geometry for the customer menu product grid, shared by the storefront and
/// pre-order menu forks — the real grids AND their loading skeletons — so the
/// two can't drift. Column count is width-based (same idiom as the POS
/// `product_grid.dart`) and the photo scales 3:2 with the tile width instead
/// of being a fixed 96px letterbox, so cards keep sane proportions at any
/// viewport.
class SfMenuGrid {
  const SfMenuGrid._({
    required this.columns,
    required this.tileWidth,
    required this.imageHeight,
    required this.mainAxisExtent,
  });

  /// Grid padding: 18 at the sides (the menu content edge), 120 at the bottom
  /// so the last row clears the floating cart bar.
  static const padding = EdgeInsets.fromLTRB(18, 2, 18, 120);
  static const spacing = 13.0;
  static const _targetTileWidth = 200.0;
  static const _imageAspect = 1.5; // 3:2 photo
  /// 11 top pad + 36 two-line name + 7 gap + 34 price/stepper row + 13 bottom.
  static const _textBlockHeight = 101.0;

  final int columns;
  final double tileWidth;
  final double imageHeight;
  final double mainAxisExtent;

  /// [maxWidth] is the grid's incoming layout width, padding included.
  factory SfMenuGrid.of(double maxWidth) {
    final gridWidth = (maxWidth - padding.horizontal).clamp(
      0.0,
      double.infinity,
    );
    final columns = (gridWidth / _targetTileWidth).floor().clamp(2, 4);
    final tileWidth = ((gridWidth - (columns - 1) * spacing) / columns).clamp(
      1.0,
      double.infinity,
    );
    final imageHeight = (tileWidth / _imageAspect).ceilToDouble();
    return SfMenuGrid._(
      columns: columns,
      tileWidth: tileWidth,
      imageHeight: imageHeight,
      mainAxisExtent: imageHeight + _textBlockHeight,
    );
  }

  SliverGridDelegateWithFixedCrossAxisCount get delegate =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: spacing,
        crossAxisSpacing: spacing,
        mainAxisExtent: mainAxisExtent,
      );
}

/// Menu product-card chrome shared by the storefront and pre-order forks:
/// white surface, 20px radius, hairline cream border, warm shadow, clipped
/// child — with a subtle pointer-hover lift on web/desktop. Visual only:
/// taps belong to the controls inside [child], so no cursor or onTap here.
class SfMenuCard extends StatefulWidget {
  const SfMenuCard({super.key, required this.child});

  final Widget child;

  @override
  State<SfMenuCard> createState() => _SfMenuCardState();
}

class _SfMenuCardState extends State<SfMenuCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        transform: _hovered
            ? Matrix4.translationValues(0, -2, 0)
            : Matrix4.identity(),
        decoration: BoxDecoration(
          color: Sf.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _hovered ? Sf.cream300 : Sf.cream200),
          boxShadow: _hovered ? Sf.warmShadowHover : Sf.warmShadow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Product/gift image with a warm gradient + glyph fallback when there's no
/// photo (so the menu always looks intentional even before real imagery).
class SfProductImage extends StatelessWidget {
  const SfProductImage({
    super.key,
    this.url,
    this.seed = '',
    this.height = 96,
    this.borderRadius = 0,
  });

  final String? url;
  final String seed;
  final double height;
  final double borderRadius;

  static const _grads = <List<Color>>[
    [Color(0xFFF6B870), Color(0xFFE07B2E)],
    [Color(0xFFCDA06A), Color(0xFF7E5A34)],
    [Color(0xFFE7A06A), Color(0xFFB65A2C)],
    [Color(0xFFE7D6A8), Color(0xFFC39B53)],
    [Color(0xFFF3C98F), Color(0xFFE89B56)],
    [Color(0xFFBCD49A), Color(0xFF7FA45B)],
  ];

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    if (url != null && url!.isNotEmpty) {
      return ClipRRect(
        borderRadius: radius,
        child: CachedNetworkImage(
          imageUrl: url!,
          height: height,
          width: double.infinity,
          fit: BoxFit.cover,
          placeholder: (_, __) => _fallback(radius),
          errorWidget: (_, __, ___) => _fallback(radius),
        ),
      );
    }
    return _fallback(radius);
  }

  Widget _fallback(BorderRadius radius) {
    final g = _grads[seed.hashCode.abs() % _grads.length];
    return Container(
      height: height,
      width: double.infinity,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: g,
        ),
      ),
      child: const Icon(
        Icons.restaurant_rounded,
        color: Colors.white70,
        size: 30,
      ),
    );
  }
}

/// The small "Popular" tag on an item the shop features (Marketing ›
/// Storefront showcase). Amber on every store: it is a signal, not branding.
class SfPopularBadge extends StatelessWidget {
  const SfPopularBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
    decoration: BoxDecoration(
      color: const Color(0xFFFBC04A),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      'Popular',
      style: Sf.body(
        11,
        weight: FontWeight.w700,
        color: const Color(0xFF4A3306),
        height: 1.25,
      ),
    ),
  );
}
