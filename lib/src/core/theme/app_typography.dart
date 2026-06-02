import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_colors.dart';

/// Typography ported from the web theme's font families:
///  - display / headings: DM Serif Display
///  - body / UI: DM Sans
///  - numbers / receipts: JetBrains Mono
class AppTypography {
  const AppTypography._();

  static TextStyle display({
    double size = 32,
    FontWeight weight = FontWeight.w400,
    Color color = AppColors.charcoal900,
    double? height,
  }) =>
      GoogleFonts.dmSerifDisplay(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
      );

  static TextStyle mono({
    double size = 14,
    FontWeight weight = FontWeight.w500,
    Color color = AppColors.charcoal900,
  }) =>
      GoogleFonts.jetBrainsMono(
        fontSize: size,
        fontWeight: weight,
        color: color,
      );

  /// The DM Sans body text theme used as the base `TextTheme`.
  static TextTheme textTheme(TextTheme base) {
    final sans = GoogleFonts.dmSansTextTheme(base).apply(
      bodyColor: AppColors.charcoal900,
      displayColor: AppColors.charcoal900,
    );
    return sans.copyWith(
      // Headlines use the serif display face.
      displayLarge: display(size: 40, height: 1.1),
      displayMedium: display(size: 32, height: 1.15),
      displaySmall: display(size: 26, height: 1.2),
      headlineMedium: display(size: 22, height: 1.2),
      headlineSmall: display(size: 18, height: 1.25),
    );
  }
}
