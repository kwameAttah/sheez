import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'app_card.dart';

/// A compact metric card: a tone-tinted icon chip above a large value and a
/// muted label. Shared by the dashboard and customers stat rows.
///
/// Pass [onTap] to make the card a doorway to the detail behind its figure. It
/// then grows a chevron so the card advertises itself as tappable — a stat that
/// only reveals it is interactive once you touch it is a stat nobody taps.
class StatCard extends StatelessWidget {
  const StatCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.tone,
    this.onTap,
    this.semanticHint,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color tone;

  /// Opens this stat's detail. Null (the default) leaves the card inert.
  final VoidCallback? onTap;

  /// Screen-reader hint describing what tapping does, e.g. "See today's sales
  /// by payment method". Ignored when [onTap] is null.
  final String? semanticHint;

  @override
  Widget build(BuildContext context) {
    final card = AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: tone.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: tone, size: 20),
              ),
              const Spacer(),
              if (onTap != null)
                Icon(Icons.chevron_right_rounded,
                    size: 20, color: tone.withValues(alpha: 0.55)),
            ],
          ),
          const SizedBox(height: 12),
          Text(value, style: AppTypography.display(size: 24)),
          Text(label,
              style: const TextStyle(color: AppColors.charcoal500, fontSize: 13)),
        ],
      ),
    );

    if (onTap == null) return card;
    // Annotate only — the value and label stay as their own nodes so screen
    // readers (and the web semantics tree the QA harness drives) still see them.
    return Semantics(button: true, hint: semanticHint, child: card);
  }
}
