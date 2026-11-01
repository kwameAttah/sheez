import '../../storefront/data/storefront_models.dart';

/// One list a product can sit in on a custom online menu: a main menu's own
/// items ([subId] null) or one of its sub-menus.
class MenuPlace {
  const MenuPlace({required this.mainId, this.subId, required this.label});

  final String mainId;
  final String? subId;

  /// "Food › Mains", or just "Hampers" for a main menu's own items.
  final String label;

  @override
  bool operator ==(Object other) =>
      other is MenuPlace && other.mainId == mainId && other.subId == subId;

  @override
  int get hashCode => Object.hash(mainId, subId);
}

List<String> _ids(List<CustomMainMenu> mains, MenuPlace p) {
  for (final m in mains) {
    if (m.id != p.mainId) continue;
    if (p.subId == null) return m.productIds;
    for (final s in m.subs) {
      if (s.id == p.subId) return s.productIds;
    }
  }
  return const [];
}

/// Every list a product can be added to, in menu order. A main menu with
/// sub-menus offers each of them, and its own items only when it already holds
/// some (the "above the sub-menus" spot is rarely used, so it isn't offered).
List<MenuPlace> menuPlaces(List<CustomMainMenu> mains) => [
  for (final m in mains) ...[
    if (m.subs.isEmpty || m.productIds.isNotEmpty)
      MenuPlace(mainId: m.id, label: m.name),
    for (final s in m.subs)
      MenuPlace(mainId: m.id, subId: s.id, label: '${m.name} › ${s.name}'),
  ],
];

/// The lists [productId] already sits in.
List<MenuPlace> placesOf(List<CustomMainMenu> mains, String productId) => [
  for (final p in menuPlaces(mains))
    if (_ids(mains, p).contains(productId)) p,
];

/// Where a product of [categoryId] belongs on the online menu: the list that
/// already holds the most items from that category, so a new Mains dish lands
/// in "Food › Mains" and a new hamper in "Hampers". Null when the category has
/// no home there, which for a shop that pruned its menu means the category was
/// taken off on purpose (the product form then leaves the switch off).
/// [sellable] is the store's public menu, which says each product's category.
MenuPlace? suggestMenuPlace(
  List<CustomMainMenu> mains,
  MenuResponse sellable,
  String? categoryId,
) {
  if (categoryId == null) return null;
  final siblings = {
    for (final c in sellable.categories)
      if (c.id == categoryId) ...c.products.map((p) => p.id),
  };
  if (siblings.isEmpty) return null;
  MenuPlace? best;
  var most = 0;
  for (final p in menuPlaces(mains)) {
    final n = _ids(mains, p).where(siblings.contains).length;
    if (n > most) {
      best = p;
      most = n;
    }
  }
  return best;
}
