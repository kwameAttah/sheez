// Admin side of switchable storefront layouts: the design picker and the
// custom menu builder, against a fake repository that records what is saved.
//
// Browser-only (the editors reach the storefront, which imports `package:web`):
//   flutter test --platform chrome test/storefront_design_admin_test.dart
@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:foodbase_mobile/src/features/publiclinks/data/storefront_design_repository.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/custom_menu_page.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/storefront_design_card.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';

class _FakeRepo implements StorefrontDesignRepository {
  final updates = <Map<String, dynamic>>[];
  List<CustomMainMenu>? savedMenu;

  @override
  Future<StorefrontDesign> get() async => const StorefrontDesign();

  @override
  Future<StorefrontDesign> update(Map<String, dynamic> patch) async {
    updates.add(patch);
    return const StorefrontDesign();
  }

  @override
  Future<List<CustomMainMenu>> getMenu() async => const [];

  @override
  Future<List<CustomMainMenu>> saveMenu(List<CustomMainMenu> mains) async =>
      savedMenu = mains;

  @override
  Future<List<CustomMainMenu>> addMenuItem({
    required String productId,
    required String mainId,
    String? subId,
  }) async => savedMenu ?? const [];
}

MenuProduct _p(String id) =>
    MenuProduct(id: id, name: 'Item $id', sellingPrice: 10);

final _menu = MenuResponse(
  categories: [
    MenuCategory(
      id: 'c1',
      name: 'Jollof',
      group: 'Rice dishes',
      sortOrder: 1,
      products: [_p('1'), _p('2')],
    ),
    MenuCategory(
      id: 'c2',
      name: 'Waakye',
      group: 'Rice dishes',
      sortOrder: 2,
      products: [_p('3')],
    ),
    MenuCategory(id: 'c3', name: 'Drinks', sortOrder: 3, products: [_p('4')]),
  ],
  uncategorized: const [],
);

Future<_FakeRepo> _pump(WidgetTester tester, Widget child) async {
  // Tall enough to hold the whole card with a design's extra options open, so
  // a tap never lands below the screen (the real page scrolls).
  tester.view.physicalSize = const Size(430, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _ignoreMissingFonts();
  final repo = _FakeRepo();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storefrontDesignRepositoryProvider.overrideWithValue(repo),
        storefrontDesignProvider.overrideWith(
          (ref) async => const StorefrontDesign(),
        ),
        customMenuProvider.overrideWith(
          (ref) async => const <CustomMainMenu>[],
        ),
        sellableMenuProvider.overrideWith((ref) async => _menu),
        sellableBrandingProvider.overrideWith(
          (ref) async => const StoreBranding(name: 'Shop', currencySymbol: '₵'),
        ),
        storeSettingsProvider.overrideWith(
          (ref) async =>
              StoreSettings.fromJson({'id': 'store', 'name': 'Shop'}),
        ),
        permissionsProvider.overrideWithValue(
          const Permissions(isAdmin: true, keys: {}),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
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

  testWidgets(
    'design picker: Classic is the default; Menu sections + Custom saves both',
    (tester) async {
      final repo = await _pump(tester, const StorefrontDesignCard());
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Where the menu comes from'), findsNothing);

      await tester.tap(find.text('Menu sections'));
      await tester.pumpAndSettle();
      expect(find.text('Where the menu comes from'), findsOneWidget);
      await tester.tap(find.text('Custom menu'));
      await tester.pumpAndSettle();
      expect(find.text('Edit custom menu'), findsOneWidget);

      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(repo.updates.single, {
        'layout': 'MENU',
        'takeOrders': true,
        'menuSource': 'CUSTOM',
        'itemStyle': 'TILES', // untouched: still the rows every store had
        'categoryStyle': 'CHIPS', // untouched: still the chip row
      });
      await tester.pump(
        const Duration(seconds: 5),
      ); // let the "saved" snackbar go
    },
  );

  testWidgets('design picker: List picks where its menu comes from, and '
      'nothing else of Menu sections', (tester) async {
    final repo = await _pump(tester, const StorefrontDesignCard());
    await tester.tap(find.text('List'));
    await tester.pumpAndSettle();
    expect(find.text('Where the menu comes from'), findsOneWidget);
    expect(find.text('Show categories as'), findsNothing);
    expect(find.text('Show items as'), findsNothing);
    expect(find.textContaining('"Popular" badge'), findsOneWidget);

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(repo.updates.single['layout'], 'LIST');
    expect(repo.updates.single['menuSource'], 'POS');
    await tester.pump(const Duration(seconds: 5)); // let the snackbar go
  });

  testWidgets('design picker: Menu sections can show items as cards', (
    tester,
  ) async {
    final repo = await _pump(tester, const StorefrontDesignCard());
    // Only Menu sections lists items as rows, so only it offers the choice.
    expect(find.text('Show items as'), findsNothing);

    await tester.tap(find.text('Menu sections'));
    await tester.pumpAndSettle();
    expect(find.text('Show items as'), findsOneWidget);
    expect(find.textContaining('A row per item'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<StorefrontItemStyle>),
        matching: find.text('Cards'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('A grid of cards'), findsOneWidget);

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(repo.updates.single['layout'], 'MENU');
    expect(repo.updates.single['itemStyle'], 'CARDS');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('design picker: Menu sections can show categories as cards', (
    tester,
  ) async {
    final repo = await _pump(tester, const StorefrontDesignCard());
    expect(find.text('Show categories as'), findsNothing);

    await tester.tap(find.text('Menu sections'));
    await tester.pumpAndSettle();
    expect(find.text('Show categories as'), findsOneWidget);
    expect(find.textContaining('a row of category chips'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<StorefrontCategoryStyle>),
        matching: find.text('Cards'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('a card per category first'), findsOneWidget);

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(repo.updates.single['categoryStyle'], 'CARDS');
    expect(repo.updates.single['itemStyle'], 'TILES');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('design picker: browse-only explains itself and saves', (
    tester,
  ) async {
    final repo = await _pump(tester, const StorefrontDesignCard());
    expect(find.text('Customers add to a cart and check out.'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(
      find.text('Menu only. Customers browse and call you to order.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(repo.updates.single['takeOrders'], false);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
    'custom menu: "Copy my POS menu" seeds the tree and Save writes it',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1400);
      final repo = await _pump(
        tester,
        const SizedBox(height: 1400, child: CustomMenuPage()),
      );
      expect(find.text('No menu yet'), findsOneWidget);

      await tester.tap(find.text('Copy my POS menu'));
      await tester.pumpAndSettle();
      expect(find.text('Rice dishes'), findsOneWidget);
      expect(find.text('Jollof'), findsOneWidget);

      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      final saved = repo.savedMenu!;
      expect(saved.map((m) => m.name), ['Rice dishes', 'Drinks']);
      expect(saved.first.subs.map((s) => s.name), ['Jollof', 'Waakye']);
      expect(saved.first.subs.first.productIds, ['1', '2']);
      expect(saved.last.productIds, ['4']);
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'custom menu: Arrange orders main menus, sub-menus and items; Save writes it',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1400);
      final repo = await _pump(
        tester,
        const SizedBox(height: 1400, child: CustomMenuPage()),
      );
      await tester.tap(find.text('Copy my POS menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5)); // let the snackbar go
      await tester.pumpAndSettle();

      // Send the last row of the open sheet to the top, then confirm or close.
      Future<void> lastToTop(String open, {bool done = true}) async {
        await tester.tap(find.text(open));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Move to top').last);
        await tester.pumpAndSettle();
        await tester.tap(done ? find.text('Done') : find.byTooltip('Close'));
        await tester.pumpAndSettle();
      }

      // Closing without Done changes nothing: still saved.
      await lastToTop('Arrange main menus', done: false);
      expect(find.text('Save changes'), findsNothing);
      expect(find.text('Saved'), findsOneWidget);

      await lastToTop('Arrange main menus'); // Drinks first
      await lastToTop('Arrange sub-menus'); // Waakye before Jollof
      await lastToTop('Arrange items'); // Jollof's Item 2 first

      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      final saved = repo.savedMenu!;
      expect(saved.map((m) => m.name), ['Drinks', 'Rice dishes']);
      expect(saved.last.subs.map((s) => s.name), ['Waakye', 'Jollof']);
      expect(saved.last.subs.last.productIds, ['2', '1']);
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
