// The three storefront layouts and browse-only mode, rendered through the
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
import 'package:foodbase_mobile/src/features/storefront/presentation/menu_sections_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/menu_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/showcase_view.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_menu_stage.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_theme.dart';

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

StoreBranding _branding(StorefrontLayout layout, {bool takeOrders = true}) =>
    StoreBranding(
      name: "Kofi's Kitchen",
      currencySymbol: '₵',
      phone: '024 555 0193',
      address: 'East Legon, Accra',
      layout: layout,
      takeOrders: takeOrders,
      showcase: const StoreShowcase(headline: 'Friday grills are back'),
    );

Future<void> _pump(
  WidgetTester tester,
  StoreBranding branding, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _ignoreMissingFonts();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storeBrandingProvider.overrideWith((ref, _) async => branding),
        storeMenuProvider.overrideWith((ref, _) async => _menu),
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
  });
}
