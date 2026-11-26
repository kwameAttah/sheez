import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/custom_domain/data/custom_domain_repository.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/billing_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/inventory_settings_page.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/product_grid.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_section.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/security_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_shell.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/store_info_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/storefront_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/tax_settings_page.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/pos_design.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/models/user.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

/// Settings is a menu of area cards; each area is its own page with its own
/// save. Pinned here:
///   * the menu and every area page render at phone and desktop width with no
///     overflow, for an admin and for a manager;
///   * each card says what is set right now;
///   * nothing can be saved until something changed, and a save sends ONLY
///     that area's keys (so one area can never overwrite another's);
///   * POS design is its own page: choices beside a live preview on wide
///     screens, the preview pinned on top on a phone; its keys are written
///     only once the look changes, and the POS page never writes them;
///   * Discard puts every field back;
///   * every page has a way back to the Settings menu, and leaving with
///     unsaved changes asks first.

const _base = <String, dynamic>{
  'id': 'store',
  'name': 'Crispy Crust',
  'address': 'North Legon-Abobga',
  'phone': '0546048769',
  'email': 'natalie@crispy-crust.com',
  'currencySymbol': 'GH₵',
  'taxRate': 15,
  'taxEnabled': true,
  'stockTrackingEnabled': true,
  'ingredientDeductionMode': 'FRACTIONAL',
  'offlineModeEnabled': true,
  'posOnlineOrderSound': false,
  'passwordExpiryDays': 0,
};

class _FakeRepo implements SettingsRepository {
  final patches = <Map<String, dynamic>>[];

  @override
  Future<StoreSettings> get() async => StoreSettings.fromJson(_base);

  @override
  Future<StoreSettings> update(Map<String, dynamic> patch) async {
    patches.add(Map.of(patch));
    return StoreSettings.fromJson({..._base, ...patch});
  }

  @override
  Future<StoreSettings> uploadLogo(String logo) async =>
      throw UnimplementedError();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SignedIn extends AuthController {
  _SignedIn(this.role);
  final UserRole role;

  @override
  Future<AuthState> build() async => AuthState(
    user: User(
      id: 'u1',
      email: 'owner@example.com',
      name: 'Owner',
      role: role,
      isActive: true,
    ),
    tenant: const TenantInfo(id: 't1', name: 'Crispy Crust', slug: 'crispy'),
  );
}

void _ignoreMissingFonts() {
  final binding = FlutterError.onError;
  FlutterError.onError = (details) {
    final s = details.exceptionAsString();
    if (s.contains('GoogleFonts') || s.contains('google_fonts')) return;
    binding?.call(details);
  };
  addTearDown(() => FlutterError.onError = binding);
}

void _size(WidgetTester t, double w, double h) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(w, h);
  addTearDown(t.view.reset);
}

List<Override> _overrides({
  required _FakeRepo repo,
  UserRole role = UserRole.owner,
  Map<String, dynamic> settings = const {},
}) {
  final isAdmin =
      role == UserRole.owner ||
      role == UserRole.admin ||
      role == UserRole.systemAdmin;
  return [
    storeSettingsProvider.overrideWith(
      (ref) async => StoreSettings.fromJson({..._base, ...settings}),
    ),
    settingsRepositoryProvider.overrideWithValue(repo),
    authControllerProvider.overrideWith(() => _SignedIn(role)),
    permissionsProvider.overrideWithValue(
      Permissions(isAdmin: isAdmin, keys: const {'public_links.view'}),
    ),
    featureFlagsProvider.overrideWith((ref) async => const <String, bool>{}),
    customDomainProvider.overrideWith((ref) async => null),
    posCatalogProvider.overrideWith((ref) async => const []),
    posCategoriesProvider.overrideWith((ref) async => const []),
  ];
}

Future<void> _pump(
  WidgetTester t,
  Widget page, {
  double width = 1280,
  double height = 1000,
  UserRole role = UserRole.owner,
  Map<String, dynamic> settings = const {},
  _FakeRepo? repo,
}) async {
  _ignoreMissingFonts();
  _size(t, width, height);
  await t.pumpWidget(
    ProviderScope(
      overrides: _overrides(
        repo: repo ?? _FakeRepo(),
        role: role,
        settings: settings,
      ),
      child: MaterialApp(home: page),
    ),
  );
  await t.pumpAndSettle();
}

/// Find a text field by its label.
Finder _field(String label) => find.widgetWithText(TextField, label);

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => settingsUnsavedChanges.value = false);

  group('Settings menu', () {
    for (final role in [UserRole.owner, UserRole.manager]) {
      for (final width in [360.0, 800.0, 1280.0]) {
        testWidgets(
          'every card renders for ${role.label} at ${width.toInt()} px',
          (t) async {
            await _pump(t, const SettingsPage(), width: width, role: role);
            expect(t.takeException(), isNull);

            final admin = role == UserRole.owner;
            for (final title in [
              'POS',
              'Storefront',
              'Receipts & printing',
              'Tax & currency',
              'Inventory & kitchen',
              'Customer notifications',
              admin ? 'Payments & billing' : 'Billing & wallet',
              admin ? 'Security & data' : 'App updates',
            ]) {
              expect(find.text(title), findsOneWidget, reason: title);
            }
            expect(find.text('Crispy Crust'), findsOneWidget);
            expect(find.text('North Legon-Abobga'), findsOneWidget);
            expect(find.text('Edit store information'), findsOneWidget);
          },
        );
      }
    }

    testWidgets('each card says what is set right now', (t) async {
      await _pump(
        t,
        const SettingsPage(),
        settings: const {'posItemStyle': 'TILES', 'phone': ''},
      );
      expect(
        find.text('Items as tiles, categories as chips. Works offline.'),
        findsOneWidget,
      );
      expect(
        find.text('15% tax on every sale. Prices in GH₵.'),
        findsOneWidget,
      );
      expect(
        find.text('Stock is tracked. Ingredients come off stock on each sale.'),
        findsOneWidget,
      );
      expect(find.text('Standard colour, no welcome photo.'), findsOneWidget);
      // A missing phone number is called out, not left blank.
      expect(find.text('No phone number yet'), findsOneWidget);
    });

    testWidgets('tax off reads as no tax', (t) async {
      await _pump(
        t,
        const SettingsPage(),
        settings: const {'taxEnabled': false},
      );
      expect(find.text('No tax added. Prices in GH₵.'), findsOneWidget);
    });
  });

  group('Area pages', () {
    final pages = <String, Widget>{
      'Store information': const StoreInfoSettingsPage(),
      'Storefront': const StorefrontSettingsPage(),
      'POS': const PosSettingsPage(),
      'POS design': const PosDesignSettingsPage(),
      'Tax & currency': const TaxSettingsPage(),
      'Inventory & kitchen': const InventorySettingsPage(),
      'Payments & billing': const BillingSettingsPage(),
      'Security & data': const SecuritySettingsPage(),
    };
    for (final entry in pages.entries) {
      for (final width in [360.0, 1280.0]) {
        testWidgets(
          '${entry.key} renders at ${width.toInt()} px with a way back',
          (t) async {
            await _pump(t, entry.value, width: width, height: 1400);
            expect(t.takeException(), isNull);
            expect(find.byType(SettingsBackButton), findsOneWidget);
            expect(find.text(entry.key), findsWidgets);
            // Nothing has changed, so there is nothing to save yet.
            expect(find.text('Save changes'), findsNothing);
          },
        );
      }
    }

    testWidgets('saving sends only this area\'s keys', (t) async {
      final repo = _FakeRepo();
      await _pump(t, const TaxSettingsPage(), repo: repo);

      await t.enterText(_field('Tax rate (%)'), '12.5');
      await t.pumpAndSettle();
      expect(find.text('Unsaved changes'), findsOneWidget);
      expect(settingsUnsavedChanges.value, isTrue);

      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();

      expect(repo.patches, [
        {'currencySymbol': 'GH₵', 'taxRate': 12.5, 'taxEnabled': true},
      ]);
      expect(find.text('Unsaved changes'), findsNothing);
      expect(settingsUnsavedChanges.value, isFalse);
      // The bar confirms the save itself, then folds away.
      expect(find.text('All changes saved'), findsOneWidget);
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(find.text('All changes saved'), findsNothing);
    });

    testWidgets('the POS page links to POS design and writes none of it', (
      t,
    ) async {
      final repo = _FakeRepo();
      await _pump(t, const PosSettingsPage(), repo: repo, height: 3200);
      // The look is summarised and opened from here, not edited here.
      expect(find.byType(PosDesignControls), findsNothing);
      expect(
        find.text(
          'Items as cards, categories as chips. Normal text, normal photos.',
        ),
        findsOneWidget,
      );

      await t.tap(find.text('Offline mode'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.patches.single.containsKey('posItemStyle'), isFalse);
      expect(repo.patches.single['offlineModeEnabled'], isFalse);
    });

    testWidgets('POS design: choices beside the preview on a wide screen', (
      t,
    ) async {
      await _pump(t, const PosDesignSettingsPage(), width: 1280);
      final controls = t.getTopLeft(find.byType(PosDesignControls));
      final preview = t.getTopLeft(find.byType(PosDesignPreview));
      expect(preview.dx, greaterThan(controls.dx + 300));
    });

    testWidgets('POS design: the preview is pinned on top on a phone', (
      t,
    ) async {
      await _pump(t, const PosDesignSettingsPage(), width: 360, height: 760);
      expect(t.takeException(), isNull);
      final controls = t.getTopLeft(find.byType(PosDesignControls));
      final preview = t.getTopLeft(find.byType(PosDesignPreview));
      expect(preview.dy, lessThan(controls.dy));

      // Scrolling the choices leaves the preview where it is.
      await t.drag(find.byType(ListView), const Offset(0, -300));
      await t.pumpAndSettle();
      expect(t.getTopLeft(find.byType(PosDesignPreview)), preview);
    });

    testWidgets('POS design: the preview follows each choice, and only a '
        'changed look is written', (t) async {
      final repo = _FakeRepo();
      await _pump(t, const PosDesignSettingsPage(), repo: repo, width: 1280);
      expect(find.text('Save changes'), findsNothing);

      await t.tap(find.widgetWithText(ChoiceChip, 'Tiles'));
      await t.pumpAndSettle();
      // Redrawn at once, before anything is saved.
      expect(
        t.widget<ProductGrid>(find.byType(ProductGrid)).design.itemStyle,
        PosItemStyle.tiles,
      );
      // Choosing the original again is no change at all.
      await t.tap(find.widgetWithText(ChoiceChip, 'Cards').first);
      await t.pumpAndSettle();
      expect(find.text('Save changes'), findsNothing);

      await t.tap(find.widgetWithText(ChoiceChip, 'Tiles'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.patches, [
        {
          'posItemStyle': 'TILES',
          'posCategoryStyle': 'CHIPS',
          'posTextSize': 'NORMAL',
          'posImageSize': 'NORMAL',
        },
      ]);
      expect(find.text('Unsaved changes'), findsNothing);

      // Back to the original after saving tiles IS a change, and is written.
      await t.tap(find.text('Back to the original look'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.patches.last['posItemStyle'], 'CARDS');
      expect(find.text('Unsaved changes'), findsNothing);
    });

    testWidgets('Discard puts every field back', (t) async {
      await _pump(t, const StoreInfoSettingsPage());
      await t.enterText(_field('Store name'), 'Something else');
      await t.pumpAndSettle();
      expect(find.text('Unsaved changes'), findsOneWidget);

      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      expect(find.text('Crispy Crust'), findsOneWidget);
      expect(find.text('Something else'), findsNothing);
      expect(find.text('Unsaved changes'), findsNothing);
    });

    testWidgets('a manager sees only what they can use', (t) async {
      await _pump(t, const BillingSettingsPage(), role: UserRole.manager);
      expect(find.text('Billing & wallet'), findsOneWidget);
      expect(find.text('Payments'), findsNothing);
      expect(find.text('Payouts'), findsNothing);
      expect(find.text('Subscription & billing'), findsOneWidget);

      await _pump(t, const SecuritySettingsPage(), role: UserRole.manager);
      expect(find.text('Passwords'), findsNothing);
      expect(find.text('Audit log'), findsNothing);
      expect(find.text('App updates'), findsWidgets);

      await _pump(t, const StorefrontSettingsPage(), role: UserRole.manager);
      expect(find.text('Online ordering'), findsNothing);
      expect(find.text('Terms & refund policy'), findsNothing);
    });
  });

  group('Getting back to the menu', () {
    Future<void> pumpRouter(WidgetTester t, String start) async {
      _ignoreMissingFonts();
      _size(t, 1280, 1000);
      final router = GoRouter(
        initialLocation: start,
        routes: [
          GoRoute(path: '/settings', builder: (_, __) => const SettingsPage()),
          GoRoute(
            path: '/settings/tax',
            onExit: confirmLeaveSettingsArea,
            builder: (_, __) => const TaxSettingsPage(),
          ),
          GoRoute(
            path: '/settings/pos',
            onExit: confirmLeaveSettingsArea,
            builder: (_, __) => const PosSettingsPage(),
          ),
          GoRoute(
            path: '/settings/pos/design',
            onExit: confirmLeaveSettingsArea,
            builder: (_, __) => const PosDesignSettingsPage(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: _overrides(repo: _FakeRepo()),
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await t.pumpAndSettle();
    }

    testWidgets('a card opens its area, and Settings brings you back', (
      t,
    ) async {
      await pumpRouter(t, '/settings');
      await t.tap(find.text('Tax & currency'));
      await t.pumpAndSettle();
      expect(find.byType(TaxSettingsPage), findsOneWidget);

      await t.tap(find.byType(SettingsBackButton));
      await t.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('POS opens POS design, and Settings brings you back', (
      t,
    ) async {
      await pumpRouter(t, '/settings/pos');
      await t.tap(find.textContaining('Items as cards'));
      await t.pumpAndSettle();
      expect(find.byType(PosDesignSettingsPage), findsOneWidget);

      await t.tap(find.byType(SettingsBackButton));
      await t.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('leaving with unsaved changes asks first', (t) async {
      await pumpRouter(t, '/settings/tax');
      await t.enterText(_field('Tax rate (%)'), '9');
      await t.pumpAndSettle();

      await t.tap(find.byType(SettingsBackButton));
      await t.pumpAndSettle();
      expect(find.text('Discard your changes?'), findsOneWidget);

      await t.tap(find.text('Keep editing'));
      await t.pumpAndSettle();
      expect(find.byType(TaxSettingsPage), findsOneWidget);

      await t.tap(find.byType(SettingsBackButton));
      await t.pumpAndSettle();
      await t.tap(find.text('Discard changes'));
      await t.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
    });
  });

  group('New-order alerts', () {
    const alertsOn = {'posOnlineOrderSound': true};

    for (final width in [360.0, 1280.0]) {
      testWidgets('Banner or Pop-up fits at ${width.toInt()} px', (t) async {
        await _pump(t, const PosSettingsPage(),
            width: width, height: 4200, settings: alertsOn);
        expect(t.takeException(), isNull);
        expect(find.text('How the POS gets your attention'), findsOneWidget);
        expect(find.text('Banner'), findsOneWidget);
        expect(find.text('Pop-up'), findsOneWidget);
        expect(find.text('Keep reminding until someone accepts it'),
            findsOneWidget);
      });
    }

    testWidgets('choosing Pop-up saves it with the reminders switch', (t) async {
      final repo = _FakeRepo();
      await _pump(t, const PosSettingsPage(),
          repo: repo, height: 4200, settings: alertsOn);

      await t.tap(find.text('Pop-up'));
      await t.pumpAndSettle();
      await t.tap(find.text('Keep reminding until someone accepts it'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();

      expect(repo.patches.single['posOnlineOrderAlertStyle'], 'POPUP');
      expect(repo.patches.single['posOnlineOrderReminders'], isFalse);
      // Still the POS area's keys only.
      expect(repo.patches.single.containsKey('posItemStyle'), isFalse);
    });

    testWidgets('a shop that never chose sees the banner, reminders on',
        (t) async {
      final repo = _FakeRepo();
      await _pump(t, const PosSettingsPage(),
          repo: repo, height: 4200, settings: alertsOn);
      await t.tap(find.text('Offline mode'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await t.pumpAndSettle();
      expect(repo.patches.single['posOnlineOrderAlertStyle'], 'BANNER');
      expect(repo.patches.single['posOnlineOrderReminders'], isTrue);
    });

    testWidgets('alerts off hides the choices', (t) async {
      await _pump(t, const PosSettingsPage(), height: 4200);
      expect(find.text('Alert the till about new online orders'),
          findsOneWidget);
      expect(find.text('How the POS gets your attention'), findsNothing);
    });

    testWidgets('Preview opens the real pop-up with a sample order', (t) async {
      await _pump(t, const PosSettingsPage(),
          height: 4200, settings: {...alertsOn, 'posOnlineOrderAlertStyle': 'POPUP'});
      await t.tap(find.text('Preview the pop-up'));
      // The bell pulses forever, so no pumpAndSettle.
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('New online order'), findsOneWidget);
      expect(find.text('#123456'), findsOneWidget);
      await t.tap(find.text('View order'));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('#123456'), findsNothing);
    });
  });
}
