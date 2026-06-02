import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

enum StatusTone { neutral, brand, success, warning, danger, info }

/// A small pill label used for statuses (session open, sale voided, low stock…).
class StatusChip extends StatelessWidget {
  const StatusChip(this.label, {super.key, this.tone = StatusTone.neutral, this.icon});

  final String label;
  final StatusTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      StatusTone.brand => (AppColors.brand50, AppColors.brand700),
      StatusTone.success => (AppColors.sage100, AppColors.sage700),
      StatusTone.warning => (const Color(0xFFFBF1DD), const Color(0xFF9A6B14)),
      StatusTone.danger => (const Color(0xFFF8E3E3), AppColors.danger),
      StatusTone.info => (const Color(0xFFE3EEF8), AppColors.info),
      StatusTone.neutral => (AppColors.cream100, AppColors.charcoal700),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
