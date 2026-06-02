import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import '../utils/formatters.dart';

/// Monospaced money display so figures align in lists and receipts.
class MoneyText extends StatelessWidget {
  const MoneyText(
    this.amount, {
    super.key,
    this.symbol = '₵',
    this.size = 15,
    this.weight = FontWeight.w600,
    this.color = AppColors.charcoal900,
  });

  final num amount;
  final String symbol;
  final double size;
  final FontWeight weight;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      Formatters.money(amount, symbol: symbol),
      style: AppTypography.mono(size: size, weight: weight, color: color),
    );
  }
}
