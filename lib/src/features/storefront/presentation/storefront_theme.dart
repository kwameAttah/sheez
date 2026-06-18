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

  static const danger = Color(0xFFC0492F);

  // ---- shape ----
  static const radiusCard = 24.0;
  static const radiusInput = 16.0;
  static const radiusPill = 999.0;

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
  }) =>
      GoogleFonts.fraunces(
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
  }) =>
      GoogleFonts.hankenGrotesk(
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
