import 'package:flutter/material.dart';

/// The Sheez palette: leaf green and sun yellow from the logo, on green-tinted
/// paper neutrals.
///
/// Each ramp exposes the Tailwind 50–950 stops as `Color` constants plus a
/// `MaterialColor` for convenience with widgets that expect swatches.
class AppColors {
  const AppColors._();

  // ---- brand (leaf green) — primary ----
  // Built on the Sheez logo: 400 is the logo's own green (#48A060); 500 is
  // deepened so white text on it passes contrast.
  static const brand50 = Color(0xFFEEF7F1);
  static const brand100 = Color(0xFFD8ECDE);
  static const brand200 = Color(0xFFB2DABF);
  static const brand300 = Color(0xFF82C298);
  static const brand400 = Color(0xFF48A060);
  static const brand500 = Color(0xFF2E7D4A);
  static const brand600 = Color(0xFF256A3E);
  static const brand700 = Color(0xFF1E5632);
  static const brand800 = Color(0xFF194529);
  static const brand900 = Color(0xFF153922);
  static const brand950 = Color(0xFF0A2013);

  // ---- sage (green) — secondary ----
  // Re-centered on the Sheez logo leaf green (#186838).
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

  // ---- sun (yellow) — accent ----
  // The logo's dome (#F0C850). An accent only: highlights and decoration, never
  // behind white text.
  static const sun50 = Color(0xFFFFF9E6);
  static const sun100 = Color(0xFFFDEFC2);
  static const sun200 = Color(0xFFF8E08E);
  static const sun300 = Color(0xFFF4D46A);
  static const sun400 = Color(0xFFF0C850);
  static const sun500 = Color(0xFFE0B030);
  static const sun600 = Color(0xFFB98A1C);
  static const sun700 = Color(0xFF8F6914);

  // ---- cream — surfaces / background ----
  // Named `cream` for history; these are now green-tinted paper neutrals that
  // sit with the leaf green rather than the old warm beige.
  static const cream50 = Color(0xFFFCFDFB);
  static const cream100 = Color(0xFFF6FAF6);
  static const cream200 = Color(0xFFEDF4EE);
  static const cream300 = Color(0xFFDDE9DF);
  static const cream400 = Color(0xFFC6D8C9);
  static const cream500 = Color(0xFFA9C2AE);
  static const cream600 = Color(0xFF86A68D);
  static const cream700 = Color(0xFF66876D);
  static const cream800 = Color(0xFF4E6B55);
  static const cream900 = Color(0xFF3F5645);
  static const cream950 = Color(0xFF223026);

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

  static const MaterialColor brand = MaterialColor(0xFF2E7D4A, {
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
