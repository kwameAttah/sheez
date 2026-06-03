import 'package:flutter/material.dart';

/// Warm-artisan palette, ported 1:1 from `../client/tailwind.config.js`.
///
/// Each ramp exposes the Tailwind 50–950 stops as `Color` constants plus a
/// `MaterialColor` for convenience with widgets that expect swatches.
class AppColors {
  const AppColors._();

  // ---- brand (terracotta) — primary ----
  // Re-centered on the goFoodBase logo terracotta (#E04818); the darkest stop
  // is the logo's wordmark/bowl brown (#381000).
  static const brand50 = Color(0xFFFEF3EE);
  static const brand100 = Color(0xFFFCE1D4);
  static const brand200 = Color(0xFFF9C2A6);
  static const brand300 = Color(0xFFF49A6E);
  static const brand400 = Color(0xFFEC6E3A);
  static const brand500 = Color(0xFFE04818);
  static const brand600 = Color(0xFFC03A12);
  static const brand700 = Color(0xFF9C2F12);
  static const brand800 = Color(0xFF7A2814);
  static const brand900 = Color(0xFF5C2113);
  static const brand950 = Color(0xFF381000);

  // ---- sage (green) — secondary ----
  // Re-centered on the goFoodBase logo leaf green (#186838).
  static const sage50 = Color(0xFFEEF6F0);
  static const sage100 = Color(0xFFD6EADD);
  static const sage200 = Color(0xFFABD3B9);
  static const sage300 = Color(0xFF75B68C);
  static const sage400 = Color(0xFF3F9460);
  static const sage500 = Color(0xFF186838);
  static const sage600 = Color(0xFF14542E);
  static const sage700 = Color(0xFF124426);
  static const sage800 = Color(0xFF103820);
  static const sage900 = Color(0xFF0E2E1B);
  static const sage950 = Color(0xFF06160C);

  // ---- cream — surfaces / background ----
  static const cream50 = Color(0xFFFEFDFB);
  static const cream100 = Color(0xFFFDF9F3);
  static const cream200 = Color(0xFFFAF2E5);
  static const cream300 = Color(0xFFF5E6D0);
  static const cream400 = Color(0xFFEDD5B4);
  static const cream500 = Color(0xFFE3C095);
  static const cream600 = Color(0xFFD5A36E);
  static const cream700 = Color(0xFFC58654);
  static const cream800 = Color(0xFFA46D46);
  static const cream900 = Color(0xFF865A3C);
  static const cream950 = Color(0xFF472D1D);

  // ---- charcoal — text ----
  static const charcoal50 = Color(0xFFF6F6F6);
  static const charcoal100 = Color(0xFFE7E7E7);
  static const charcoal200 = Color(0xFFD1D1D1);
  static const charcoal300 = Color(0xFFB0B0B0);
  static const charcoal400 = Color(0xFF888888);
  static const charcoal500 = Color(0xFF6D6D6D);
  static const charcoal600 = Color(0xFF5D5D5D);
  static const charcoal700 = Color(0xFF4F4F4F);
  static const charcoal800 = Color(0xFF454545);
  static const charcoal900 = Color(0xFF3D3D3D);
  static const charcoal950 = Color(0xFF262626);

  // ---- semantic ----
  static const success = sage500;
  static const warning = Color(0xFFD9A441);
  static const danger = Color(0xFFC23B3B);
  static const info = Color(0xFF3B7BC2);

  static const MaterialColor brand = MaterialColor(0xFFE04818, {
    50: brand50,
    100: brand100,
    200: brand200,
    300: brand300,
    400: brand400,
    500: brand500,
    600: brand600,
    700: brand700,
    800: brand800,
    900: brand900,
  });
}
