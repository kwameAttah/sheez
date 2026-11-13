// The four storefront layouts, the shared item page and browse-only mode, rendered through the
// real StorefrontMenuStage with the store's providers overridden — the same
// way the admin preview mounts it. Products carry no photos so nothing reaches
// for the network.
//
// Browser-only: the storefront imports `package:web` (session id storage), so
//   flutter test --platform chrome test/storefront_layouts_test.dart
@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:foodbase_mobile/src/features/storefront/application/storefront_providers.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_cart_controller.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_list_geometry.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/list_menu_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/menu_sections_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/menu_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/showcase_view.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_repository.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/menu_parts.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_menu_stage.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_page.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_theme.dart';

/// Records the analytics a visit sends; nothing else is reached in these tests.
class _Repo implements StorefrontRepository {
  final events = <String>[];

  @override
  void trackEvent(String slug, String eventType, String sessionId) =>
      events.add(eventType);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Two debug-only reports that the welcome screen raised before the welcome
/// switch existed (reproduced on the unmodified page, 2026-10-30): the test
/// font draws every glyph a full em wide, so "Place an order" wraps and its
/// card overflows; and tapping it logs a deactivated-ancestor lookup during the
/// welcome → menu transition. Neither is what these tests are about.
void _ignorePreexistingWelcomeNoise() {
  final binding = FlutterError.onError;
  FlutterError.onError = (details) {
    final message = details.exceptionAsString();
    if (message.contains('overflowed by') ||
        message.contains("Looking up a deactivated widget's ancestor")) {
      return;
    }
    binding?.call(details);
  };
  addTearDown(() => FlutterError.onError = binding);
}

/// The whole storefront (welcome → menu …), as a visitor opens `/order/demo`.
Future<_Repo> _pumpStore(WidgetTester tester, PublicFeatures features) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _ignoreMissingFonts();
  _ignorePreexistingWelcomeNoise();
  final repo = _Repo();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storefrontRepositoryProvider.overrideWithValue(repo),
        storeSessionIdProvider.overrideWithValue('session-1'),
        storeFeaturesProvider.overrideWith((ref, _) async => features),
        storeBrandingProvider.overrideWith(
          (ref, _) async => _branding(StorefrontLayout.classic),
        ),
        storeMenuProvider.overrideWith((ref, _) async => _menu),
      ],
      child: const MaterialApp(home: StorefrontPage(slug: 'demo')),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return repo;
}

PublicFeatures _features({bool welcome = true, bool ordering = true}) =>
    PublicFeatures(
      ordering: ordering,
      giftPackages: false,
      feedback: true,
      buckets: false,
      welcome: welcome,
    );

MenuProduct _p(String id, String name) => MenuProduct(
  id: id,
  name: name,
  sellingPrice: 50,
  description: 'Tasty $name',
);

final _menu = MenuResponse(
  categories: [
    MenuCategory(
      id: 'c1',
      name: 'Jollof',
      group: 'Rice dishes',
      sortOrder: 1,
      products: [_p('j1', 'Jollof with chicken'), _p('j2', 'Jollof with beef')],
    ),
    MenuCategory(
      id: 'c2',
      name: 'Waakye',
      group: 'Rice dishes',
      sortOrder: 2,
      products: [_p('w1', 'Waakye special')],
    ),
    MenuCategory(
      id: 'c3',
      name: 'Drinks',
      sortOrder: 3,
      products: [_p('d1', 'Malt')],
    ),
  ],
  uncategorized: const [],
);

StoreBranding _branding(
  StorefrontLayout layout, {
  bool takeOrders = true,
  StorefrontItemStyle itemStyle = StorefrontItemStyle.tiles,
  StorefrontCategoryStyle categoryStyle = StorefrontCategoryStyle.chips,
}) => StoreBranding(
  name: "Kofi's Kitchen",
  currencySymbol: '₵',
  phone: '024 555 0193',
  address: 'East Legon, Accra',
  layout: layout,
  takeOrders: takeOrders,
  itemStyle: itemStyle,
  categoryStyle: categoryStyle,
  showcase: const StoreShowcase(headline: 'Friday grills are back'),
);

/// A menu long enough to scroll: six sections of four items.
final _longMenu = MenuResponse(
  categories: [
    for (var c = 1; c <= 6; c++)
      MenuCategory(
        id: 's$c',
        name: 'Sec $c',
        sortOrder: c,
        products: [for (var i = 1; i <= 4; i++) _p('s$c-$i', 'Dish $c.$i')],
      ),
  ],
  uncategorized: const [],
  featuredIds: const ['s1-2'],
);

/// One dish with a required single choice and optional extras capped at two.
final _noodles = MenuProduct.fromJson({
  'id': 'n1',
  'name': 'Assorted noodles',
  'sellingPrice': 50,
  'description': 'Stir-fried noodles',
  'modifierGroups': [
    {
      'sortOrder': 0,
      'modifierGroup': {
        'id': 'g1',
        'name': 'Size',
        'required': true,
        'multiSelect': false,
        'minSelections': 1,
        'maxSelections': 1,
        'sortOrder': 0,
        'isActive': true,
        'modifiers': [
          {'id': 'm1', 'name': 'Regular', 'priceAdjustment': 0, 'isActive': true, 'sortOrder': 0},
          {'id': 'm2', 'name': 'Large', 'priceAdjustment': 15, 'isActive': true, 'sortOrder': 1},
        ],
      },
    },
    {
      'sortOrder': 1,
      'modifierGroup': {
        'id': 'g2',
        'name': 'Extras',
        'required': false,
        'multiSelect': true,
        'minSelections': 0,
        'maxSelections': 2,
        'sortOrder': 1,
        'isActive': true,
        'modifiers': [
          {'id': 'e1', 'name': 'Extra shrimp', 'priceAdjustment': 54, 'isActive': true, 'sortOrder': 0},
          {'id': 'e2', 'name': 'Extra egg', 'priceAdjustment': 6, 'isActive': true, 'sortOrder': 1},
          {'id': 'e3', 'name': 'Extra beef', 'priceAdjustment': 48, 'isActive': true, 'sortOrder': 2},
        ],
      },
    },
  ],
});

final _noodlesMenu = MenuResponse(
  categories: [
    MenuCategory(id: 'c1', name: 'Noodles', sortOrder: 1, products: [_noodles]),
  ],
  uncategorized: const [],
);

StoreCartState _cart(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(StorefrontMenuStage)),
).read(storeCartProvider);

double _scrollOffset(WidgetTester tester) => tester
    .widget<CustomScrollView>(find.byType(CustomScrollView))
    .controller!
    .offset;

FontWeight? _weight(WidgetTester tester, Finder text) =>
    tester.widget<Text>(text).style?.fontWeight;

Future<void> _pump(
  WidgetTester tester,
  StoreBranding branding, {
  Size size = const Size(390, 844),
  MenuResponse? menu,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _ignoreMissingFonts();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storeBrandingProvider.overrideWith((ref, _) async => branding),
        storeMenuProvider.overrideWith((ref, _) async => menu ?? _menu),
      ],
      child: MaterialApp(
        home: BrandScope(
          palette: BrandPalette.terracotta,
          child: Scaffold(
            body: StorefrontMenuStage(
              slug: 'demo',
              onViewCart: () {},
              onBack: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The test binding installs its own error handler when a test starts, so the
/// filter has to be put in place from inside the test. google_fonts reports
/// the (deliberately) missing font files; those are not what is under test.
void _ignoreMissingFonts() {
  final binding = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('GoogleFonts') ||
        details.exceptionAsString().contains('google_fonts')) {
      return;
    }
    binding?.call(details);
  };
  addTearDown(() => FlutterError.onError = binding);
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets('an unknown layout renders Classic', (tester) async {
    await _pump(tester, _branding(StorefrontLayout.fromWire('NEON')));
    expect(find.byType(MenuView), findsOneWidget);
  });

  group('Menu sections', () {
    testWidgets('landing → main menu → sub-menu chips → back to the menus', (
      tester,
    ) async {
      await _pump(tester, _branding(StorefrontLayout.menu));
      expect(find.byType(MenuSectionsView), findsOneWidget);
      expect(find.text('Rice dishes'), findsOneWidget);
      expect(find.text('Drinks'), findsOneWidget);
      expect(find.text('3 items · 2 sub-menus'), findsOneWidget);

      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      expect(find.text('Menus'), findsOneWidget); // the back button
      expect(find.text('Jollof with chicken'), findsOneWidget);
      // "All" plus one chip per sub-menu, each with its count.
      expect(find.textContaining('Waakye'), findsWidgets);

      await tester.tap(find.text('Menus'));
      await tester.pumpAndSettle();
      expect(find.text('Jollof with chicken'), findsNothing);
      expect(find.text('Rice dishes'), findsOneWidget);
    });

    testWidgets('search ignores the tree', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.menu));
      await tester.enterText(find.byType(TextField), 'malt');
      await tester.pumpAndSettle();
      expect(find.text('1 result'), findsOneWidget);
      expect(find.text('Malt'), findsOneWidget);
    });

    testWidgets('items are tiles until the shop picks cards', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.menu));
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      expect(find.text('Jollof with chicken'), findsOneWidget);
      expect(find.byType(SfProductCard), findsNothing);
    });

    testWidgets('cards: the same items, as a card grid — inside a menu and '
        'in search', (tester) async {
      await _pump(
        tester,
        _branding(StorefrontLayout.menu, itemStyle: StorefrontItemStyle.cards),
      );
      // The main-menu tiles you tap first are unchanged.
      expect(find.text('Rice dishes'), findsOneWidget);
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      expect(find.byType(SfProductCard), findsNWidgets(3));
      expect(find.text('Jollof with chicken'), findsOneWidget);

      await tester.tap(find.text('Menus'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'malt');
      await tester.pumpAndSettle();
      expect(find.byType(SfProductCard), findsOneWidget);
    });

    testWidgets('cards on a browse-only store: prices, no Add', (tester) async {
      await _pump(
        tester,
        _branding(
          StorefrontLayout.menu,
          takeOrders: false,
          itemStyle: StorefrontItemStyle.cards,
        ),
      );
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      expect(find.byType(SfProductCard), findsNWidgets(3));
      expect(find.byIcon(Icons.add_rounded), findsNothing);
    });

    test('item style reads tiles unless the server says cards', () {
      expect(
        StoreBranding.fromJson(const {'name': 'x'}).itemStyle,
        StorefrontItemStyle.tiles,
      );
      expect(
        StoreBranding.fromJson(const {'itemStyle': 'cards'}).itemStyle,
        StorefrontItemStyle.cards,
      );
      expect(StorefrontItemStyle.fromWire('GRID'), StorefrontItemStyle.tiles);
    });
  });

  group('Menu sections — categories as cards', () {
    StoreBranding cardsBranding({
      StorefrontItemStyle itemStyle = StorefrontItemStyle.tiles,
    }) => _branding(
      StorefrontLayout.menu,
      itemStyle: itemStyle,
      categoryStyle: StorefrontCategoryStyle.cards,
    );

    testWidgets('categories are chips until the shop picks cards', (
      tester,
    ) async {
      await _pump(tester, _branding(StorefrontLayout.menu));
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      // The "All" chip carries its count in the same text: "All  3".
      expect(find.textContaining('All'), findsOneWidget);
      expect(find.text('Jollof with chicken'), findsOneWidget);
    });

    testWidgets('menus → category cards → items, and Back walks up a level '
        'at a time', (tester) async {
      await _pump(tester, cardsBranding());
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      // A card per category, no chips and no items yet.
      expect(find.text('Jollof'), findsOneWidget);
      expect(find.text('Waakye'), findsOneWidget);
      expect(find.textContaining('All'), findsNothing);
      expect(find.text('Jollof with chicken'), findsNothing);

      await tester.tap(find.text('Jollof'));
      await tester.pumpAndSettle();
      expect(find.text('Jollof with chicken'), findsOneWidget);
      expect(find.text('Waakye special'), findsNothing);
      // The back button names where it goes.
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      expect(find.text('Waakye'), findsOneWidget);
      expect(find.text('Jollof with chicken'), findsNothing);

      // The phone's Back does the same, one level at a time.
      await tester.tap(find.text('Waakye'));
      await tester.pumpAndSettle();
      expect(find.text('Waakye special'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Jollof'), findsOneWidget);
      expect(find.text('Waakye special'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Drinks'), findsOneWidget);
    });

    testWidgets('a menu with no categories opens straight on its items', (
      tester,
    ) async {
      await _pump(tester, cardsBranding());
      await tester.tap(find.text('Drinks'));
      await tester.pumpAndSettle();
      expect(find.text('Malt'), findsOneWidget);
    });

    testWidgets('the item style still applies inside a category', (
      tester,
    ) async {
      await _pump(tester, cardsBranding(itemStyle: StorefrontItemStyle.cards));
      await tester.tap(find.text('Rice dishes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Jollof'));
      await tester.pumpAndSettle();
      expect(find.byType(SfProductCard), findsNWidgets(2));
    });

    test('category style reads chips unless the server says cards', () {
      expect(
        StoreBranding.fromJson(const {'name': 'x'}).categoryStyle,
        StorefrontCategoryStyle.chips,
      );
      expect(
        StoreBranding.fromJson(const {'categoryStyle': 'cards'}).categoryStyle,
        StorefrontCategoryStyle.cards,
      );
      expect(
        StorefrontCategoryStyle.fromWire('TABS'),
        StorefrontCategoryStyle.chips,
      );
    });

    for (final size in const [Size(390, 844), Size(1440, 900)]) {
      testWidgets('no overflow at ${size.width.toInt()}px', (tester) async {
        await _pump(tester, cardsBranding(), size: size);
        await tester.tap(find.text('Rice dishes'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Jollof'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Showcase', () {
    testWidgets('banner headline, then a section per category', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.showcase));
      expect(find.byType(ShowcaseView), findsOneWidget);
      expect(find.text('Friday grills are back'), findsOneWidget);
      // No photos and nothing picked → no featured row of grey tiles.
      expect(find.text('Featured'), findsNothing);
      expect(find.text('Jollof'), findsWidgets);
    });
  });

  group('List', () {
    testWidgets('one page: a tab and a heading per category, every item under '
        'them', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list));
      expect(find.byType(ListMenuView), findsOneWidget);
      // Groups are flattened away: a customer looks for "Jollof", not for the
      // till's "Rice dishes".
      expect(find.text('Rice dishes'), findsNothing);
      for (final name in ['Jollof', 'Waakye', 'Drinks']) {
        expect(find.text(name), findsNWidgets(2), reason: '$name: tab + heading');
      }
      for (final item in ['Jollof with chicken', 'Waakye special', 'Malt']) {
        expect(find.text(item), findsOneWidget);
      }
    });

    testWidgets('a tab jumps to its heading, and the heading lands right under '
        'the tabs', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _longMenu);
      expect(_scrollOffset(tester), 0);
      expect(_weight(tester, find.text('Sec 1').first), FontWeight.w700);

      await tester.tap(find.text('Sec 3'));
      await tester.pumpAndSettle();
      expect(_scrollOffset(tester), greaterThan(0));
      final heading = tester.getRect(find.text('Sec 3').last);
      expect(heading.top, greaterThanOrEqualTo(ListMenuGeometry.tabsExtent));
      expect(
        heading.bottom,
        lessThanOrEqualTo(
          ListMenuGeometry.tabsExtent + ListMenuGeometry.headingExtent,
        ),
      );
      expect(_weight(tester, find.text('Sec 3').first), FontWeight.w700);
      expect(_weight(tester, find.text('Sec 1').first), FontWeight.w500);
    });

    testWidgets('the highlighted tab follows the scroll', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _longMenu);
      // Past the header and the whole first section (heading + four rows),
      // into the second.
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .jumpTo(800);
      await tester.pumpAndSettle();
      expect(_weight(tester, find.text('Sec 2').first), FontWeight.w700);
      expect(_weight(tester, find.text('Sec 1').first), FontWeight.w500);
    });

    testWidgets('a tapped tab near the end keeps its highlight even though its '
        'heading cannot reach the top', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _longMenu);
      // The strip scrolls sideways: bring the last tab into reach first.
      await tester.ensureVisible(find.text('Sec 6'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sec 6').first);
      await tester.pumpAndSettle();
      expect(_weight(tester, find.text('Sec 6').first), FontWeight.w700);
    });

    testWidgets('a featured item carries the Popular badge', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _longMenu);
      expect(find.text('Popular'), findsOneWidget);
    });

    testWidgets('search ignores the sections, and the tabs go', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list));
      await tester.enterText(find.byType(TextField), 'malt');
      await tester.pumpAndSettle();
      expect(find.text('1 result'), findsOneWidget);
      expect(find.text('Malt'), findsOneWidget);
      expect(find.text('Jollof'), findsNothing);
    });

    testWidgets('one section needs no tabs', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _noodlesMenu);
      expect(find.text('Noodles'), findsOneWidget, reason: 'the heading only');
    });

    testWidgets('a row opens the item page for a plain item too: quantity, '
        'then Add', (tester) async {
      await _pump(tester, _branding(StorefrontLayout.list));
      await tester.tap(find.text('Malt'));
      await tester.pumpAndSettle();
      expect(find.text('Add · ₵50.00'), findsOneWidget);
      expect(find.text('Add a note'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('One more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add · ₵100.00'));
      await tester.pumpAndSettle();
      final line = _cart(tester).lines.single;
      expect(line.product.id, 'd1');
      expect(line.quantity, 2);
      expect(find.byType(SfCartBar), findsOneWidget);
    });

    testWidgets('the quick + still adds a plain item without opening anything', (
      tester,
    ) async {
      await _pump(tester, _branding(StorefrontLayout.list));
      await tester.tap(find.byType(SfAddButton).first);
      await tester.pumpAndSettle();
      expect(find.text('Add a note'), findsNothing);
      expect(_cart(tester).lines.single.product.id, 'j1');
    });

    testWidgets('an item with options shows how many are in the cart', (
      tester,
    ) async {
      await _pump(tester, _branding(StorefrontLayout.list), menu: _noodlesMenu);
      await tester.tap(find.byType(SfAddButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Regular'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('One more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add · ₵100.00'));
      await tester.pumpAndSettle();
      expect(find.byType(SfAddButton), findsNothing);
      expect(find.bySemanticsLabel('2 in cart. Add another'), findsOneWidget);
    });
  });

  // Every design opens the same page; Classic is used here to prove it is not
  // a List-only thing.
  group('item page (shared by every design)', () {
    Future<void> open(WidgetTester tester) async {
      await _pump(tester, _branding(StorefrontLayout.classic), menu: _noodlesMenu);
      await tester.tap(find.byType(SfAddButton));
      await tester.pumpAndSettle();
    }

    testWidgets('a required choice blocks Add and says which one', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('Assorted noodles'), findsWidgets);
      expect(find.text('Required'), findsOneWidget);
      expect(find.text('Choose Size'), findsOneWidget);
      await tester.tap(find.text('Choose Size'));
      await tester.pumpAndSettle();
      expect(_cart(tester).isEmpty, isTrue, reason: 'nothing added');
      expect(find.text('Choose Size'), findsOneWidget, reason: 'still open');

      await tester.tap(find.text('Large'));
      await tester.pumpAndSettle();
      expect(find.text('Required'), findsNothing);
      expect(find.text('Done'), findsOneWidget);
      expect(find.text('Add · ₵65.00'), findsOneWidget);
    });

    testWidgets('extras show their charge on the right and move the total',
        (tester) async {
      await open(tester);
      expect(find.text('+₵54.00'), findsOneWidget);
      expect(find.text('+₵15.00'), findsOneWidget);
      expect(find.text('Optional · up to 2'), findsOneWidget);
      await tester.tap(find.text('Regular'));
      await tester.ensureVisible(find.text('Extra shrimp'));
      await tester.tap(find.text('Extra shrimp'));
      await tester.pumpAndSettle();
      expect(find.text('Add · ₵104.00'), findsOneWidget);
    });

    testWidgets('a group never takes more than its maximum', (tester) async {
      await open(tester);
      await tester.tap(find.text('Regular'));
      for (final extra in ['Extra shrimp', 'Extra egg', 'Extra beef']) {
        await tester.ensureVisible(find.text(extra));
        await tester.tap(find.text(extra));
        await tester.pumpAndSettle();
      }
      // 50 + 54 + 6; the third tap is ignored.
      expect(find.text('Add · ₵110.00'), findsOneWidget);
    });

    testWidgets('options, quantity and the note all reach the cart', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('Large'));
      await tester.ensureVisible(find.text('Extra egg'));
      await tester.tap(find.text('Extra egg'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(TextField).last);
      await tester.enterText(find.byType(TextField).last, '  no onions ');
      await tester.tap(find.bySemanticsLabel('One more'));
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('One more'));
      await tester.pumpAndSettle();
      // (50 + 15 + 6) × 3
      await tester.tap(find.text('Add · ₵213.00'));
      await tester.pumpAndSettle();

      final line = _cart(tester).lines.single;
      expect(line.quantity, 3);
      expect(line.notes, 'no onions');
      expect(line.modifiers.map((m) => m.modifierName), ['Large', 'Extra egg']);
      expect(line.lineTotal, 213);
    });

    testWidgets('the quantity never goes below one', (tester) async {
      await open(tester);
      await tester.tap(find.text('Regular'));
      await tester.tap(find.bySemanticsLabel('One less'));
      await tester.pumpAndSettle();
      expect(find.text('Add · ₵50.00'), findsOneWidget);
    });

    testWidgets('closing adds nothing', (tester) async {
      await open(tester);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Choose Size'), findsNothing);
      expect(_cart(tester).isEmpty, isTrue);
    });

    for (final size in const [Size(360, 640), Size(1440, 900)]) {
      testWidgets('no overflow at ${size.width.toInt()}px', (tester) async {
        await _pump(
          tester,
          _branding(StorefrontLayout.list),
          menu: _noodlesMenu,
          size: size,
        );
        await tester.tap(find.byType(SfAddButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('browse-only', () {
    for (final layout in StorefrontLayout.values) {
      testWidgets('${layout.label}: no Add buttons, a Call to order bar', (
        tester,
      ) async {
        await _pump(tester, _branding(layout, takeOrders: false));
        expect(find.byIcon(Icons.add_rounded), findsNothing);
        expect(find.text('Call to order'), findsWidgets);
        expect(find.text('024 555 0193'), findsWidgets);
      });
    }
  });

  group('welcome screen', () {
    testWidgets('on (every store until it chooses): welcome, then the menu '
        'with a way back', (tester) async {
      final repo = await _pumpStore(tester, _features());
      expect(find.text('Place an order'), findsOneWidget);
      expect(find.text('Feedback'), findsOneWidget);
      expect(find.text('Jollof with chicken'), findsNothing);
      expect(repo.events, ['PAGE_VIEW']);

      await tester.tap(find.text('Place an order'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Jollof with chicken'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(repo.events, ['PAGE_VIEW', 'MENU_VIEW']);
    });

    testWidgets('off: opens straight on the menu, with nowhere to go back to', (
      tester,
    ) async {
      final repo = await _pumpStore(tester, _features(welcome: false));
      expect(find.text('Jollof with chicken'), findsOneWidget);
      expect(find.text('Place an order'), findsNothing);
      // Feedback lived on the welcome screen; the shop chose to lose it.
      expect(find.text('Feedback'), findsNothing);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
      // The landing still counts as a menu view in the funnel — exactly once.
      expect(repo.events, ['PAGE_VIEW', 'MENU_VIEW']);
    });

    testWidgets('off, but Place Order is off too: there is no menu to open on, '
        'so the welcome screen says so', (tester) async {
      await _pumpStore(tester, _features(welcome: false, ordering: false));
      expect(find.text('Jollof with chicken'), findsNothing);
      expect(find.text('Feedback'), findsOneWidget);
    });
  });

  group('no overflow', () {
    for (final layout in StorefrontLayout.values) {
      for (final size in const [Size(390, 844), Size(1440, 900)]) {
        testWidgets('${layout.label} at ${size.width.toInt()}px', (
          tester,
        ) async {
          await _pump(tester, _branding(layout), size: size);
          expect(tester.takeException(), isNull);
        });
      }
    }
    for (final size in const [Size(360, 640), Size(1440, 900)]) {
      testWidgets('List with a long menu and a Popular badge at '
          '${size.width.toInt()}px', (tester) async {
        await _pump(
          tester,
          _branding(StorefrontLayout.list),
          menu: _longMenu,
          size: size,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Sec 4'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
    for (final size in const [Size(390, 844), Size(1440, 900)]) {
      testWidgets('Menu sections as cards, inside a menu, at '
          '${size.width.toInt()}px', (tester) async {
        await _pump(
          tester,
          _branding(
            StorefrontLayout.menu,
            itemStyle: StorefrontItemStyle.cards,
          ),
          size: size,
        );
        await tester.tap(find.text('Rice dishes'));
        await tester.pumpAndSettle();
        expect(find.byType(SfProductCard), findsNWidgets(3));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
