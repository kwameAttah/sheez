import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/pos_category_cards.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/pos_page.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/product_grid.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_section.dart';
import 'package:foodbase_mobile/src/models/category.dart';
import 'package:foodbase_mobile/src/models/pos_design.dart';
import 'package:foodbase_mobile/src/models/product.dart';
import 'package:foodbase_mobile/src/models/session.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:google_fonts/google_fonts.dart';

/// POS design (Settings → POS design): the shop chooses how the till's selling
/// screen looks. Pinned here:
///   * absent / unknown values are the ORIGINAL look (no backfill needed);
///   * every combination renders at phone and desktop width with long names
///     and big prices — Flutter fails a test on any layout overflow;
///   * tiles and smaller photos really do fit more items;
///   * categories-as-cards adds one step and Back walks up one level.

const _rice = ProductCategoryRef(id: 'c1', name: 'Rice dishes', color: '#F59E0B');
const _drinks = ProductCategoryRef(id: 'c2', name: 'Drinks', color: '#3B82F6');

Product _p(String id, String name, double price, ProductCategoryRef cat) =>
    Product(
      id: id,
      name: name,
      costPrice: 0,
      sellingPrice: price,
      quantity: 5,
      minStock: 0,
      isActive: true,
      categoryId: cat.id,
      category: cat,
    );

final _products = [
  _p('p1', 'Jollof rice with grilled chicken and extra shito on the side', 12345.5, _rice),
  _p('p2', 'Waakye', 30, _rice),
  _p('p3', 'Freshly squeezed pineapple and ginger juice (large)', 25, _drinks),
  _p('p4', 'Water', 5, _drinks),
  _p('p5', 'Fried rice', 40, _rice),
  _p('p6', 'Sobolo', 10, _drinks),
];

final _categories = [
  Category.fromJson({'id': 'c1', 'name': 'Rice dishes', 'sortOrder': 0, 'color': '#F59E0B'}),
  Category.fromJson({'id': 'c2', 'name': 'Drinks', 'sortOrder': 1, 'color': '#3B82F6'}),
];

/// google_fonts reports the (deliberately) missing font files; those are not
/// what is under test. The binding installs its own handler per test, so the
/// filter goes in from inside the test.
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

Future<void> _size(WidgetTester tester, double w, double h) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(w, h);
  addTearDown(tester.view.reset);
}

Future<void> _pumpGrid(WidgetTester tester, PosDesign design, double width) async {
  _ignoreMissingFonts();
  await _size(tester, width, 900);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ProductGrid(products: _products, onTap: (_) {}, design: design),
    ),
  ));
  await tester.pump();
}

List<Override> _posOverrides(Map<String, dynamic> settings) => [
      storeSettingsProvider.overrideWith(
          (ref) async => StoreSettings.fromJson({'id': 'store', ...settings})),
      permissionsProvider
          .overrideWithValue(const Permissions(isAdmin: true, keys: {})),
      posCategoriesProvider.overrideWith((ref) async => _categories),
      posCatalogProvider.overrideWith((ref) async => _products),
      posProductsProvider.overrideWith((ref) async {
        final cat = ref.watch(posCategoryProvider);
        return [
          for (final p in _products)
            if (cat == null || p.categoryId == cat) p,
        ];
      }),
    ];

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('PosDesign', () {
    test('nothing saved, or rubbish saved, is the original look', () {
      expect(PosDesign.fromJson(const {}), const PosDesign());
      expect(PosDesign.fromJson(const {}).isDefault, isTrue);
      expect(
        PosDesign.fromJson(const {
          'posItemStyle': 'ROWS',
          'posCategoryStyle': 7,
          'posTextSize': null,
          'posImageSize': 'HUGE',
        }),
        const PosDesign(),
      );
      // The original look, spelled out: photo cards, chips, normal sizes.
      const d = PosDesign();
      expect(d.itemStyle, PosItemStyle.cards);
      expect(d.categoryStyle, PosCategoryStyle.chips);
      expect(d.textSize.scale, 1.0);
      expect(d.imageSize, PosImageSize.normal);
    });

    test('a saved design survives the round trip, in any letter case', () {
      const d = PosDesign(
        itemStyle: PosItemStyle.tiles,
        categoryStyle: PosCategoryStyle.cards,
        textSize: PosTextSize.xlarge,
        imageSize: PosImageSize.none,
      );
      expect(PosDesign.fromJson(d.toJson()), d);
      expect(PosDesign.fromJson(const {'posTextSize': ' large '}).textSize,
          PosTextSize.large);
      expect(d.isDefault, isFalse);
    });

    test('text sizes run small to extra large', () {
      final scales = [for (final s in PosTextSize.ordered) s.scale];
      expect(scales, [...scales]..sort());
      expect(scales.first < 1 && scales.last > 1, isTrue);
    });

    test('store settings carry it', () {
      final s = StoreSettings.fromJson(const {
        'id': 'store',
        'posItemStyle': 'TILES',
        'posTextSize': 'LARGE',
      });
      expect(s.posDesign.itemStyle, PosItemStyle.tiles);
      expect(s.posDesign.textSize, PosTextSize.large);
      expect(s.copyWith().posDesign, s.posDesign);
      expect(StoreSettings.fromJson(const {'id': 'store'}).posDesign.isDefault,
          isTrue);
    });
  });

  group('ProductGrid', () {
    for (final item in PosItemStyle.values) {
      for (final text in PosTextSize.values) {
        for (final image in PosImageSize.values) {
          final design =
              PosDesign(itemStyle: item, textSize: text, imageSize: image);
          testWidgets(
              '${item.wire} · text ${text.wire} · photo ${image.wire} fits at 360 and 1200',
              (tester) async {
            for (final w in [360.0, 1200.0]) {
              await _pumpGrid(tester, design, w);
              expect(find.text('Waakye'), findsOneWidget);
              expect(tester.takeException(), isNull);
            }
          });
        }
      }
    }

    testWidgets('the original look keeps the original 0.82 card', (tester) async {
      await _pumpGrid(tester, const PosDesign(), 360);
      final card = tester.getSize(find
          .ancestor(of: find.text('Waakye'), matching: find.byType(Opacity))
          .first);
      // 2 columns at 360: (360 − 32 − 12) / 2 = 158 wide.
      expect(card.width, 158);
      expect(card.height, closeTo(158 / 0.82, 0.01));
    });

    double heightOf(WidgetTester tester) => tester
        .getSize(find
            .ancestor(of: find.text('Waakye'), matching: find.byType(Opacity))
            .first)
        .height;

    testWidgets('smaller photos and tiles make each item shorter',
        (tester) async {
      await _pumpGrid(tester, const PosDesign(), 360);
      final normal = heightOf(tester);
      await _pumpGrid(
          tester, const PosDesign(imageSize: PosImageSize.small), 360);
      final small = heightOf(tester);
      await _pumpGrid(tester, const PosDesign(imageSize: PosImageSize.none), 360);
      final none = heightOf(tester);
      await _pumpGrid(
          tester, const PosDesign(itemStyle: PosItemStyle.tiles), 360);
      final tile = heightOf(tester);
      expect(small, lessThan(normal));
      expect(none, lessThan(small));
      expect(tile, lessThan(normal));
    });

    testWidgets('hidden photos show no photo stand-in at all', (tester) async {
      await _pumpGrid(tester, const PosDesign(), 360);
      expect(find.byIcon(Icons.restaurant_menu_rounded), findsWidgets);
      for (final item in PosItemStyle.values) {
        await _pumpGrid(tester,
            PosDesign(itemStyle: item, imageSize: PosImageSize.none), 360);
        expect(find.byIcon(Icons.restaurant_menu_rounded), findsNothing);
      }
    });

    testWidgets('bigger text is really bigger', (tester) async {
      double nameSize() =>
          tester.widget<Text>(find.text('Waakye')).style!.fontSize!;
      await _pumpGrid(tester, const PosDesign(), 360);
      final normal = nameSize();
      await _pumpGrid(
          tester, const PosDesign(textSize: PosTextSize.xlarge), 360);
      expect(nameSize(), greaterThan(normal));
      await _pumpGrid(tester, const PosDesign(textSize: PosTextSize.small), 360);
      expect(nameSize(), lessThan(normal));
    });

    testWidgets('a tile still adds the product to the cart', (tester) async {
      _ignoreMissingFonts();
      await _size(tester, 360, 900);
      final tapped = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProductGrid(
            products: _products,
            onTap: (p) => tapped.add(p.id),
            design: const PosDesign(itemStyle: PosItemStyle.tiles),
          ),
        ),
      ));
      await tester.tap(find.text('Waakye'));
      expect(tapped, ['p2']);
    });
  });

  group('Settings → POS design', () {
    testWidgets('every choice reports the new design; preview follows',
        (tester) async {
      _ignoreMissingFonts();
      await _size(tester, 360, 2400);
      var design = const PosDesign();
      await tester.pumpWidget(ProviderScope(
        overrides: _posOverrides(const {}),
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) => PosDesignSection(
                  value: design,
                  onChanged: (d) => setState(() => design = d),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Nothing to undo on the original look.
      expect(find.text('Back to the original look'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Tiles'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Extra large'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Hidden'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Cards').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        design,
        const PosDesign(
          itemStyle: PosItemStyle.tiles,
          categoryStyle: PosCategoryStyle.cards,
          textSize: PosTextSize.xlarge,
          imageSize: PosImageSize.none,
        ),
      );
      // The preview is drawn by the till's own widgets, in the chosen design.
      expect(find.text('1. The cashier picks a category'), findsOneWidget);
      expect(
          tester.widget<ProductGrid>(find.byType(ProductGrid)).design, design);

      await tester.tap(find.text('Back to the original look'));
      await tester.pumpAndSettle();
      expect(design, const PosDesign());
    });
  });

  group('the till', () {
    Future<void> pumpTill(WidgetTester tester, Map<String, dynamic> settings) async {
      _ignoreMissingFonts();
      // Under 900 wide, so the phone layout (catalog + cart bar), but wide
      // enough that the session header fits in the test's square-glyph font.
      await _size(tester, 800, 900);
      final session = POSSession.fromJson(const {
        'id': 's1',
        'sessionNumber': '20261113-001',
        'status': 'OPEN',
        'openedAt': '2026-11-13T08:00:00Z',
        'openingCash': 0,
        'openedById': 'u1',
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          ..._posOverrides(settings),
          currentSessionProvider.overrideWith((ref) async => session),
        ],
        child: const MaterialApp(home: Scaffold(body: PosPage())),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('untouched store: chips over the products, as always',
        (tester) async {
      await pumpTill(tester, const {});
      expect(find.widgetWithText(ChoiceChip, 'All'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Drinks'), findsOneWidget);
      expect(find.byType(PosCategoryCards), findsNothing);
      expect(find.text('Waakye'), findsOneWidget);
    });

    testWidgets('categories as cards: pick one, see its items, Back goes up',
        (tester) async {
      await pumpTill(tester, const {'posCategoryStyle': 'CARDS'});
      // Step one: the cards, no chips and no products yet.
      expect(find.byType(PosCategoryCards), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('Waakye'), findsNothing);
      expect(find.text('All items'), findsOneWidget);

      await tester.tap(find.text('Drinks'));
      await tester.pumpAndSettle();
      expect(find.byType(PosCategoryCards), findsNothing);
      expect(find.text('Sobolo'), findsOneWidget);
      expect(find.text('Waakye'), findsNothing);

      // Back names where it goes, and goes there.
      await tester.tap(find.text('Categories'));
      await tester.pumpAndSettle();
      expect(find.byType(PosCategoryCards), findsOneWidget);

      // "All items" is the All chip's twin.
      await tester.tap(find.text('All items'));
      await tester.pumpAndSettle();
      expect(find.text('Sobolo'), findsOneWidget);
      expect(find.text('Waakye'), findsOneWidget);
      await tester.tap(find.text('Categories'));
      await tester.pumpAndSettle();
      expect(find.byType(PosCategoryCards), findsOneWidget);
    });

    testWidgets('searching skips the cards and looks everywhere',
        (tester) async {
      await pumpTill(tester, const {'posCategoryStyle': 'CARDS'});
      await tester.enterText(find.byType(TextField), 'wa');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(PosCategoryCards), findsNothing);
      expect(find.byType(ProductGrid), findsOneWidget);
    });

    testWidgets('the saved item style, text and photo size reach the grid',
        (tester) async {
      await pumpTill(tester, const {
        'posItemStyle': 'TILES',
        'posTextSize': 'LARGE',
        'posImageSize': 'SMALL',
      });
      expect(
        tester.widget<ProductGrid>(find.byType(ProductGrid)).design,
        const PosDesign(
          itemStyle: PosItemStyle.tiles,
          textSize: PosTextSize.large,
          imageSize: PosImageSize.small,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
