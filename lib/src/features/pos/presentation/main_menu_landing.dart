import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/category.dart';
import '../../settings/data/settings_repository.dart';
import '../data/pos_repository.dart';
import 'main_category_icon.dart';

/// The first screen of the POS drill-down menu: a grid of large cards, one per
/// distinct main category (group) the tenant defined. Tapping a card drills into
/// that group (sets [posGroupProvider]); the catalog then shows that group's
/// subcategory chips + products. Only rendered when the grouped-menu setting is
/// on and there are ≥2 groups (see pos_page.dart).
class MainMenuLanding extends ConsumerWidget {
  const MainMenuLanding({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(posCategoriesProvider);

    // Distinct groups in sortOrder (first-appearance) order, with a category
    // count. `key` is the value pushed into posGroupProvider; `label` is shown.
    final groups = categories.maybeWhen(
      data: _groupsFrom,
      orElse: () => const <({String key, String label, int count})>[],
    );
    if (groups.isEmpty) return const SizedBox.shrink();
    // The shop's POS design text size (1.0 unless they changed it).
    final scale = ref.watch(posDesignProvider).textSize.scale;

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      gridDelegate: posMenuCardGrid(scale),
      itemCount: groups.length,
      itemBuilder: (_, i) {
        final g = groups[i];
        return PosMenuCard(
          name: g.label,
          caption: '${g.count} ${g.count == 1 ? 'category' : 'categories'}',
          icon: mainCategoryIcon(g.label),
          scale: scale,
          onTap: () => ref.read(posGroupProvider.notifier).state = g.key,
        );
      },
    );
  }

  /// Real groups first (in sortOrder / first-appearance order), then a synthetic
  /// "Other" card gathering any categories left without a main-category so they
  /// stay reachable on the POS instead of vanishing from the grouped menu.
  static List<({String key, String label, int count})> _groupsFrom(
      List<Category> cs) {
    final order = <String>[];
    final counts = <String, int>{};
    var ungrouped = 0;
    for (final c in cs) {
      if (categoryIsUngrouped(c)) {
        ungrouped++;
        continue;
      }
      final g = c.group!.trim();
      if (!counts.containsKey(g)) order.add(g);
      counts[g] = (counts[g] ?? 0) + 1;
    }
    return [
      for (final g in order) (key: g, label: g, count: counts[g]!),
      if (ungrouped > 0)
        (
          key: kPosUngroupedGroupKey,
          label: kPosUngroupedGroupLabel,
          count: ungrouped,
        ),
    ];
  }
}

/// Grid geometry for [PosMenuCard]s. At [scale] 1.0 this is the original
/// main-menu grid; bigger text gets proportionally bigger cards.
SliverGridDelegate posMenuCardGrid(double scale) {
  final grow = scale > 1 ? scale : 1.0;
  return SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 240 * (1 + (grow - 1) * 0.5),
    mainAxisExtent: 150 + (grow - 1) * 60,
    crossAxisSpacing: 14,
    mainAxisSpacing: 14,
  );
}

/// A large tappable card for one step of the POS menu: a main menu on the
/// landing, or a category when the shop shows categories as cards. [color]
/// tints the icon (a category's own colour); null uses the brand colour.
class PosMenuCard extends StatelessWidget {
  const PosMenuCard({
    super.key,
    required this.name,
    required this.icon,
    required this.onTap,
    this.caption,
    this.color,
    this.scale = 1.0,
  });
  final String name;
  final IconData icon;
  final VoidCallback onTap;
  final String? caption;
  final Color? color;
  final double scale;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
                color: color?.withValues(alpha: 0.55) ?? AppColors.cream200),
          ),
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: color?.withValues(alpha: 0.16) ?? AppColors.brand50,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: color ?? AppColors.brand700, size: 28),
              ),
              const Spacer(),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17 * scale,
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal900,
                ),
              ),
              if (caption != null) ...[
                const SizedBox(height: 2),
                Text(
                  caption!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12 * scale, color: AppColors.charcoal500),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
