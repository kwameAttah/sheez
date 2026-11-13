// The "List" storefront layout's pure parts: how the menu tree flattens into
// one page of sections, where each section sits on that page (what lets a tab
// jump to a heading that has not been built yet), and the cart/order plumbing
// the shared item page relies on — a note stays with its plate, and the
// cashier sees the extras and the note.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_cart_controller.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_list_geometry.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_menu_tree.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';

MenuProduct _p(String id) =>
    MenuProduct(id: id, name: 'Item $id', sellingPrice: 10);

MenuCategory _c(
  String id,
  int order,
  List<MenuProduct> products, {
  String? group,
  bool buckets = false,
}) => MenuCategory(
  id: id,
  name: 'Cat $id',
  sortOrder: order,
  group: group,
  isBuckets: buckets,
  products: products,
);

void main() {
  group('layout value', () {
    test('LIST round-trips, any case', () {
      expect(StorefrontLayout.fromWire('LIST'), StorefrontLayout.list);
      expect(StorefrontLayout.fromWire('list'), StorefrontLayout.list);
      expect(StorefrontLayout.list.wire, 'LIST');
    });

    test('every layout has its own wire value', () {
      final wires = StorefrontLayout.values.map((l) => l.wire).toSet();
      expect(wires.length, StorefrontLayout.values.length);
    });
  });

  group('sections (POS menu)', () {
    final menu = MenuResponse(
      categories: [
        _c('jollof', 1, [_p('a'), _p('b')], group: 'Rice dishes'),
        _c('waakye', 2, [_p('c')], group: 'Rice dishes'),
        _c('drinks', 3, [_p('d')]),
        _c('empty', 4, const []),
        _c('buckets', 5, [_p('z')], buckets: true),
      ],
      uncategorized: [_p('u')],
    );

    test('a tab per category, in till order — groups are flattened away', () {
      final s = buildListSections(menu, StoreMenuSource.pos);
      expect(s.map((x) => x.name), ['Cat jollof', 'Cat waakye', 'Cat drinks', 'More']);
      expect(s.first.products.map((p) => p.id), ['a', 'b']);
    });

    test('empty and buckets categories get no tab', () {
      final names = buildListSections(menu, StoreMenuSource.pos).map((x) => x.name);
      expect(names, isNot(contains('Cat empty')));
      expect(names, isNot(contains('Cat buckets')));
    });

    test('section ids are unique (they key the tabs)', () {
      final ids = buildListSections(menu, StoreMenuSource.pos).map((x) => x.id);
      expect(ids.toSet().length, ids.length);
    });

    test('a group holding ONE category is named after the group, like the till', () {
      final one = MenuResponse(
        categories: [_c('k', 1, [_p('a')], group: 'Grills')],
        uncategorized: const [],
      );
      expect(buildListSections(one, StoreMenuSource.pos).single.name, 'Grills');
    });
  });

  group('sections (custom menu)', () {
    final menu = MenuResponse(
      categories: [_c('x', 1, [_p('a'), _p('b'), _p('c'), _p('d')])],
      uncategorized: const [],
      customMenu: const [
        CustomMainMenu(
          id: 'm1',
          name: 'Lunch',
          productIds: ['b'],
          subs: [
            CustomSubMenu(id: 's1', name: 'Cold', productIds: ['d', 'a']),
            CustomSubMenu(id: 's2', name: 'Gone', productIds: ['nope']),
          ],
        ),
        CustomMainMenu(id: 'm2', name: 'Drinks', productIds: ['c']),
      ],
    );

    test("a main menu's own items first, then each sub-menu, in the shop's order", () {
      final s = buildListSections(menu, StoreMenuSource.custom);
      expect(s.map((x) => x.name), ['Lunch', 'Cold', 'Drinks']);
      expect(s[1].products.map((p) => p.id), ['d', 'a']);
    });

    test('a custom menu that resolves to nothing falls back to the POS menu', () {
      final empty = MenuResponse(
        categories: menu.categories,
        uncategorized: const [],
        customMenu: const [CustomMainMenu(id: 'm', name: 'Ghost', productIds: ['nope'])],
      );
      expect(
        buildListSections(empty, StoreMenuSource.custom).map((x) => x.name),
        ['Cat x'],
      );
    });
  });

  group('geometry', () {
    const row = ListMenuGeometry.rowExtent;
    const head = ListMenuGeometry.headingExtent;
    const gap = ListMenuGeometry.sectionGap;

    test('one column: a section is a heading, a row per item and a gap', () {
      final g = ListMenuGeometry(itemCounts: [3, 1, 2], columns: 1);
      expect(g.offsets, [0, head + 3 * row + gap, 2 * head + 4 * row + 2 * gap]);
      expect(g.totalExtent, 3 * head + 6 * row + 3 * gap);
    });

    test('two columns: an odd item still takes a whole row', () {
      final g = ListMenuGeometry(itemCounts: [3, 4], columns: 2);
      expect(g.offsets[1], head + 2 * row + gap);
      expect(g.totalExtent, 2 * head + 4 * row + 2 * gap);
    });

    test('the active section is the last heading at or above the position', () {
      final g = ListMenuGeometry(itemCounts: [3, 1, 2], columns: 1);
      expect(g.sectionAt(-200), 0, reason: 'still in the header: first tab');
      expect(g.sectionAt(0), 0);
      expect(g.sectionAt(g.offsets[1] - 1), 0);
      expect(g.sectionAt(g.offsets[1]), 1);
      expect(g.sectionAt(g.offsets[2] + 5000), 2);
    });

    test('two columns from 760px', () {
      expect(ListMenuGeometry.columnsFor(390), 1);
      expect(ListMenuGeometry.columnsFor(759), 1);
      expect(ListMenuGeometry.columnsFor(760), 2);
    });
  });

  group('cart lines and notes', () {
    late ProviderContainer c;
    setUp(() {
      c = ProviderContainer();
      addTearDown(c.dispose);
    });
    StoreCartController cart() => c.read(storeCartProvider.notifier);
    List<StoreCartLine> lines() => c.read(storeCartProvider).lines;

    test('a plain line keeps the bare signature the quick-add stepper looks up', () {
      cart().add(_p('a'));
      expect(lines().single.signature, 'a#');
      cart().incrementSig('a#');
      expect(lines().single.quantity, 2);
    });

    test('the item page adds a quantity in one go', () {
      cart().add(_p('a'), quantity: 3);
      expect(c.read(storeCartProvider).itemCount, 3);
    });

    test('the same plate with a DIFFERENT note is its own line — no note is dropped', () {
      cart().add(_p('a'), notes: 'no onions');
      cart().add(_p('a'), notes: 'extra spicy');
      cart().add(_p('a'));
      expect(lines().map((l) => l.notes), ['no onions', 'extra spicy', null]);
    });

    test('the same plate with the SAME note merges', () {
      cart().add(_p('a'), notes: 'no onions');
      cart().add(_p('a'), notes: 'no onions', quantity: 2);
      expect(lines().single.quantity, 3);
    });

    test('the note travels on the order line', () {
      cart().add(_p('a'), notes: 'no onions');
      expect(cart().toOrderLines().single.toJson()['notes'], 'no onions');
    });
  });

  group("the cashier's order line", () {
    DeliveryOrderItem item(Map<String, dynamic> extra) => DeliveryOrderItem.fromJson({
      'id': 'i1',
      'productName': 'Assorted noodles',
      'quantity': 1,
      'unitPrice': 165,
      'total': 165,
      ...extra,
    });

    test('a plain item has no detail line', () {
      expect(item({}).detailLine, isNull);
      expect(item({'modifiers': null, 'notes': '  '}).detailLine, isNull);
    });

    test('extras, then the note', () {
      final i = item({
        'modifiers': [
          {'groupName': 'Extras', 'modifierName': 'Extra shrimp', 'priceAdjustmentCents': 5400},
          {'groupName': 'Drink', 'modifierName': 'Sprite', 'priceAdjustmentCents': 1600},
        ],
        'notes': 'no onions',
      });
      expect(i.modifierNames, ['Extra shrimp', 'Sprite']);
      expect(i.detailLine, 'Extra shrimp · Sprite · Note: no onions');
    });
  });
}
