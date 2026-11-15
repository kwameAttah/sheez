// Settings → Meal programmes: the card on the Settings menu (only for a store
// with the module, and someone who may see it) and the area page that holds the
// check-in method and says where everything else the module needs stands.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_checkin.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/meal_programmes_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_page.dart';
import 'package:foodbase_mobile/src/features/sms/data/sms_repository.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/sms.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/models/user.dart';

class _SignedIn extends AuthController {
  _SignedIn(this.role);
  final UserRole role;
  @override
  Future<AuthState> build() async => AuthState(
        user: User(id: 'u1', email: 'owner@example.com', name: 'Owner', role: role, isActive: true),
        tenant: const TenantInfo(id: 't1', name: 'Sheez Cafeteria', slug: 'sheez'),
      );
}

SmsConfig _sms({String status = 'DISCONNECTED', String? number}) => SmsConfig(
      paystackGatewayEnabled: false,
      hasPaystackCredentials: false,
      onlinePaymentsReady: false,
      onlinePaymentsOwnKeys: false,
      minTopUpAmount: 0,
      isEnabled: false,
      whatsappStatus: status,
      whatsappConnectedNumber: number,
    );

const _all = {
  'meal_programmes.view',
  'meal_programmes.manage',
  'meal_programmes.serve',
  'meal_programmes.finance',
  'meal_programmes.approve',
};

Widget _page({
  Map<String, bool> flags = const {'meal_programmes': true, 'whatsapp_inbox': true},
  UserRole role = UserRole.owner,
  Set<String> keys = _all,
  bool isAdmin = true,
  SmsConfig? sms,
  CheckInMethod method = CheckInMethod.qr,
}) =>
    ProviderScope(
      overrides: [
        featureFlagsProvider.overrideWith((ref) async => flags),
        authControllerProvider.overrideWith(() => _SignedIn(role)),
        permissionsProvider.overrideWithValue(Permissions(isAdmin: isAdmin, keys: keys)),
        checkInMethodProvider.overrideWith((ref) async => method),
        smsConfigProvider.overrideWith((ref) async => sms ?? _sms()),
        rolePermissionsProvider.overrideWith((ref, role) async => switch (role) {
              'OWNER' => _all,
              'CASHIER' => {'meal_programmes.serve'},
              'MANAGER' => {'meal_programmes.view', 'meal_programmes.serve'},
              _ => <String>{},
            }),
      ],
      child: const MaterialApp(home: MealProgrammesSettingsPage()),
    );

Future<void> _pump(WidgetTester tester, Widget w, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(w);
  await tester.pumpAndSettle();
}

void main() {
  group('the Settings menu card', () {
    final s = StoreSettings.fromJson(const {'id': 'store', 'name': 'Sheez Cafeteria', 'currency': 'GHS', 'currencySymbol': 'GH₵', 'taxRate': 16, 'taxEnabled': true});

    test('is absent for a store without the module', () {
      final areas = settingsAreas(s, isAdmin: true);
      expect(areas.any((a) => a.path == '/settings/meal-programmes'), isFalse);
    });

    test('shows with the check-in method as its summary', () {
      final areas = settingsAreas(s, isAdmin: true, meals: true, mealCheckIn: CheckInMethod.qr.label);
      final card = areas.firstWhere((a) => a.path == '/settings/meal-programmes');
      expect(card.title, 'Meal programmes');
      expect(card.summary, 'Check-in: QR code.');
    });

    test('says nothing rather than guess while the method loads', () {
      final card = settingsAreas(s, isAdmin: true, meals: true).firstWhere((a) => a.path == '/settings/meal-programmes');
      expect(card.summary, isNull);
    });
  });

  group('the area page', () {
    for (final size in const [Size(360, 800), Size(1280, 900)]) {
      testWidgets('holds every section and fits at ${size.width.toInt()} px', (tester) async {
        await _pump(tester, _page(), size);
        expect(tester.takeException(), isNull);
        for (final t in ['How people check in', 'Who can use it', 'Payment slips by WhatsApp', 'In the books']) {
          await tester.scrollUntilVisible(find.text(t), 200, scrollable: find.byType(Scrollable).first);
          expect(find.text(t), findsOneWidget);
        }
        await tester.scrollUntilVisible(find.text('Prices, meal times and ordering'), 200,
            scrollable: find.byType(Scrollable).first);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the check-in method is chosen right here', (tester) async {
      await _pump(tester, _page(), const Size(1280, 900));
      expect(find.byKey(const Key('checkin-QR')), findsOneWidget);
      expect(find.text('In use'), findsOneWidget);
      expect(find.text('What to do next'), findsOneWidget);
    });

    testWidgets('an owner sees which roles hold each permission', (tester) async {
      await _pump(tester, _page(), const Size(1280, 900));
      await tester.scrollUntilVisible(find.byKey(const Key('mp-perm-meal_programmes.serve')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(
        tester.widget<Text>(find.byKey(const Key('mp-perm-meal_programmes.serve'))).data,
        'Given to: Owner, Manager, Cashier',
      );
      expect(tester.widget<Text>(find.byKey(const Key('mp-perm-meal_programmes.approve'))).data, 'Given to: Owner');
    });

    testWidgets('someone who is not an admin sees the permissions but not the role matrix', (tester) async {
      await _pump(tester, _page(role: UserRole.manager, isAdmin: false, keys: {'meal_programmes.view'}), const Size(1280, 900));
      expect(find.byKey(const Key('mp-perm-meal_programmes.serve')), findsNothing);
      await tester.scrollUntilVisible(find.text('Serve meals'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Serve meals'), findsOneWidget);
    });

    testWidgets('WhatsApp: says when no number is connected', (tester) async {
      await _pump(tester, _page(), const Size(1280, 900));
      await tester.scrollUntilVisible(find.text('No WhatsApp number connected'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('Chat is switched on'), findsOneWidget);
    });

    testWidgets('WhatsApp: shows the connected number', (tester) async {
      await _pump(tester, _page(sms: _sms(status: 'CONNECTED', number: '+233 59 277 6585')), const Size(1280, 900));
      await tester.scrollUntilVisible(find.text('WhatsApp connected: +233 59 277 6585'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('WhatsApp connected: +233 59 277 6585'), findsOneWidget);
    });

    testWidgets('Chat off and Accounting off are said plainly', (tester) async {
      await _pump(tester, _page(flags: const {'meal_programmes': true}), const Size(1280, 900));
      await tester.scrollUntilVisible(find.text('Accounting isn’t switched on for this store'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('Chat isn’t switched on for this store'), findsOneWidget);
      expect(find.text('Accounting isn’t switched on for this store'), findsOneWidget);
    });

    testWidgets('a store without the module gets a plain message, not the page', (tester) async {
      await _pump(tester, _page(flags: const {}), const Size(1280, 900));
      expect(find.text('Meal programmes isn’t switched on for this store'), findsOneWidget);
      expect(find.text('How people check in'), findsNothing);
    });
  });
}
