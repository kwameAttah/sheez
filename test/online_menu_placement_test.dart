// "Add to my online menu" in the product form, for a store whose online menu is
// its own custom menu: where a new product goes, when the switch starts on, and
// that saving the product puts it there.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/categories/data/categories_repository.dart';
import 'package:foodbase_mobile/src/features/products/data/products_repository.dart';
import 'package:foodbase_mobile/src/features/products/presentation/products_page.dart';
import 'package:foodbase_mobile/src/features/publiclinks/application/online_menu_placement.dart';
import 'package:foodbase_mobile/src/features/publiclinks/data/storefront_design_repository.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/online_menu_placement_field.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/models/category.dart';
import 'package:foodbase_mobile/src/models/product.dart';

MenuProduct _p(String id) =>
    MenuProduct(id: id, name: 'Item $id', sellingPrice: 10);

// A pruned store in miniature: Mains and hampers are on the online menu,
// Liquor was taken off it.
final _sellable = MenuResponse(
  categories: [
    MenuCategory(
      id: 'mains',
      name: 'Mains',
      sortOrder: 1,
      group: 'Food',
      products: [_p('m1'), _p('m2')],
    ),
    MenuCategory(
      id: 'salads',
      name: 'Salads',
      sortOrder: 2,
      group: 'Food',
      products: [_p('s1')],
    ),
    MenuCategory(
      id: 'hampers',
      name: 'Food Hampers',
      sortOrder: 3,
      group: 'Hampers',
      products: [_p('h1')],
    ),
    MenuCategory(
      id: 'liquor',
      name: 'Liquor',
      sortOrder: 4,
      group: 'Drinks',
      products: [_p('l1')],
    ),
  ],
  uncategorized: const [],
);

const _menu = [
  CustomMainMenu(id: 'hampers', name: 'Hampers', productIds: ['h1']),
  CustomMainMenu(
    id: 'food',
    name: 'Food',
    subs: [
      CustomSubMenu(id: 'sub-mains', name: 'Mains', productIds: ['m1', 'm2']),
      // One Mains dish is also a lunch salad: Mains still holds the most.
      CustomSubMenu(id: 'sub-salads', name: 'Salads', productIds: ['s1', 'm1']),
    ],
  ),
];

class _FakeProducts implements ProductsRepository {
  final created = <Map<String, dynamic>>[];

  @override
  Future<Product> create(Map<String, dynamic> input) async {
    created.add(input);
    return Product.fromJson({...input, 'id': 'new-1'});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDesign implements StorefrontDesignRepository {
  final added = <String>[];

  @override
  Future<List<CustomMainMenu>> addMenuItem({
    required String productId,
    required String mainId,
    String? subId,
  }) async {
    added.add('$productId → $mainId/${subId ?? '-'}');
    return _menu;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Override> _storeMenu(StoreMenuSource source) => [
  storefrontDesignProvider.overrideWith(
    (ref) async =>
        StorefrontDesign(layout: StorefrontLayout.menu, menuSource: source),
  ),
  customMenuProvider.overrideWith((ref) async => _menu),
  sellableMenuProvider.overrideWith((ref) async => _sellable),
];

Future<(_FakeProducts, _FakeDesign)> _pumpProducts(
  WidgetTester tester, {
  StoreMenuSource source = StoreMenuSource.custom,
}) async {
  tester.view.physicalSize = const Size(430, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final products = _FakeProducts();
  final design = _FakeDesign();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        productsRepositoryProvider.overrideWithValue(products),
        productListProvider.overrideWith(
          (ref) async => const Paginated<Product>(
            items: [],
            pagination: Pagination(page: 1, limit: 20, total: 0, totalPages: 1),
          ),
        ),
        categoriesListProvider.overrideWith(
          (ref) async => const [
            Category(id: 'mains', name: 'Mains', sortOrder: 1, isActive: true),
            Category(id: 'liquor', name: 'Liquor', sortOrder: 4, isActive: true),
          ],
        ),
        permissionsProvider.overrideWithValue(
          const Permissions(isAdmin: true, keys: {}),
        ),
        storefrontDesignRepositoryProvider.overrideWithValue(design),
        ..._storeMenu(source),
      ],
      child: const MaterialApp(home: Scaffold(body: ProductsPage())),
    ),
  );
  await tester.pumpAndSettle();
  return (products, design);
}

Future<void> _newProduct(WidgetTester tester, {String? category}) async {
  await tester.tap(find.text('Add'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextField, 'Name *'),
    'Goat light soup',
  );
  await tester.enterText(find.widgetWithText(TextField, 'Selling price *'), '65');
  if (category != null) {
    await tester.tap(find.text('No category'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(category).last);
    await tester.pumpAndSettle();
  }
}

bool _switchOn(WidgetTester tester) => tester
    .widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Add to my online menu'),
    )
    .value;

void main() {
  group('placement', () {
    test('lists every list a product can go in, in menu order', () {
      expect(menuPlaces(_menu).map((p) => p.label), [
        'Hampers',
        'Food › Mains',
        'Food › Salads',
      ]);
    });

    test('a new product follows its category to the list holding most of it', () {
      expect(suggestMenuPlace(_menu, _sellable, 'mains')?.label, 'Food › Mains');
      // A one-category group is a main menu of its own on the online menu.
      expect(suggestMenuPlace(_menu, _sellable, 'hampers')?.label, 'Hampers');
    });

    test('a category taken off the menu, or no category, suggests nothing', () {
      expect(suggestMenuPlace(_menu, _sellable, 'liquor'), isNull);
      expect(suggestMenuPlace(_menu, _sellable, null), isNull);
    });

    test('finds every list a product already sits in', () {
      expect(placesOf(_menu, 'm1').map((p) => p.label), [
        'Food › Mains',
        'Food › Salads',
      ]);
      expect(placesOf(_menu, 'l1'), isEmpty);
    });
  });

  group('new product form', () {
    testWidgets('a category on the menu: on, at its home, and saved there', (
      tester,
    ) async {
      final (products, design) = await _pumpProducts(tester);
      await _newProduct(tester, category: 'Mains');
      expect(_switchOn(tester), isTrue);
      expect(find.text('Food › Mains'), findsOneWidget);

      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(products.created.single['categoryId'], 'mains');
      expect(design.added, ['new-1 → food/sub-mains']);
      expect(
        find.text('Added to your online menu: Food › Mains.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a category taken off the menu starts off; nothing is added', (
      tester,
    ) async {
      final (products, design) = await _pumpProducts(tester);
      await _newProduct(tester, category: 'Liquor');
      expect(_switchOn(tester), isFalse);
      expect(
        find.text("Its category isn't on your online menu, so this starts off."),
        findsOneWidget,
      );

      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(products.created, hasLength(1));
      expect(design.added, isEmpty);
    });

    testWidgets('switched on with no place: refused until one is picked', (
      tester,
    ) async {
      final (products, design) = await _pumpProducts(tester);
      await _newProduct(tester); // no category, so nothing to suggest
      expect(_switchOn(tester), isFalse);
      await tester.tap(
        find.widgetWithText(SwitchListTile, 'Add to my online menu'),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Pick where it goes on your online menu'),
        findsOneWidget,
      );
      expect(products.created, isEmpty);

      expect(find.text('Pick where it goes'), findsOneWidget);
      await tester.tap(find.byType(DropdownButtonFormField<MenuPlace>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hampers').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(products.created, hasLength(1));
      expect(design.added, ['new-1 → hampers/-']);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('gift-only products are never offered for the online menu', (
      tester,
    ) async {
      final (_, design) = await _pumpProducts(tester);
      await _newProduct(tester, category: 'Mains');
      await tester.tap(find.widgetWithText(SwitchListTile, 'Gift only'));
      await tester.pumpAndSettle();
      expect(find.text('Add to my online menu'), findsNothing);

      await tester.tap(find.text('Create product'));
      await tester.pumpAndSettle();
      expect(design.added, isEmpty);
    });

    testWidgets('a store on its POS menu is not asked (it is automatic)', (
      tester,
    ) async {
      await _pumpProducts(tester, source: StoreMenuSource.pos);
      await _newProduct(tester, category: 'Mains');
      expect(find.text('Add to my online menu'), findsNothing);
    });
  });

  group('editing a product', () {
    Future<OnlineMenuChoice> pumpField(
      WidgetTester tester,
      String productId,
    ) async {
      final choice = OnlineMenuChoice();
      await tester.pumpWidget(
        ProviderScope(
          overrides: _storeMenu(StoreMenuSource.custom),
          child: MaterialApp(
            home: Scaffold(
              body: OnlineMenuPlacementField(
                choice: choice,
                productId: productId,
                categoryId: 'mains',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('says where a product sits on the online menu', (tester) async {
      final choice = await pumpField(tester, 'm1');
      expect(
        find.text('On your online menu: Food › Mains, Food › Salads'),
        findsOneWidget,
      );
      expect(choice.place, isNull);
    });

    testWidgets('never re-adds an item the shop took off, unless asked', (
      tester,
    ) async {
      // Its category is on the menu, the item itself was taken off (think
      // House Wine by the glass): saving a price change must not bring it back.
      final choice = await pumpField(tester, 'm9');
      expect(_switchOn(tester), isFalse);
      expect(choice.place, isNull);

      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(choice.place?.label, 'Food › Mains');
    });
  });
}
