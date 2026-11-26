// POS settings per branch: in a store with branches, Settings → POS (and POS
// design) asks who a change is for, "All branches" or the active branch only.
//
// The rules of what a branch holds are the server's (pinned by
// server/scripts/test-branch-pos-settings.ts). Here: the app reads what the
// server sends, edits the right set of values, and saves to the right place.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/branches/data/branches_repository.dart';
import 'package:foodbase_mobile/src/features/custom_domain/data/custom_domain_repository.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_branch_scope.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/receipt_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_shell.dart';
import 'package:foodbase_mobile/src/models/branch.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/pos_design.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/models/user.dart';
import 'package:google_fonts/google_fonts.dart';

const _pastry = Branch(id: 'pas', name: 'Pastries', code: 'PAS', isActive: true);
const _main = Branch(id: 'main', name: 'Restaurant', code: 'MAIN', isActive: true);

/// The store's own settings.
const _store = <String, dynamic>{
  'id': 'store',
  'name': 'Sheez Cafeteria',
  'currencySymbol': 'GH₵',
  'posShowCustomer': true,
  'posShowKitchenNotes': true,
  'posDefaultOrderType': 'DINE_IN',
  'offlineModeEnabled': true,
  'posOnlineOrderSound': false,
};

/// What `GET /api/settings` sends at the pastry branch: the store's settings
/// with the branch's own laid over, and a note of which those are.
Map<String, dynamic> _atPastry(Map<String, dynamic> own) => {
  ..._store,
  ...own,
  'posBranch': {
    'branchId': 'pas',
    'keys': own.keys.toList(),
    'store': {for (final k in own.keys) k: _store[k]},
  },
};

class _Repo implements SettingsRepository {
  _Repo(this.own);
  Map<String, dynamic> own;
  final storePatches = <Map<String, dynamic>>[];
  final branchPatches = <Map<String, dynamic>>[];
  int resets = 0;

  @override
  Future<StoreSettings> get() async => StoreSettings.fromJson(_atPastry(own));

  @override
  Future<StoreSettings> update(Map<String, dynamic> patch) async {
    storePatches.add(Map.of(patch));
    return get();
  }

  @override
  Future<StoreSettings> updateBranchPos(Map<String, dynamic> patch) async {
    branchPatches.add(Map.of(patch));
    return get();
  }

  @override
  Future<StoreSettings> resetBranchPos() async {
    resets++;
    own = {};
    return get();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SignedIn extends AuthController {
  @override
  Future<AuthState> build() async => const AuthState(
    user: User(
      id: 'u1',
      email: 'owner@example.com',
      name: 'Owner',
      role: UserRole.owner,
      isActive: true,
    ),
    tenant: TenantInfo(id: 't1', name: 'Sheez Cafeteria', slug: 'sheez'),
  );
}

Future<_Repo> _pump(
  WidgetTester t,
  Widget page, {
  Map<String, dynamic> own = const {},
  bool branches = true,
  double width = 1280,
  bool settle = true,
}) async {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final s = details.exceptionAsString();
    if (s.contains('GoogleFonts') || s.contains('google_fonts')) return;
    // The Receipts page (never widget-tested before) trips this debug-only
    // note about its own switch rows; it is not what is under test here.
    if (s.contains('ListTile background color')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 3400);
  addTearDown(t.view.reset);

  final repo = _Repo(Map.of(own));
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(repo),
        storeSettingsProvider.overrideWith(
          (ref) async =>
              branches ? repo.get() : StoreSettings.fromJson(_store),
        ),
        activeBranchesProvider.overrideWithValue(const [_main, _pastry]),
        currentBranchProvider.overrideWithValue(_pastry),
        authControllerProvider.overrideWith(_SignedIn.new),
        permissionsProvider.overrideWithValue(
          const Permissions(isAdmin: true, keys: {}),
        ),
        featureFlagsProvider.overrideWith((ref) async => const <String, bool>{}),
        customDomainProvider.overrideWith((ref) async => null),
        posCatalogProvider.overrideWith((ref) async => const []),
        posCategoriesProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(home: page),
    ),
  );
  // The Receipts page's preview spins while it renders, so it never settles.
  settle ? await t.pumpAndSettle() : await _tick(t);
  return repo;
}

Future<void> _tick(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}

bool _switchOn(WidgetTester t, String title) => t
    .widget<Switch>(
      find.descendant(
        of: find.ancestor(
          of: find.text(title),
          matching: find.byType(SettingsSwitch),
        ),
        matching: find.byType(Switch),
      ),
    )
    .value;

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => settingsUnsavedChanges.value = false);

  group('what the server sends', () {
    test('a single-branch store has no branch part', () {
      final s = StoreSettings.fromJson(_store);
      expect(s.posBranch, isNull);
      expect(identical(s.storeWide, s), isTrue);
    });

    test('the settings are the branch’s; storeWide takes its own back out', () {
      final s = StoreSettings.fromJson({
        ..._atPastry({'posShowCustomer': false, 'posItemStyle': 'TILES'}),
        // The store never set an item style.
        'posBranch': {
          'branchId': 'pas',
          'keys': ['posShowCustomer', 'posItemStyle'],
          'store': {'posShowCustomer': true, 'posItemStyle': null},
        },
      });
      expect(s.posShowCustomer, isFalse);
      expect(s.posDesign.itemStyle, PosItemStyle.tiles);
      expect(s.posBranch!.keys, {'posShowCustomer', 'posItemStyle'});
      expect(s.storeWide.posShowCustomer, isTrue);
      expect(s.storeWide.posDesign.itemStyle, PosItemStyle.cards);
      expect(s.storeWide.posShowKitchenNotes, isTrue);
    });

    test('a branch with nothing of its own opens on All branches', () {
      final same = StoreSettings.fromJson(_atPastry({}));
      final own = StoreSettings.fromJson(_atPastry({'posShowCustomer': false}));
      expect(resolvePosSettingsScope(null, same), PosSettingsScope.store);
      expect(resolvePosSettingsScope(null, own), PosSettingsScope.branch);
      expect(
        resolvePosSettingsScope(PosSettingsScope.store, own),
        PosSettingsScope.store,
      );
      expect(
        resolvePosSettingsScope(null, StoreSettings.fromJson(_store)),
        isNull,
      );
    });
  });

  group('Settings → POS', () {
    testWidgets('a single-branch store is not asked, and saves store-wide', (
      t,
    ) async {
      final repo = await _pump(t, const PosSettingsPage(), branches: false);
      expect(find.text('These settings are for'), findsNothing);

      await t.tap(find.text('Show customer field'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.storePatches.single['posShowCustomer'], isFalse);
      expect(repo.branchPatches, isEmpty);
    });

    for (final width in [360.0, 1280.0]) {
      testWidgets('the choice fits at ${width.toInt()} px', (t) async {
        await _pump(
          t,
          const PosSettingsPage(),
          own: {'posShowCustomer': false},
          width: width,
        );
        expect(t.takeException(), isNull);
        expect(find.text('These settings are for'), findsOneWidget);
        expect(find.text('All branches'), findsOneWidget);
        expect(find.text('Pastries only'), findsOneWidget);
      });
    }

    testWidgets('"All branches" saves store-wide, as the page always did', (
      t,
    ) async {
      final repo = await _pump(t, const PosSettingsPage());
      expect(find.text('Changes you save here apply at every branch.'), findsOneWidget);

      await t.tap(find.text('Show customer field'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.storePatches.single['posShowCustomer'], isFalse);
      expect(repo.branchPatches, isEmpty);
    });

    testWidgets('"Pastries only" saves for that branch and not the store', (
      t,
    ) async {
      final repo = await _pump(t, const PosSettingsPage());
      await t.tap(find.text('Pastries only'));
      await t.pumpAndSettle();
      expect(find.textContaining('apply at Pastries only'), findsOneWidget);

      await t.tap(find.text('Show customer field'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      // Only the switch that was touched: nothing else on the page becomes
      // one of the branch's own settings.
      expect(repo.branchPatches.single, {'posShowCustomer': false});
      expect(repo.storePatches, isEmpty);
    });

    testWidgets('each choice shows its own values', (t) async {
      await _pump(
        t,
        const PosSettingsPage(),
        own: {'posShowCustomer': false},
      );
      // The branch has a setting of its own, so the page opens on the branch.
      expect(_switchOn(t, 'Show customer field'), isFalse);
      expect(find.textContaining('its own 1 setting'), findsOneWidget);

      await t.tap(find.text('All branches'));
      await t.pumpAndSettle();
      expect(_switchOn(t, 'Show customer field'), isTrue);
      expect(
        find.textContaining('except that Pastries keeps its own 1 setting'),
        findsOneWidget,
      );
    });

    testWidgets('switching with unsaved changes is refused', (t) async {
      final repo = await _pump(t, const PosSettingsPage());
      await t.tap(find.text('Show customer field'));
      await t.pumpAndSettle();
      await t.tap(find.text('Pastries only'));
      await t.pumpAndSettle();
      expect(find.text('Save or discard your changes first.'), findsOneWidget);
      expect(find.text('Changes you save here apply at every branch.'), findsOneWidget);
      expect(repo.branchPatches, isEmpty);
    });

    testWidgets('"Use the store’s settings" asks, then resets the branch', (
      t,
    ) async {
      final repo = await _pump(
        t,
        const PosSettingsPage(),
        own: {'posShowCustomer': false},
      );
      await t.tap(find.text('Use the store’s settings at Pastries'));
      await t.pumpAndSettle();
      expect(find.text('Use the store’s settings at Pastries?'), findsOneWidget);
      await t.tap(find.text('Use the store’s settings'));
      await t.pumpAndSettle();

      expect(repo.resets, 1);
      expect(_switchOn(t, 'Show customer field'), isTrue);
      expect(find.text('Use the store’s settings at Pastries'), findsNothing);
    });
  });

  group('Receipts', () {
    testWidgets('a single-branch store is not asked', (t) async {
      final repo = await _pump(t, const ReceiptSettingsPage(), branches: false, settle: false);
      expect(find.text('These settings are for'), findsNothing);
      await t.tap(find.text('Print the Customer copy'));
      await _tick(t);
      await t.tap(find.text('Save all receipt layouts'));
      await _tick(t);
      expect(repo.storePatches.single.keys, ['receiptTemplates']);
      expect(repo.branchPatches, isEmpty);
    });

    for (final width in [360.0, 1280.0]) {
      testWidgets('a branch can have its own receipt layouts, at '
          '${width.toInt()} px', (t) async {
        final repo = await _pump(t, const ReceiptSettingsPage(), width: width, settle: false);
        expect(t.takeException(), isNull);
        await t.tap(find.text('Pastries only'));
        await _tick(t);

        await t.tap(find.text('Print the Customer copy'));
        await _tick(t);
        await t.tap(find.text('Save all receipt layouts'));
        await _tick(t);
        final sent = repo.branchPatches.single['receiptTemplates'] as Map;
        expect((sent['CUSTOMER'] as Map)['enabled'], isFalse);
        expect(repo.storePatches, isEmpty);
        expect(settingsUnsavedChanges.value, isFalse);
      });
    }

    testWidgets('an unsaved layout is not lost by switching the choice', (
      t,
    ) async {
      await _pump(t, const ReceiptSettingsPage(), settle: false);
      await t.tap(find.text('Print the Customer copy'));
      await _tick(t);
      await t.tap(find.text('Pastries only'));
      await _tick(t);
      expect(find.text('Save or discard your changes first.'), findsOneWidget);
    });

    test('storeWide gives the store its own layouts back', () {
      final s = StoreSettings.fromJson({
        ..._store,
        'receiptTemplates': {
          'CUSTOMER': {'enabled': true, 'paperType': 'THERMAL_58'},
        },
        'posBranch': {
          'branchId': 'pas',
          'keys': ['receiptTemplates'],
          'store': {
            'receiptTemplates': {
              'CUSTOMER': {'enabled': true, 'paperType': 'THERMAL_80'},
            },
          },
        },
      });
      expect(s.receiptTemplates.toJson().toString(), contains('THERMAL_58'));
      expect(
        s.storeWide.receiptTemplates.toJson().toString(),
        contains('THERMAL_80'),
      );
    });
  });

  group('POS design', () {
    testWidgets('a branch can have its own look', (t) async {
      final repo = await _pump(t, const PosDesignSettingsPage());
      await t.tap(find.text('Pastries only'));
      await t.pumpAndSettle();
      expect(find.textContaining('tills of this branch'), findsOneWidget);

      await t.tap(find.text('Tiles').first);
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.branchPatches.single['posItemStyle'], 'TILES');
      expect(repo.storePatches, isEmpty);
    });
  });
}
