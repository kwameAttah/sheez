import 'package:flutter/material.dart';

import 'app_colors.dart';

/// Box shadows ported from the web theme's `boxShadow` tokens
/// (`../client/tailwind.config.js`).
class AppShadows {
  const AppShadows._();

  /// `shadow-card` — the default card elevation.
  static const List<BoxShadow> card = [
    BoxShadow(color: Color(0x08000000), blurRadius: 0, spreadRadius: 1),
    BoxShadow(color: Color(0x0D000000), blurRadius: 4, offset: Offset(0, 2)),
    BoxShadow(color: Color(0x0D000000), blurRadius: 24, offset: Offset(0, 12)),
  ];

  /// `shadow-soft`
  static const List<BoxShadow> soft = [
    BoxShadow(
      color: Color(0x12000000),
      blurRadius: 15,
      spreadRadius: -3,
    ),
    BoxShadow(
      color: Color(0x0A000000),
      blurRadius: 20,
      spreadRadius: -2,
      offset: Offset(0, 10),
    ),
  ];

  /// `shadow-warm` — terracotta-tinted glow used on primary/hover states.
  static List<BoxShadow> warm = [
    BoxShadow(
      color: AppColors.brand500.withValues(alpha: 0.15),
      blurRadius: 14,
      offset: const Offset(0, 4),
    ),
  ];

  /// `shadow-warm-lg`
  static List<BoxShadow> warmLg = [
    BoxShadow(
      color: AppColors.brand500.withValues(alpha: 0.25),
      blurRadius: 40,
      spreadRadius: -10,
      offset: const Offset(0, 10),
    ),
  ];
}
