import 'package:flutter/material.dart';

/// Picks a fitting icon for a free-form main-category (group) name so the POS
/// drill-down "main menu" cards look nice without any per-tenant configuration.
/// Matching is by keyword (case-insensitive substring), with a sensible default.
IconData mainCategoryIcon(String group) {
  final g = group.toLowerCase();

  bool has(List<String> keys) => keys.any((k) => g.contains(k));

  if (has(['cocktail', 'bar', 'alcohol', 'liquor', 'wine', 'beer', 'spirit'])) {
    return Icons.local_bar_rounded;
  }
  if (has(['coffee', 'tea', 'cafe', 'hot drink', 'espresso'])) {
    return Icons.local_cafe_rounded;
  }
  if (has(['smoothie', 'juice', 'shake'])) {
    return Icons.local_drink_rounded;
  }
  if (has(['drink', 'beverage', 'soda', 'water', 'refresh'])) {
    return Icons.local_drink_rounded;
  }
  if (has(['dessert', 'cake', 'sweet', 'pastr', 'bakery', 'ice cream'])) {
    return Icons.cake_rounded;
  }
  if (has(['breakfast', 'brunch', 'morning'])) {
    return Icons.free_breakfast_rounded;
  }
  if (has(['pizza'])) return Icons.local_pizza_rounded;
  if (has(['burger', 'fast'])) return Icons.lunch_dining_rounded;
  if (has(['snack', 'starter', 'appet', 'side', 'bite'])) {
    return Icons.tapas_rounded;
  }
  if (has(['seafood', 'fish'])) return Icons.set_meal_rounded;
  if (has(['food', 'meal', 'main', 'kitchen', 'dish', 'lunch', 'dinner'])) {
    return Icons.restaurant_rounded;
  }
  // Generic, still menu-flavoured default.
  return Icons.restaurant_menu_rounded;
}
