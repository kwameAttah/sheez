import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/application/cart_controller.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/pos_page.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';
import 'package:foodbase_mobile/src/models/product.dart';
import 'package:foodbase_mobile/src/models/session.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:google_fonts/google_fonts.dart';

/// Once an online order is accepted onto the register, the cashier works from
/// the register's cart, so that is where the options the customer chose and
/// the note they wrote have to be. Before this the cart showed the dish name
/// only, and two plates of one dish with different options merged into one
/// line at the first plate's price. The cart math is pinned in
/// `online_order_register_test.dart`; this pins what the cashier SEES.

const _jollofName = 'Jollof rice with grilled chicken and extra shito';

final _jollof = Product(
  id: 'p1',
  name: _jollofName,
  costPrice: 0,
  sellingPrice: 50,
  quantity: 20,
  minStock: 0,
  isActive: true,
);

final _session = POSSession.fromJson(const {
  'id': 's1',
  'sessionNumber': '20261204-001',
  'status': 'OPEN',
  'openedAt': '2026-12-04T08:00:00Z',
  'openingCash': 0,
  'openedById': 'u1',
});

DeliveryOrder _order() => DeliveryOrder.fromJson({
      'id': 'order-1',
      'orderNumber': '#286490',
      'deliveryAddress': 'Agbogba',
      'orderType': 'DELIVERY',
      'channel': 'ONLINE',
      'status': 'PENDING',
      'subtotal': 115,
      'deliveryFee': 0,
      'tax': 0,
      'total': 115,
      'paymentMethod': 'CASH',
      'paymentStatus': 'PENDING',
      'createdAt': '2026-12-04T12:40:00.000Z',
      'customer': {'id': 'c1', 'name': 'Ama', 'phone': '0240000000'},
      'items': [
        {
          'id': 'i1',
          'productId': 'p1',
          'productName': _jollofName,
          'quantity': 1,
          'unitPrice': 50,
          'total': 50,
        },
        {
          'id': 'i2',
          'productId': 'p1',
          'productName': _jollofName,
          'quantity': 1,
          'unitPrice': 65,
          'total': 65,
          'notes': 'No pepper please, and pack the shito separately in a '
              'small bowl because my son does not eat it',
          'modifiers': [
            {'groupName': 'Extras', 'modifierName': 'Extra grilled chicken thigh'},
            {'groupName': 'Sides', 'modifierName': 'Fried plantain (kelewele)'},
          ],
        },
      ],
    });

/// google_fonts reports the (deliberately) missing font files; those are not
/// what is under test.
void _ignoreMissingFonts() {
  final binding = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.exceptionAsString();
    if (text.contains('GoogleFonts') || text.contains('google_fonts')) return;
    binding?.call(details);
  };
  addTearDown(() => FlutterError.onError = binding);
}

Future<ProviderContainer> _pumpCart(WidgetTester tester, double width) async {
  _ignoreMissingFonts();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.reset);

  final container = ProviderContainer(overrides: [
    storeSettingsProvider.overrideWith(
        (ref) async => StoreSettings.fromJson(const {'id': 'store'})),
    posCatalogProvider.overrideWith((ref) async => [_jollof]),
  ]);
  addTearDown(container.dispose);
  container
      .read(cartControllerProvider.notifier)
      .openOnlineOrder(_order(), [_jollof]);

  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(home: Scaffold(body: CartPanel(session: _session))),
  ));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  // 560 is the narrowest the panel's own header (with Reset and Clear) and
  // order banner fit in the test's square-glyph font (every glyph as wide as
  // it is tall); in the real fonts they fit a phone. The long name, options
  // and note still have to wrap here, so the new rows are exercised either way.
  for (final width in [560.0, 1280.0]) {
    testWidgets('each plate shows its own options and note (${width.toInt()} px)',
        (tester) async {
      await _pumpCart(tester, width);

      // Two plates of the same dish, not one merged line.
      expect(find.text(_jollofName), findsNWidgets(2));
      expect(find.text('+ Extra grilled chicken thigh'), findsOneWidget);
      expect(find.text('+ Fried plantain (kelewele)'), findsOneWidget);
      expect(find.textContaining('No pepper please'), findsOneWidget);
      expect(find.byIcon(Icons.sticky_note_2_outlined), findsOneWidget);
      // Flutter fails the test on any overflow, so long text must wrap.
    });
  }

  testWidgets('+ grows the plate it is on, and keeps its options',
      (tester) async {
    final container = await _pumpCart(tester, 560);

    // The second row's + is the plate with options.
    await tester.tap(find.byIcon(Icons.add_rounded).at(1));
    await tester.pumpAndSettle();

    final lines = container.read(cartControllerProvider).lines;
    expect([for (final l in lines) l.quantity], [1, 2]);
    expect(lines[1].modifierNames, hasLength(2));
    expect(find.text('+ Extra grilled chicken thigh'), findsOneWidget);
  });

  testWidgets('a plain plate shows no option or note rows', (tester) async {
    final container = await _pumpCart(tester, 560);

    // Take the plate with options off; the plain one is all that is left.
    container
        .read(cartControllerProvider.notifier)
        .remove(container.read(cartControllerProvider).lines[1].key);
    await tester.pumpAndSettle();

    expect(find.text(_jollofName), findsOneWidget);
    expect(find.textContaining('+ '), findsNothing);
    expect(find.byIcon(Icons.sticky_note_2_outlined), findsNothing);
  });
}
