// Branch menus: a category may be limited to some branches, and the till of a
// branch then lists only the categories sold there and the products in them.
//
// The server narrows the till's menu online (pinned by
// server/scripts/test-branch-menu.ts). Here: the rule itself, the offline
// cache obeying it, and the category editor's "Sold at" choice.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:foodbase_mobile/src/core/network/api_client.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/branches/data/branches_repository.dart';
import 'package:foodbase_mobile/src/features/categories/data/categories_repository.dart';
import 'package:foodbase_mobile/src/features/categories/presentation/categories_page.dart';
import 'package:foodbase_mobile/src/features/offline/data/cache_store.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/models/branch.dart';
import 'package:foodbase_mobile/src/models/category.dart';

/// An API client with no connection: every call fails as a network error, which
/// is what sends the till to its cache.
class _OfflineApi implements ApiClient {
  @override
  String? branchId;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw ApiException('offline', isNetworkError: true);
}

class _FakeCategories implements CategoriesRepository {
  Map<String, Object?>? created;
  Map<String, Object?>? updated;

  @override
  Future<Category> create({
    required String name,
    String? description,
    String? color,
    int? sortOrder,
    String? group,
    List<String>? branchIds,
  }) async {
    created = {'name': name, 'branchIds': branchIds};
    return Category(id: 'new', name: name, sortOrder: 0, isActive: true);
  }

  @override
  Future<Category> update(
    String id, {
    String? name,
    String? description,
    String? color,
    int? sortOrder,
    bool? isActive,
    String? group,
    List<String>? branchIds,
  }) async {
    updated = {'id': id, 'branchIds': branchIds};
    return Category(id: id, name: name ?? '', sortOrder: 0, isActive: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _main = Branch(id: 'main', name: 'Restaurant', code: 'MAIN', isActive: true);
const _pastry = Branch(id: 'pas', name: 'Pastry shop', code: 'PAS', isActive: true);

const _categories = [
  Category(id: 'rice', name: 'Rice dishes', sortOrder: 1, isActive: true, branchIds: ['main']),
  Category(id: 'pies', name: 'Pies', sortOrder: 2, isActive: true, branchIds: ['pas']),
  Category(id: 'drinks', name: 'Drinks', sortOrder: 3, isActive: true),
];

Future<_FakeCategories> _pumpPage(WidgetTester tester, {required bool multiBranch}) async {
  await tester.binding.setSurfaceSize(const Size(420, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final repo = _FakeCategories();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        categoriesRepositoryProvider.overrideWithValue(repo),
        categoriesListProvider.overrideWith((ref) async => _categories),
        isMultiBranchActiveProvider.overrideWithValue(multiBranch),
        activeBranchesProvider.overrideWithValue(const [_main, _pastry]),
      ],
      child: const MaterialApp(home: Scaffold(body: CategoriesPage())),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  group('the rule', () {
    test('no limit means every branch', () {
      expect(_categories[2].soldAtBranch('main'), isTrue);
      expect(_categories[2].soldAtBranch('pas'), isTrue);
    });

    test('a limited category is sold only where it says', () {
      expect(_categories[1].soldAtBranch('pas'), isTrue);
      expect(_categories[1].soldAtBranch('main'), isFalse);
    });

    test('a single-location shop (no active branch) sees everything', () {
      expect(_categories[1].soldAtBranch(null), isTrue);
    });

    test('a missing, null or corrupt value reads as no limit', () {
      Category parse(Object? v) => Category.fromJson(
          {'id': 'c', 'name': 'C', 'sortOrder': 0, if (v != 0) 'branchIds': v});
      expect(parse(0).branchIds, isEmpty);
      expect(parse(null).branchIds, isEmpty);
      expect(parse('main').branchIds, isEmpty);
      expect(parse([' main ', '', 7]).branchIds, ['main']);
    });
  });

  group('the till offline', () {
    late Directory tempDir;
    late CacheStore cache;
    late _OfflineApi api;
    late PosRepository repo;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('foodbase_branch_menu');
      Hive.init(tempDir.path);
      cache = CacheStore('t1');
      await cache.open();
      await cache.putCategories([
        {'id': 'rice', 'name': 'Rice dishes', 'sortOrder': 1, 'branchIds': ['main']},
        {'id': 'pies', 'name': 'Pies', 'sortOrder': 2, 'branchIds': ['pas']},
        {'id': 'drinks', 'name': 'Drinks', 'sortOrder': 3, 'branchIds': null},
      ]);
      await cache.putProducts([
        for (final p in const [
          ('jollof', 'Jollof rice', 'rice'),
          ('meatpie', 'Meat pie', 'pies'),
          ('water', 'Water', 'drinks'),
          ('bag', 'Carrier bag', null),
        ])
          {
            'id': p.$1,
            'name': p.$2,
            'sellingPrice': 10,
            'costPrice': 0,
            'quantity': 5,
            'minStock': 0,
            'categoryId': p.$3,
          },
      ]);
      api = _OfflineApi();
      repo = PosRepository(api, () => cache);
    });

    tearDown(() async {
      await Hive.deleteFromDisk();
      await tempDir.delete(recursive: true);
    });

    Future<List<String>> products() async =>
        (await repo.getProducts()).map((p) => p.name).toList()..sort();
    Future<List<String>> categories() async =>
        (await repo.getCategories()).map((c) => c.name).toList()..sort();

    test('the pastry branch sees pastries, shared items, and nothing else', () async {
      api.branchId = 'pas';
      expect(await categories(), ['Drinks', 'Pies']);
      expect(await products(), ['Carrier bag', 'Meat pie', 'Water']);
    });

    test('the restaurant branch sees its own menu', () async {
      api.branchId = 'main';
      expect(await categories(), ['Drinks', 'Rice dishes']);
      expect(await products(), ['Carrier bag', 'Jollof rice', 'Water']);
    });

    test('a search cannot reach another branch', () async {
      api.branchId = 'pas';
      expect(await repo.getProducts(search: 'jollof'), isEmpty);
    });

    test('a single-location shop sees the whole cache', () async {
      api.branchId = null;
      expect(await categories(), hasLength(3));
      expect(await products(), hasLength(4));
    });
  });

  group('the category editor', () {
    testWidgets('a shop without branches is not asked, and sends nothing', (tester) async {
      final repo = await _pumpPage(tester, multiBranch: false);
      expect(find.textContaining('only'), findsNothing);

      await tester.tap(find.text('New category'));
      await tester.pumpAndSettle();
      expect(find.text('Sold at'), findsNothing);

      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Cakes');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(repo.created, {'name': 'Cakes', 'branchIds': null});
    });

    testWidgets('the list says where a limited category is sold', (tester) async {
      await _pumpPage(tester, multiBranch: true);
      expect(find.textContaining('Restaurant only'), findsOneWidget);
      expect(find.textContaining('Pastry shop only'), findsOneWidget);
    });

    testWidgets('a new category can be limited to one branch', (tester) async {
      final repo = await _pumpPage(tester, multiBranch: true);
      await tester.tap(find.text('New category'));
      await tester.pumpAndSettle();
      expect(find.text('Sold at'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Cakes');
      await tester.ensureVisible(find.widgetWithText(FilterChip, 'Pastry shop'));
      await tester.tap(find.widgetWithText(FilterChip, 'Pastry shop'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(repo.created, {'name': 'Cakes', 'branchIds': ['pas']});
    });

    testWidgets('"All branches" clears the limit with an empty list', (tester) async {
      final repo = await _pumpPage(tester, multiBranch: true);
      await tester.tap(find.byIcon(Icons.edit_outlined).at(1)); // Pies
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('All branches'));
      await tester.tap(find.text('All branches'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(repo.updated, {'id': 'pies', 'branchIds': <String>[]});
    });
  });
}
