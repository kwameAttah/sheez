import '../data/storefront_models.dart';

/// One sub-menu inside a [MenuSection] — a heading and its items.
class MenuSubSection {
  const MenuSubSection({
    required this.id,
    required this.name,
    required this.products,
    this.colorHex,
  });

  final String id;
  final String name;
  final List<MenuProduct> products;

  /// The POS category colour, when the shop set one — tints the category's
  /// card when the shop shows categories as cards.
  final String? colorHex;
}

/// One main menu (a tile on the "Menu sections" landing). Pure data, built by
/// [buildMenuSections]; the view never re-derives the tree.
class MenuSection {
  const MenuSection({
    required this.id,
    required this.name,
    this.imageUrl,
    this.colorHex,
    this.lead = const [],
    this.subs = const [],
  });

  final String id;
  final String name;

  /// Only a custom main menu can carry a photo; POS menus draw a monogram.
  final String? imageUrl;

  /// The POS category colour, when the shop set one. Null → the view picks a
  /// stable colour from the id.
  final String? colorHex;

  /// Items shown ABOVE the sub-menus, with no heading.
  final List<MenuProduct> lead;
  final List<MenuSubSection> subs;

  List<MenuProduct> get products => [
    ...lead,
    ...subs.expand((s) => s.products),
  ];
  int get itemCount =>
      lead.length + subs.fold(0, (n, s) => n + s.products.length);
}

/// The landing tiles for the "Menu sections" layout.
///
/// [StoreMenuSource.custom] uses the shop's own tree (already filtered to
/// products on sale by the server, but resolved again here so the admin preview
/// — which passes an unsaved draft — gets the same guarantee). If that comes
/// out EMPTY it falls back to the POS tree, so a half-finished setup never
/// shows a blank store.
///
/// The POS tree mirrors the till: each `group` is a main menu whose categories
/// are its sub-menus; a category with no group is a main menu of its own;
/// products with no category go into a final "More" menu ("Everything" when it
/// is the only one). Buckets categories stay in their own storefront section.
List<MenuSection> buildMenuSections(MenuResponse menu, StoreMenuSource source) {
  if (source == StoreMenuSource.custom) {
    final custom = _customSections(menu);
    if (custom.isNotEmpty) return custom;
  }
  return _posSections(menu);
}

List<MenuSection> _posSections(MenuResponse menu) {
  final cats =
      menu.categories
          .where((c) => !c.isBuckets && c.products.isNotEmpty)
          .toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  // Main menus in first-appearance order (categories are already in the till's
  // sortOrder), so the online menu reads in the same order as the POS.
  final order = <String>[];
  final grouped = <String, List<MenuCategory>>{};
  for (final c in cats) {
    final g = c.group?.trim() ?? '';
    final key = g.isEmpty ? 'cat:${c.id}' : 'group:${g.toLowerCase()}';
    if (!grouped.containsKey(key)) order.add(key);
    grouped.putIfAbsent(key, () => []).add(c);
  }

  final sections = <MenuSection>[];
  for (final key in order) {
    final members = grouped[key]!;
    if (key.startsWith('cat:')) {
      final c = members.single;
      sections.add(
        MenuSection(
          id: c.id,
          name: c.name,
          colorHex: c.color,
          lead: c.products,
        ),
      );
      continue;
    }
    final name = members.first.group!.trim();
    // A group holding a single category needs no sub-menu chips: its items
    // become the menu's own items.
    if (members.length == 1) {
      sections.add(
        MenuSection(
          id: key,
          name: name,
          colorHex: members.first.color,
          lead: members.first.products,
        ),
      );
      continue;
    }
    sections.add(
      MenuSection(
        id: key,
        name: name,
        colorHex: members.first.color,
        subs: [
          for (final c in members)
            MenuSubSection(
              id: c.id,
              name: c.name,
              products: c.products,
              colorHex: c.color,
            ),
        ],
      ),
    );
  }

  if (menu.uncategorized.isNotEmpty) {
    sections.add(
      MenuSection(
        id: 'more',
        name: sections.isEmpty ? 'Everything' : 'More',
        lead: menu.uncategorized,
      ),
    );
  }
  return sections;
}

List<MenuSection> _customSections(MenuResponse menu) {
  final byId = {for (final p in regularMenuProducts(menu)) p.id: p};
  List<MenuProduct> resolve(List<String> ids) => [
    for (final id in ids)
      if (byId[id] != null) byId[id]!,
  ];

  final sections = <MenuSection>[];
  for (final m in menu.customMenu) {
    final subs = [
      for (final s in m.subs)
        MenuSubSection(id: s.id, name: s.name, products: resolve(s.productIds)),
    ].where((s) => s.products.isNotEmpty).toList();
    final lead = resolve(m.productIds);
    if (lead.isEmpty && subs.isEmpty) continue;
    sections.add(
      MenuSection(
        id: m.id,
        name: m.name,
        imageUrl: (m.imageUrl?.isNotEmpty ?? false) ? m.imageUrl : null,
        lead: lead,
        subs: subs,
      ),
    );
  }
  return sections;
}

/// The "List" layout's sections: the same tree [buildMenuSections] builds,
/// flattened to one level — a tab and a heading each, in menu order.
///
/// A main menu's own items come first under the menu's name; each of its
/// sub-menus then follows under its own name. So a POS group "Rice dishes"
/// holding Jollof and Waakye reads "Jollof", "Waakye", exactly as a customer
/// would look for them, and a custom menu keeps the order the shop arranged.
List<MenuSubSection> buildListSections(
  MenuResponse menu,
  StoreMenuSource source,
) => [
  for (final m in buildMenuSections(menu, source)) ...[
    if (m.lead.isNotEmpty)
      MenuSubSection(
        id: m.id,
        name: m.name,
        products: m.lead,
        colorHex: m.colorHex,
      ),
    for (final s in m.subs)
      if (s.products.isNotEmpty)
        MenuSubSection(
          id: '${m.id}/${s.id}',
          name: s.name,
          products: s.products,
          colorHex: s.colorHex,
        ),
  ],
];

/// Every product a regular (non-buckets) menu may show.
List<MenuProduct> regularMenuProducts(MenuResponse menu) => [
  ...menu.categories.where((c) => !c.isBuckets).expand((c) => c.products),
  ...menu.uncategorized,
];

/// The Showcase "Featured" row: the shop's picks in its order, or — with none
/// picked — the first 8 products that have a photo. Empty means hide the row:
/// a strip of placeholder tiles is worse than no row at all.
List<MenuProduct> resolveFeatured(MenuResponse menu, List<String> featuredIds) {
  final all = regularMenuProducts(menu);
  if (featuredIds.isNotEmpty) {
    final byId = {for (final p in all) p.id: p};
    final picked = [
      for (final id in featuredIds)
        if (byId[id] != null) byId[id]!,
    ];
    if (picked.isNotEmpty) return picked;
  }
  return all
      .where((p) => p.image != null && p.image!.isNotEmpty)
      .take(8)
      .toList();
}

/// The Showcase category sections: one per non-buckets category with items, in
/// the till's order, then "More" for uncategorized products.
List<MenuSubSection> showcaseSections(MenuResponse menu) => [
  for (final c in menu.categories.where(
    (c) => !c.isBuckets && c.products.isNotEmpty,
  ))
    MenuSubSection(id: c.id, name: c.name, products: c.products),
  if (menu.uncategorized.isNotEmpty)
    MenuSubSection(
      id: 'more',
      name: menu.categories.any((c) => !c.isBuckets && c.products.isNotEmpty)
          ? 'More'
          : 'Everything',
      products: menu.uncategorized,
    ),
];
