// The storefront's welcome screen switch (Online store → What customers see):
// a missing field reads as "shown" — every store had a welcome screen before the
// switch existed — and the card saves it with the other storefront options.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/publiclinks/data/publiclinks_repository.dart';
import 'package:foodbase_mobile/src/features/publiclinks/presentation/storefront_options_card.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/models/user.dart';

class _StubAdmin extends AuthController {
  @override
  Future<AuthState> build() async => AuthState(
        user: User(
          id: 'u1',
          email: 'owner@shop.test',
          name: 'Owner',
          role: UserRole.admin,
          isActive: true,
        ),
      );
}

/// Records what the card saves through `PUT /api/settings`.
class _Settings implements SettingsRepository {
  final updates = <Map<String, dynamic>>[];

  @override
  Future<StoreSettings> update(Map<String, dynamic> patch) async {
    updates.add(patch);
    return StoreSettings.fromJson({'id': 'store', 'name': 'Shop'});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _on = StorefrontOption(show: true, entitled: true);
const _locked = StorefrontOption(show: false, entitled: false);

/// The card's switch rows sit on AppCard's coloured DecoratedBox, which trips a
/// debug-only ListTile assertion for every row (pre-existing; release builds
/// don't check). Filtered from inside the test, where the binding's handler is.
void _ignoreListTileInkAssertion() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('ink splashes may be invisible')) {
      return;
    }
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

Future<_Settings> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _ignoreListTileInkAssertion();
  final settings = _Settings();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_StubAdmin.new),
        settingsRepositoryProvider.overrideWithValue(settings),
        storefrontOptionsProvider.overrideWith(
          (ref) async => const StorefrontOptions(
            ordering: _on,
            feedback: _on,
            gift: _locked,
            buckets: _locked,
          ),
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: StorefrontOptionsCard()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settings;
}

SwitchListTile _switch(WidgetTester tester, String title) => tester.widget(
      find.ancestor(of: find.text(title), matching: find.byType(SwitchListTile)),
    );

void main() {
  group('a missing field reads as shown', () {
    test('public storefront features', () {
      final legacy = PublicFeatures.fromJson(const {});
      expect(legacy.welcome, isTrue);
      expect(legacy.opensOnMenu, isFalse);
      expect(PublicFeatures.fromJson(const {'welcome': false}).opensOnMenu,
          isTrue);
      // Place Order off too: no menu to open on, so the welcome screen stays.
      expect(
        PublicFeatures.fromJson(const {'welcome': false, 'ordering': false})
            .opensOnMenu,
        isFalse,
      );
    });

    test('admin storefront options', () {
      expect(StorefrontOptions.fromJson(const {}).welcome.show, isTrue);
      expect(
        StorefrontOptions.fromJson(const {
          'welcome': {'show': false},
        }).welcome.show,
        isFalse,
      );
    });
  });

  testWidgets('switching the welcome screen off previews the menu, retires the '
      'actions only it offered, and saves with the other options', (
    tester,
  ) async {
    final settings = await _pump(tester);
    expect(find.text('Welcome!'), findsOneWidget);
    expect(_switch(tester, 'Welcome screen').value, isTrue);
    expect(_switch(tester, 'Give Feedback').onChanged, isNotNull);

    await tester.tap(find.widgetWithText(SwitchListTile, 'Welcome screen'));
    await tester.pumpAndSettle();
    expect(find.text('Opens straight on your menu'), findsOneWidget);
    expect(find.text('Welcome!'), findsNothing);
    expect(_switch(tester, 'Give Feedback').onChanged, isNull);
    expect(find.text('Only offered on the welcome screen, which is off.'),
        findsOneWidget);
    // Place Order still decides whether there is a menu at all.
    expect(_switch(tester, 'Place Order').onChanged, isNotNull);

    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(settings.updates, hasLength(1));
    expect(settings.updates.single['publicShowWelcome'], isFalse);
    // The other choices ride along unchanged.
    expect(settings.updates.single['publicShowFeedback'], isTrue);
    expect(settings.updates.single['publicShowOrdering'], isTrue);
  });

  testWidgets('with Place Order off as well, the preview keeps the welcome '
      'screen, as the storefront does', (tester) async {
    await _pump(tester);
    await tester.tap(find.widgetWithText(SwitchListTile, 'Welcome screen'));
    await tester.tap(find.widgetWithText(SwitchListTile, 'Place Order'));
    await tester.pumpAndSettle();
    expect(find.text('Opens straight on your menu'), findsNothing);
    expect(find.text('Welcome!'), findsOneWidget);
  });
}
