import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Design tokens for the customer storefront — the "warm market table" system.
/// Single source of truth shared by every storefront screen; mirrors
/// `design/storefront-prototype.html`.
class Sf {
  const Sf._();

  // ---- palette ----
  static const cream50 = Color(0xFFFBF6EE);
  static const cream100 = Color(0xFFF5ECDD);
  static const cream200 = Color(0xFFEAD9C2);
  static const cream300 = Color(0xFFE0CBAE);
  static const surface = Color(0xFFFFFFFF);

  static const ink900 = Color(0xFF2A2118);
  static const ink700 = Color(0xFF4A3E32);
  static const ink600 = Color(0xFF6F6256);
  static const ink400 = Color(0xFF9C8E7E);

  static const brand50 = Color(0xFFFDEFDD);
  static const brand400 = Color(0xFFF4A24C);
  static const brand500 = Color(0xFFEE8420);
  static const brand600 = Color(0xFFD8650F);
  static const brand700 = Color(0xFFB8520B);

  static const sage50 = Color(0xFFEAF1EB);
  static const sage500 = Color(0xFF6E9A77);
  static const sage600 = Color(0xFF5E8567);
  static const sage700 = Color(0xFF456B50);

  static const plum50 = Color(0xFFF1ECF9);
  static const plum500 = Color(0xFF7A4FB5);
  static const plum600 = Color(0xFF683FA1);

  static const olive50 = Color(0xFFEDF3E3);
  static const olive700 = Color(0xFF4D7C0F);

  static const danger = Color(0xFFC0492F);

  // ---- shape ----
  static const radiusCard = 24.0;
  static const radiusInput = 16.0;
  static const radiusPill = 999.0;

  /// Max content width for customer-facing pages on desktop; wider viewports
  /// get centered content with cream gutters instead of stretched cards.
  static const contentMaxWidth = 1100.0;

  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [brand500, brand600],
  );

  /// Soft, warm card/sheet shadow.
  static const warmShadow = <BoxShadow>[
    BoxShadow(color: Color(0x14342818), blurRadius: 24, offset: Offset(0, 8)),
    BoxShadow(color: Color(0x0F342818), blurRadius: 6, offset: Offset(0, 2)),
  ];

  /// Deeper warm shadow for the pointer-hover lift on menu cards.
  static const warmShadowHover = <BoxShadow>[
    BoxShadow(color: Color(0x1F342818), blurRadius: 30, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x14342818), blurRadius: 8, offset: Offset(0, 3)),
  ];

  /// Glow under the primary terracotta CTA.
  static const ctaShadow = <BoxShadow>[
    BoxShadow(color: Color(0x52D8650F), blurRadius: 22, offset: Offset(0, 10)),
  ];

  // ---- type: Fraunces (display) + Hanken Grotesk (body/ui) ----

  static TextStyle display(
    double size, {
    FontWeight weight = FontWeight.w600,
    Color color = ink900,
    double? height,
    double letterSpacing = -0.2,
  }) => GoogleFonts.fraunces(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  static TextStyle body(
    double size, {
    FontWeight weight = FontWeight.w500,
    Color color = ink900,
    double? height,
    double? letterSpacing,
  }) => GoogleFonts.hankenGrotesk(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  /// Uppercase field/section caption.
  static TextStyle label(double size, {Color color = ink400}) =>
      GoogleFonts.hankenGrotesk(
        fontSize: size,
        fontWeight: FontWeight.w700,
        color: color,
        letterSpacing: 0.5,
      );
}

/// Per-tenant **brand/primary** colour family for the storefront.
///
/// The storefront's neutrals (cream/ink) and secondary accents (sage/plum) stay
/// fixed in [Sf]; only the terracotta *brand* ramp is swapped per tenant. A
/// palette is derived from a single seed colour so the store owner picks one
/// colour and the whole storefront (splash, menu, checkout, CTAs) re-tints
/// coherently. When a tenant has set no colour, [terracotta] reproduces the
/// original [Sf] constants byte-for-byte, so untouched stores look unchanged.
@immutable
class BrandPalette {
  const BrandPalette({
    required this.brand50,
    required this.brand400,
    required this.brand500,
    required this.brand600,
    required this.brand700,
    required this.gradient,
    required this.ctaShadow,
  });

  final Color brand50;
  final Color brand400;
  final Color brand500;
  final Color brand600;
  final Color brand700;
  final LinearGradient gradient;
  final List<BoxShadow> ctaShadow;

  /// The storefront's original terracotta identity — the exact [Sf] constants.
  /// Used whenever a tenant hasn't chosen a brand colour.
  static const terracotta = BrandPalette(
    brand50: Sf.brand50,
    brand400: Sf.brand400,
    brand500: Sf.brand500,
    brand600: Sf.brand600,
    brand700: Sf.brand700,
    gradient: Sf.brandGradient,
    ctaShadow: Sf.ctaShadow,
  );

  /// Derive a full brand family from a single seed by stepping lightness in HSL,
  /// mirroring the tonal spacing of the default terracotta ramp. `500` is the
  /// seed itself; `400` is one step lighter, `600`/`700` progressively darker.
  factory BrandPalette.fromSeed(Color seed) {
    final hsl = HSLColor.fromColor(seed);
    Color lightness(double l) => hsl.withLightness(l.clamp(0.0, 1.0)).toColor();
    final b500 = seed;
    final b400 = lightness(hsl.lightness + 0.10);
    final b600 = lightness(hsl.lightness - 0.10);
    final b700 = lightness(hsl.lightness - 0.20);
    // A soft near-white tint of the hue for pill/chip backgrounds.
    final b50 = hsl
        .withLightness(0.93)
        .withSaturation((hsl.saturation * 0.6).clamp(0.0, 1.0))
        .toColor();
    return BrandPalette(
      brand50: b50,
      brand400: b400,
      brand500: b500,
      brand600: b600,
      brand700: b700,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [b500, b600],
      ),
      ctaShadow: [
        BoxShadow(
          color: b600.withValues(alpha: .32),
          blurRadius: 22,
          offset: const Offset(0, 10),
        ),
      ],
    );
  }

  /// Build from an optional `#RRGGBB` hex string (as carried by `StoreBranding`).
  /// Falls back to [terracotta] for null or malformed input so the storefront
  /// never breaks on bad data.
  static BrandPalette fromHex(String? hex) {
    final c = _parseHex(hex);
    return c == null ? terracotta : BrandPalette.fromSeed(c);
  }

  static Color? _parseHex(String? hex) {
    if (hex == null) return null;
    var h = hex.trim();
    if (h.startsWith('#')) h = h.substring(1);
    if (h.length == 6) h = 'FF$h';
    if (h.length != 8) return null;
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(v);
  }
}

/// Provides the resolved [BrandPalette] to the storefront subtree so any
/// descendant widget can read it from its [BuildContext] — via
/// `BrandScope.of(context)` — without threading the slug/ref down. Wrapped once
/// at the storefront root; falls back to [BrandPalette.terracotta] if absent.
class BrandScope extends InheritedWidget {
  const BrandScope({super.key, required this.palette, required super.child});

  final BrandPalette palette;

  static BrandPalette of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<BrandScope>();
    return scope?.palette ?? BrandPalette.terracotta;
  }

  @override
  bool updateShouldNotify(BrandScope oldWidget) => palette != oldWidget.palette;
}

/// Tenant-set landing-page backdrop: the store's background image full-bleed
/// under a warm cream scrim, with [child] on top. The scrim keeps ink-on-cream
/// text readable and lets the opaque white cards pop whatever the image is.
///
/// With no [imageUrl] (tenant set none) this returns [child] unchanged, so the
/// default flat-[Sf.cream50] look is byte-identical. A failed image load
/// degrades to the scrim alone (≈ the default look), never an error box.
class SfBackdrop extends StatelessWidget {
  const SfBackdrop({super.key, this.imageUrl, required this.child});

  final String? imageUrl;
  final Widget child;

  /// [Sf.cream50] at 80% alpha — the image reads as a ~20% watermark.
  static const _scrim = Color(0xCCFBF6EE);

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    if (url == null || url.isEmpty) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.network(
          url,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
        const ColoredBox(color: _scrim),
        child,
      ],
    );
  }
}
