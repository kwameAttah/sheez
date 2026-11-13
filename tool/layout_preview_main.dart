// Local-only harness (not shipped): renders the storefront layouts with sample
// data so they can be screenshotted without a backend.
//   flutter build web -t tool/layout_preview_main.dart
// Query: ?layout=classic|menu|showcase|list&browse=1&color=%232E6B4F&source=custom
//        &items=cards (Menu sections: items as a card grid instead of rows)
//        &admin=products&source=custom (product form's "Add to my online menu")
//        &cats=cards  (Menu sections: categories as cards before their items)
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:foodbase_mobile/src/features/storefront/application/storefront_providers.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_menu_stage.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_theme.dart';
import 'package:foodbase_mobile/src/core/theme/app_theme.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/features/publiclinks/data/storefront_design_repository.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/storefront_design_card.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/custom_menu_page.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/storefront_showcase_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/categories/data/categories_repository.dart';
import 'package:foodbase_mobile/src/features/products/data/products_repository.dart';
import 'package:foodbase_mobile/src/features/products/presentation/products_page.dart';
import 'package:foodbase_mobile/src/models/category.dart';
import 'package:foodbase_mobile/src/models/product.dart';

String img(String id) => '${Uri.base.origin}/img/$id.jpg';

Map<String, dynamic> p(String id, String name, num price, String? image, String desc, {bool opt = false}) => {
      'id': id,
      'name': name,
      'sellingPrice': price,
      'image': image == null ? null : img(image),
      'description': desc,
      if (opt)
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
              'name': 'Care for a drink',
              'required': false,
              'multiSelect': true,
              'minSelections': 0,
              'maxSelections': 0,
              'sortOrder': 1,
              'isActive': true,
              'modifiers': [
                {'id': 'd1', 'name': 'Water', 'priceAdjustment': 9, 'isActive': true, 'sortOrder': 0},
                {'id': 'd2', 'name': 'Sprite', 'priceAdjustment': 16, 'isActive': true, 'sortOrder': 1},
                {'id': 'd3', 'name': 'Pineapple and ginger juice', 'priceAdjustment': 35, 'isActive': true, 'sortOrder': 2},
              ],
            },
          },
          {
            'sortOrder': 2,
            'modifierGroup': {
              'id': 'g3',
              'name': 'Extras',
              'required': false,
              'multiSelect': true,
              'minSelections': 0,
              'maxSelections': 3,
              'sortOrder': 2,
              'isActive': true,
              'modifiers': [
                {'id': 'e1', 'name': 'Extra shrimp', 'priceAdjustment': 54, 'isActive': true, 'sortOrder': 0},
                {'id': 'e2', 'name': 'Extra chicken', 'priceAdjustment': 36, 'isActive': true, 'sortOrder': 1},
                {'id': 'e3', 'name': 'Extra chilli sauce (shito)', 'priceAdjustment': 6, 'isActive': true, 'sortOrder': 2},
                {'id': 'e4', 'name': 'Extra egg', 'priceAdjustment': 6, 'isActive': true, 'sortOrder': 3},
              ],
            },
          },
        ],
    };

final menuJson = {
  'categories': [
    {'id': 'c1', 'name': 'Jollof', 'group': 'Rice dishes', 'sortOrder': 1, 'products': [
      p('jc', 'Jollof with chicken', 65, '1631515243349-e0cb75fb8d3a', 'Smoky party jollof, grilled quarter chicken, coleslaw'),
      p('jb', 'Jollof with beef', 70, null, 'Party jollof with peppered beef and shito'),
      p('jf', 'Jollof with fish', 75, '1574484284002-952d92456975', 'Fried red snapper in pepper sauce'),
    ]},
    {'id': 'c2', 'name': 'Fried rice', 'group': 'Rice dishes', 'sortOrder': 2, 'products': [
      p('fr', 'Fried rice with chicken', 60, '1512058564366-18510be2db19', 'Vegetable fried rice, chicken, plantain', opt: true),
      p('vr', 'Veggie fried rice', 50, '1546069901-ba9599a7e63c', 'With fried egg and avocado'),
    ]},
    {'id': 'c3', 'name': 'Waakye', 'group': 'Rice dishes', 'sortOrder': 3, 'products': [
      p('ws', 'Waakye special', 55, '1588166524941-3bf61a9c41db', 'Gari, spaghetti, egg, wele and stew'),
      p('we', 'Waakye with egg', 40, '1540189549336-e6e99c3679fe', 'Boiled egg, salad and shito'),
    ]},
    {'id': 'c4', 'name': 'Chicken', 'group': 'Grills', 'sortOrder': 4, 'products': [
      p('gc', 'Grilled chicken', 85, '1598515214211-89d3c73ae83b', 'Half chicken, charcoal grilled', opt: true),
      p('sc', 'Spicy chicken quarter', 70, '1610057099443-fde8c4d50f91', 'Suya spice, kale and onions'),
      p('wi', 'Fried chicken wings', 45, '1626082927389-6cd097cdc6ec', 'Six wings, crispy'),
    ]},
    {'id': 'c5', 'name': 'Khebab & more', 'group': 'Grills', 'sortOrder': 5, 'products': [
      p('kb', 'Beef khebab ×3', 30, '1599487488170-d11ec9c172f0', 'Street-style, with pepper and onions'),
      p('mp', 'Mixed grill platter', 140, '1555939594-58d7cb561ad1', 'Chicken, beef and sausage skewers for two'),
      p('rb', 'Pork ribs', 120, '1544025162-d76694265947', 'Slow cooked, glazed on the grill'),
    ]},
    {'id': 'c6', 'name': 'Soups & swallows', 'sortOrder': 6, 'products': [
      p('bk', 'Banku & kontomire', 55, '1604329760661-e71dc83f8f26', 'Palava sauce with smoked fish'),
      p('gs', 'Goat light soup', 65, '1585937421612-70a008356fbe', 'With fufu or rice balls'),
    ]},
    {'id': 'c7', 'name': 'Sides', 'sortOrder': 7, 'products': [
      p('bf', 'Bofrot (6)', 15, '1606491956689-2ea866880c84', 'Warm puff-puff, sugar dusted'),
      p('cs', 'Chicken strips', 40, '1562967914-608f82629710', 'With garlic dip'),
    ]},
    {'id': 'c8', 'name': 'Drinks', 'sortOrder': 8, 'products': [
      p('lm', 'Fresh lemonade', 20, '1513558161293-cdaf765ed2fd', 'Mint and lime'),
      p('wm', 'Watermelon juice', 25, '1527661591475-527312dd65f5', 'Pressed to order'),
      p('sb', 'Sobolo 500ml', 15, null, 'Hibiscus and ginger'),
      p('ml', 'Malt', 12, null, '330ml bottle'),
    ]},
  ],
  'uncategorized': [],
  'featuredIds': ['mp', 'gc', 'jc', 'ws'],
  'customMenu': [
    {'id': 'x1', 'name': 'Lunch specials', 'imageUrl': img('1631515243349-e0cb75fb8d3a'), 'productIds': ['jc', 'ws', 'bk'], 'subs': []},
    {'id': 'x2', 'name': 'From the grill', 'imageUrl': img('1555939594-58d7cb561ad1'), 'productIds': [], 'subs': [
      {'id': 'y1', 'name': 'Chicken', 'productIds': ['gc', 'sc']},
      {'id': 'y2', 'name': 'Beef & pork', 'productIds': ['kb', 'rb']},
    ]},
    {'id': 'x3', 'name': 'Drinks', 'imageUrl': null, 'productIds': ['lm', 'wm', 'sb'], 'subs': []},
  ],
};

void main() {
  final q = Uri.base.queryParameters;
  final layout = StorefrontLayout.fromWire(q['layout'] ?? 'classic');
  final branding = StoreBranding(
    name: q['name'] ?? "Kofi's Kitchen",
    currencySymbol: 'GH₵',
    phone: '024 555 0193',
    address: 'East Legon, Accra',
    primaryColor: q['color'] ?? '#2E6B4F',
    layout: layout,
    takeOrders: q['browse'] != '1',
    menuSource: StoreMenuSource.fromWire(q['source']),
    itemStyle: StorefrontItemStyle.fromWire(q['items']),
    categoryStyle: StorefrontCategoryStyle.fromWire(q['cats']),
    showcase: StoreShowcase(
      bannerUrl: q['banner'] == '0' ? null : img('1555939594-58d7cb561ad1'),
      headline: q['headline'] ?? 'Friday grills are back',
      subline: 'Free delivery in East Legon this week',
    ),
  );
  final menu = MenuResponse.fromJson(menuJson);
  final admin = q['admin'];
  if (admin != null) {
    final design = StorefrontDesign(
      layout: StorefrontLayout.fromWire(q['saved'] ?? 'menu'),
      menuSource: StoreMenuSource.fromWire(q['source'] ?? 'pos'),
      bannerUrl: img('1555939594-58d7cb561ad1'),
      headline: 'Friday grills are back',
      subline: 'Free delivery in East Legon this week',
      featuredIds: const ['mp', 'gc', 'jc'],
    );
    final custom = q['empty'] == '1' ? const <CustomMainMenu>[] : menu.customMenu;
    runApp(ProviderScope(
      overrides: [
        storefrontDesignProvider.overrideWith((ref) async => design),
        customMenuProvider.overrideWith((ref) async => custom),
        sellableMenuProvider.overrideWith((ref) async => menu),
        sellableBrandingProvider.overrideWith((ref) async => branding),
        storeSettingsProvider.overrideWith((ref) async => StoreSettings.fromJson({'id': 'store', 'name': branding.name, 'primaryColor': '#2E6B4F'})),
        permissionsProvider.overrideWithValue(const Permissions(isAdmin: true, keys: {})),
        productListProvider.overrideWith((ref) async => const Paginated<Product>(
              items: [],
              pagination: Pagination(page: 1, limit: 20, total: 0, totalPages: 1),
            )),
        categoriesListProvider.overrideWith((ref) async => [
              for (final c in menu.categories)
                Category(id: c.id, name: c.name, sortOrder: c.sortOrder, isActive: true),
            ]),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        home: switch (admin) {
          'menu' => const CustomMenuPage(),
          'showcase' => const StorefrontShowcasePage(),
          'products' => const Scaffold(body: ProductsPage()),
          _ => Scaffold(
              body: ListView(padding: const EdgeInsets.all(16), children: const [StorefrontDesignCard()]),
            ),
        },
      ),
    ));
    return;
  }
  runApp(ProviderScope(
    overrides: [
      storeBrandingProvider.overrideWith((ref, slug) async => branding),
      storeMenuProvider.overrideWith((ref, slug) async => menu),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Consumer(
        builder: (context, ref, _) => BrandScope(
          palette: ref.watch(brandPaletteProvider('demo')),
          child: Scaffold(
            backgroundColor: Sf.cream50,
            body: SafeArea(
              child: StorefrontMenuStage(slug: 'demo', onViewCart: () {}, onBack: () {}),
            ),
          ),
        ),
      ),
    ),
  ));
}
