// Local-only harness (not shipped): renders the till's selling screen, or the
// Settings "POS design" card, with sample data so the POS design options can be
// screenshotted without a backend.
//   flutter build web -t tool/pos_design_preview_main.dart
// Query: ?items=cards|tiles &cats=chips|cards &text=small|normal|large|xlarge
//        &photo=normal|small|none &grouped=1 (main-menu landing first)
//        &view=settings (the settings card instead of the till)
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:foodbase_mobile/src/core/theme/app_theme.dart';
import 'package:foodbase_mobile/src/core/widgets/app_card.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/pos_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_section.dart';
import 'package:foodbase_mobile/src/models/category.dart';
import 'package:foodbase_mobile/src/models/pos_design.dart';
import 'package:foodbase_mobile/src/models/product.dart';
import 'package:foodbase_mobile/src/models/session.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';

String img(String id) => '${Uri.base.origin}/img/$id.jpg';

const _cats = [
  ['c1', 'Rice dishes', '#F59E0B', 'Food'],
  ['c2', 'Grills', '#EF4444', 'Food'],
  ['c3', 'Soups', '#10B981', 'Food'],
  ['c4', 'Soft drinks', '#3B82F6', 'Drinks'],
  ['c5', 'Juices', '#8B5CF6', 'Drinks'],
];

const _items = [
  ['Jollof rice with chicken', 45.0, 'c1', 'a'],
  ['Fried rice', 40.0, 'c1', 'b'],
  ['Waakye special', 35.0, 'c1', null],
  ['Plain rice and stew', 30.0, 'c1', 'c'],
  ['Grilled tilapia', 80.0, 'c2', 'd'],
  ['Chicken kebab', 25.0, 'c2', 'e'],
  ['Pork ribs', 95.0, 'c2', null],
  ['Light soup with goat', 55.0, 'c3', 'f'],
  ['Groundnut soup', 50.0, 'c3', 'a'],
  ['Coca-Cola 500ml', 10.0, 'c4', 'b'],
  ['Sprite 500ml', 10.0, 'c4', null],
  ['Fresh pineapple juice', 20.0, 'c5', 'c'],
  ['Sobolo', 12.0, 'c5', 'd'],
  ['Mango smoothie', 28.0, 'c5', 'e'],
];

void main() {
  final q = Uri.base.queryParameters;
  final settingsJson = <String, dynamic>{
    'id': 'store',
    'name': 'Sample Kitchen',
    'posGroupedMenu': q['grouped'] == '1',
    'posItemStyle': q['items'],
    'posCategoryStyle': q['cats'],
    'posTextSize': q['text'],
    'posImageSize': q['photo'],
  };
  final categories = [
    for (var i = 0; i < _cats.length; i++)
      Category.fromJson({
        'id': _cats[i][0],
        'name': _cats[i][1],
        'color': _cats[i][2],
        'group': _cats[i][3],
        'sortOrder': i,
      }),
  ];
  final products = [
    for (var i = 0; i < _items.length; i++)
      () {
        final c = categories.firstWhere((c) => c.id == _items[i][2]);
        return Product(
          id: 'p$i',
          name: _items[i][0] as String,
          costPrice: 0,
          sellingPrice: _items[i][1] as double,
          quantity: 10,
          minStock: 0,
          isActive: true,
          categoryId: c.id,
          category: ProductCategoryRef(id: c.id, name: c.name, color: c.color),
          image: _items[i][3] == null ? null : img(_items[i][3] as String),
        );
      }(),
  ];
  final session = POSSession.fromJson(const {
    'id': 's1',
    'sessionNumber': '20261113-001',
    'status': 'OPEN',
    'openedAt': '2026-11-13T08:00:00Z',
    'openingCash': 0,
    'openedById': 'u1',
  });

  runApp(ProviderScope(
    overrides: [
      storeSettingsProvider
          .overrideWith((ref) async => StoreSettings.fromJson(settingsJson)),
      permissionsProvider
          .overrideWithValue(const Permissions(isAdmin: true, keys: {})),
      currentSessionProvider.overrideWith((ref) async => session),
      posCategoriesProvider.overrideWith((ref) async => categories),
      posCatalogProvider.overrideWith((ref) async => products),
      posProductsProvider.overrideWith((ref) async {
        final cat = ref.watch(posCategoryProvider);
        final group = ref.watch(posGroupProvider);
        final search = ref.watch(posSearchProvider).toLowerCase();
        final inGroup = {
          for (final c in categories)
            if (group == null || c.group == group) c.id,
        };
        return [
          for (final p in products)
            if ((cat == null || p.categoryId == cat) &&
                inGroup.contains(p.categoryId) &&
                p.name.toLowerCase().contains(search))
              p,
        ];
      }),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Scaffold(
        body: SafeArea(
          child: q['view'] == 'settings'
              ? _SettingsHarness(initial: PosDesign.fromJson(settingsJson))
              : const PosPage(),
        ),
      ),
    ),
  ));
}

class _SettingsHarness extends StatefulWidget {
  const _SettingsHarness({required this.initial});
  final PosDesign initial;

  @override
  State<_SettingsHarness> createState() => _SettingsHarnessState();
}

class _SettingsHarnessState extends State<_SettingsHarness> {
  late PosDesign _design = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('POS design',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                PosDesignSection(
                  value: _design,
                  onChanged: (d) => setState(() => _design = d),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
