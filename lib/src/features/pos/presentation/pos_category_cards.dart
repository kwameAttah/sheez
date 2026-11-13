import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/product.dart';
import '../../settings/data/settings_repository.dart';
import '../data/pos_repository.dart';
import 'main_category_icon.dart';
import 'main_menu_landing.dart';

/// One category as the POS menu offers it (a chip, or a card).
typedef PosCategoryEntry = ({
  String id,
  String name,
  String? color,
  String? group,
});

/// True once the cashier tapped "All items" on the category cards — the POS
/// then lists everything in scope, as the "All" chip does. Only used when the
/// shop shows categories as cards (Settings → POS design).
final posBrowseAllProvider = StateProvider.autoDispose<bool>((ref) => false);

/// The categories the POS offers right now, narrowed to the selected main menu
/// ([posGroupProvider]) when there is one. Prefers the authoritative,
/// sortOrder-ordered categories list; if it's unavailable, derives them
/// (alphabetically) from the loaded products so the menu still renders.
List<PosCategoryEntry> posScopedCategories(WidgetRef ref) {
  final categories = ref.watch(posCategoriesProvider);
  final catalog = ref.watch(posCatalogProvider);
  final group = ref.watch(posGroupProvider);

  var cats = categories.maybeWhen(
    data: (cs) => cs.isNotEmpty
        ? <PosCategoryEntry>[
            for (final c in cs)
              (id: c.id, name: c.name, color: c.color, group: c.group)
          ]
        : _fromCatalog(catalog),
    orElse: () => _fromCatalog(catalog),
  );
  // Narrow to the selected main category (group). The synthetic "Other" bucket
  // matches categories left without a group.
  if (group != null) {
    cats = group == kPosUngroupedGroupKey
        ? [for (final c in cats) if ((c.group ?? '').trim().isEmpty) c]
        : [for (final c in cats) if (c.group == group) c];
  }
  return cats;
}

/// Fallback source: distinct categories present on the loaded catalog, sorted
/// by name. Each product carries its `category`, so the menu still appears when
/// [posCategoriesProvider] is unavailable (offline / endpoint error). The
/// product's embedded category has no group, so these degrade to flat.
List<PosCategoryEntry> _fromCatalog(AsyncValue<List<Product>> catalog) {
  return catalog.maybeWhen(
    data: (products) {
      final seen = <String>{};
      final out = <PosCategoryEntry>[];
      for (final p in products) {
        final c = p.category;
        if (c != null && c.id.isNotEmpty && seen.add(c.id)) {
          out.add((id: c.id, name: c.name, color: c.color, group: null));
        }
      }
      out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return out;
    },
    orElse: () => const [],
  );
}

/// `#F59E0B` → [Color]; null when absent or malformed.
Color? parsePosColor(String? hex) {
  if (hex == null) return null;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(v);
}

/// The display name of the selected main menu, or null when there is none.
String? posGroupLabel(String? group) =>
    group == kPosUngroupedGroupKey ? kPosUngroupedGroupLabel : group;

/// "Categories as cards": one card per category in scope, tapped before its
/// products, plus an "All items" card first (the "All" chip's twin). Tapping a
/// category sets [posCategoryProvider], exactly as its chip would.
class PosCategoryCards extends ConsumerWidget {
  const PosCategoryCards({super.key, required this.categories});

  final List<PosCategoryEntry> categories;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(posDesignProvider).textSize.scale;
    final groupLabel = posGroupLabel(ref.watch(posGroupProvider));
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      gridDelegate: posMenuCardGrid(scale),
      itemCount: categories.length + 1,
      itemBuilder: (_, i) {
        if (i == 0) {
          return PosMenuCard(
            name: groupLabel == null ? 'All items' : 'All $groupLabel',
            icon: Icons.apps_rounded,
            scale: scale,
            onTap: () => ref.read(posBrowseAllProvider.notifier).state = true,
          );
        }
        final c = categories[i - 1];
        return PosMenuCard(
          name: c.name,
          icon: mainCategoryIcon(c.name),
          color: parsePosColor(c.color),
          scale: scale,
          onTap: () => ref.read(posCategoryProvider.notifier).state = c.id,
        );
      },
    );
  }
}

/// Shown above the products once a category card was tapped: a back affordance
/// that walks up ONE level (to the category cards) and the name of where the
/// cashier is. [backLabel] names where Back goes.
class PosCategoryBackBar extends ConsumerWidget {
  const PosCategoryBackBar({
    super.key,
    required this.backLabel,
    required this.current,
  });

  final String backLabel;
  final String current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 4),
      child: Row(
        children: [
          Flexible(
            child: TextButton.icon(
              onPressed: () {
                ref.read(posCategoryProvider.notifier).state = null;
                ref.read(posBrowseAllProvider.notifier).state = false;
              },
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: Text(backLabel,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              style: TextButton.styleFrom(foregroundColor: AppColors.brand700),
            ),
          ),
          const SizedBox(width: 4),
          const Text('/', style: TextStyle(color: AppColors.charcoal500)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.charcoal900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
