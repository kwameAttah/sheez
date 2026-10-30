import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_menu_tree.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';

MenuProduct _p(String id, {String? image}) =>
    MenuProduct(id: id, name: 'Item $id', sellingPrice: 10, image: image);

MenuCategory _c(String id, int order, List<MenuProduct> products, {String? group, bool buckets = false}) =>
    MenuCategory(id: id, name: 'Cat $id', sortOrder: order, group: group, isBuckets: buckets, products: products);

void main() {
  group('layout + flag defaults', () {
    test('unknown, missing or lowercase layout', () {
      expect(StorefrontLayout.fromWire(null), StorefrontLayout.classic);
      expect(StorefrontLayout.fromWire('NEON'), StorefrontLayout.classic);
      expect(StorefrontLayout.fromWire('showcase'), StorefrontLayout.showcase);
      expect(StorefrontLayout.fromWire('MENU'), StorefrontLayout.menu);
    });

    test('an older server (no design keys) reads as Classic + takes orders + POS', () {
      final b = StoreBranding.fromJson({'name': 'Shop', 'currencySymbol': '₵'});
      expect(b.layout, StorefrontLayout.classic);
      expect(b.takeOrders, isTrue);
      expect(b.menuSource, StoreMenuSource.pos);
      expect(b.showcase.bannerUrl, isNull);
    });

    test('only an explicit false makes a store browse-only', () {
      expect(StoreBranding.fromJson({'name': 'S', 'takeOrders': false}).takeOrders, isFalse);
      expect(StoreBranding.fromJson({'name': 'S', 'takeOrders': null}).takeOrders, isTrue);
    });

    test('anything but CUSTOM is the POS menu', () {
      expect(StoreMenuSource.fromWire('custom'), StoreMenuSource.custom);
      expect(StoreMenuSource.fromWire('x'), StoreMenuSource.pos);
    });
  });

  group('POS menu tree', () {
    test('groups become main menus with their categories as sub-menus, in till order', () {
      final menu = MenuResponse(
        categories: [
          _c('drinks', 3, [_p('d1')]),
          _c('jollof', 1, [_p('j1'), _p('j2')], group: 'Rice dishes'),
          _c('waakye', 2, [_p('w1')], group: 'rice DISHES '),
        ],
        uncategorized: const [],
      );
      final s = buildMenuSections(menu, StoreMenuSource.pos);
      expect(s.map((x) => x.name), ['Rice dishes', 'Cat drinks']);
      expect(s.first.subs.map((x) => x.id), ['jollof', 'waakye']);
      expect(s.first.itemCount, 3);
    });

    test('an ungrouped category is its own main menu with no sub-menus', () {
      final s = buildMenuSections(
        MenuResponse(categories: [_c('a', 1, [_p('1')])], uncategorized: const []),
        StoreMenuSource.pos,
      );
      expect(s.single.subs, isEmpty);
      expect(s.single.lead.single.id, '1');
    });

    test('a group holding one category needs no sub-menu chips', () {
      final s = buildMenuSections(
        MenuResponse(categories: [_c('a', 1, [_p('1')], group: 'Mains')], uncategorized: const []),
        StoreMenuSource.pos,
      );
      expect(s.single.name, 'Mains');
      expect(s.single.subs, isEmpty);
      expect(s.single.lead.single.id, '1');
    });

    test('uncategorized items go into "More", or "Everything" when alone', () {
      final withCats = buildMenuSections(
        MenuResponse(categories: [_c('a', 1, [_p('1')])], uncategorized: [_p('u')]),
        StoreMenuSource.pos,
      );
      expect(withCats.last.name, 'More');
      final alone = buildMenuSections(
        MenuResponse(categories: const [], uncategorized: [_p('u')]),
        StoreMenuSource.pos,
      );
      expect(alone.single.name, 'Everything');
    });

    test('empty and buckets categories are hidden', () {
      final s = buildMenuSections(
        MenuResponse(
          categories: [_c('empty', 1, const []), _c('b', 2, [_p('x')], buckets: true), _c('ok', 3, [_p('y')])],
          uncategorized: const [],
        ),
        StoreMenuSource.pos,
      );
      expect(s.map((x) => x.id), ['ok']);
    });
  });

  group('custom menu', () {
    final base = [_c('a', 1, [_p('1'), _p('2'), _p('3')])];

    test('resolves ids in the shop\'s order and drops dead ones and empty menus', () {
      final menu = MenuResponse(
        categories: base,
        uncategorized: const [],
        customMenu: const [
          CustomMainMenu(id: 'm1', name: 'Lunch', productIds: ['3', 'gone', '1'], subs: [
            CustomSubMenu(id: 's1', name: 'Dead', productIds: ['gone']),
            CustomSubMenu(id: 's2', name: 'Live', productIds: ['2']),
          ]),
          CustomMainMenu(id: 'm2', name: 'Ghost', productIds: ['gone']),
        ],
      );
      final s = buildMenuSections(menu, StoreMenuSource.custom);
      expect(s.single.name, 'Lunch');
      expect(s.single.lead.map((p) => p.id), ['3', '1']);
      expect(s.single.subs.map((x) => x.name), ['Live']);
    });

    test('an empty custom menu falls back to the POS tree', () {
      final menu = MenuResponse(
        categories: base,
        uncategorized: const [],
        customMenu: const [CustomMainMenu(id: 'm', name: 'Ghost', productIds: ['gone'])],
      );
      expect(buildMenuSections(menu, StoreMenuSource.custom).single.id, 'a');
    });

    test('a custom menu round-trips through JSON', () {
      const m = CustomMainMenu(
        id: 'm',
        name: 'Lunch',
        imageUrl: 'https://x/y.jpg',
        productIds: ['1'],
        subs: [CustomSubMenu(id: 's', name: 'Cold', productIds: ['2'])],
      );
      final back = CustomMainMenu.fromJson(m.toJson());
      expect(back.toJson(), m.toJson());
      expect(back.itemCount, 2);
    });
  });

  group('showcase featured row', () {
    final menu = MenuResponse(
      categories: [_c('a', 1, [_p('1'), _p('2', image: 'u2'), _p('3', image: 'u3')])],
      uncategorized: const [],
    );

    test('uses the shop\'s picks in its order', () {
      expect(resolveFeatured(menu, ['3', 'gone', '1']).map((p) => p.id), ['3', '1']);
    });

    test('with none picked, shows products that have a photo', () {
      expect(resolveFeatured(menu, const []).map((p) => p.id), ['2', '3']);
    });

    test('no picks and no photos → no row at all', () {
      final bare = MenuResponse(categories: [_c('a', 1, [_p('1')])], uncategorized: const []);
      expect(resolveFeatured(bare, const []), isEmpty);
    });
  });
}
