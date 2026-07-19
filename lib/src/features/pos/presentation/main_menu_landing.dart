import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/category.dart';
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

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 240,
        mainAxisExtent: 150,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: groups.length,
      itemBuilder: (_, i) {
        final g = groups[i];
        return _MainCard(
          name: g.label,
          count: g.count,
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

class _MainCard extends StatelessWidget {
  const _MainCard({required this.name, required this.count, required this.onTap});
  final String name;
  final int count;
  final VoidCallback onTap;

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
            border: Border.all(color: AppColors.cream200),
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
                  color: AppColors.brand50,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(mainCategoryIcon(name),
                    color: AppColors.brand700, size: 28),
              ),
              const Spacer(),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal900,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$count ${count == 1 ? 'category' : 'categories'}',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
