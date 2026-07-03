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
                      style: Sf.body(16.5, weight: FontWeight.w700, color: Colors.white),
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
  const SfCard({super.key, required this.child, this.padding = const EdgeInsets.all(16)});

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
      child: const Icon(Icons.restaurant_rounded, color: Colors.white70, size: 30),
    );
  }
}
