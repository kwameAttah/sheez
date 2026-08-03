import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/abandoned_checkouts/data/abandoned_checkouts_repository.dart';
import 'package:foodbase_mobile/src/features/abandoned_checkouts/presentation/abandoned_checkouts_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/abandoned_checkout.dart';
import 'package:foodbase_mobile/src/models/enums.dart';

/// ABANDONED CHECKOUTS — the recovery board for online orders the customer
/// chose to pay for online and never paid.
///
/// The things that must stay true, whichever view you are in:
///   - the board reads as money left on the table, not as a list of rows
///   - a card that the sweep already auto-cancelled is still shown and still
///     workable (that history is the entire product)
///   - accepting an unpaid order never pretends it was paid — the confirm step
///     has to say so, in money, before anything happens
///   - a pre-order can't be "sent to the POS", because it never appears there
///   - a viewer without `.manage` gets no actions at all
// No repository fake here: the board is injected through
// `abandonedCheckoutsProvider`, and what the WRITE path actually does to an
// order is pinned server-side by scripts/test-abandoned-checkouts.ts (54
// checks). These tests own the half that test can't see — what the screen
// tells the person about to press the button.

Map<String, dynamic> _card({
  required String number,
  required String stage,
  String name = 'Ama Mensah',
  String? phone = '+233200000001',
  double total = 100,
  bool autoCancelled = false,
  bool canSendToPos = true,
  String? note,
}) =>
    {
      'id': 'ord-$number',
      'orderNumber': number,
      'deliveryAddress': 'PICKUP',
      'channel': 'ONLINE',
      'status': 'PENDING',
      'subtotal': total,
      'deliveryFee': 0,
      'total': total,
      'paymentMethod': 'MOBILE_MONEY',
      'paymentStatus': 'PENDING',
      'createdAt': DateTime.now()
          .subtract(const Duration(days: 2))
          .toIso8601String(),
      'customer': {'id': 'c1', 'name': name, 'phone': phone},
      'items': [
        {
          'id': 'i1',
          'productId': 'p1',
          'productName': 'Jollof Rice',
          'quantity': 2,
          'unitPrice': total / 2,
          'total': total,
        },
      ],
      'recoveryStage': stage,
      'recoveryNote': note,
      'canSendToPos': canSendToPos,
      'autoCancelled': autoCancelled,
    };

AbandonedCheckoutBoard _board(List<Map<String, dynamic>> cards) =>
    AbandonedCheckoutBoard.fromJson({
      'orders': cards,
      'counts': {
        'NEW': cards.where((c) => c['recoveryStage'] == 'NEW').length,
        'CONTACTED': cards.where((c) => c['recoveryStage'] == 'CONTACTED').length,
        'CANCELLED': cards.where((c) => c['recoveryStage'] == 'CANCELLED').length,
      },
      'openValue': cards
          .where((c) => c['recoveryStage'] != 'CANCELLED')
          .fold<double>(0, (n, c) => n + (c['total'] as num).toDouble()),
    });

Widget _harness(
  AbandonedCheckoutBoard board, {
  Set<String> keys = const {
    'abandoned_checkouts.view',
    'abandoned_checkouts.manage'
  },
  BoardView view = BoardView.kanban,
  bool hideCancelled = false,
}) =>
    ProviderScope(
      overrides: [
        permissionsProvider
            .overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        abandonedCheckoutsProvider.overrideWith((_) async => board),
        abandonedBoardViewProvider.overrideWith((_) => view),
        abandonedHideCancelledProvider.overrideWith((_) => hideCancelled),
      ],
      child: const MaterialApp(home: Scaffold(body: AbandonedCheckoutsPage())),
    );

Future<void> _desktop(WidgetTester t) async {
  await t.binding.setSurfaceSize(const Size(1300, 950));
  addTearDown(() => t.binding.setSurfaceSize(null));
}

void main() {
  final threeCards = _board([
    _card(number: '#100001', stage: 'NEW', total: 100),
    _card(
      number: '#100002',
      stage: 'CONTACTED',
      total: 250,
      name: 'Kojo Boateng',
      note: 'Rang — will pay at 6',
      autoCancelled: true,
    ),
    _card(number: '#100003', stage: 'CANCELLED', total: 80, name: 'Yaa Asante'),
  ]);

  group('The board leads with the money', () {
    testWidgets('counts the orders and totals what is worth chasing',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards));
      await t.pumpAndSettle();

      expect(find.text('Abandoned checkouts'), findsOneWidget);
      expect(find.textContaining('3 orders never paid for'), findsOneWidget);
      // 100 + 250 chase-able; the written-off 80 is excluded.
      expect(find.text('₵350.00'), findsOneWidget);
      expect(find.textContaining('still worth chasing'), findsOneWidget);
    });

    testWidgets('says so plainly when there is nothing to chase', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(_board([])));
      await t.pumpAndSettle();

      expect(find.text('Nothing abandoned'), findsOneWidget);
      expect(find.textContaining('started paying online finished'), findsOneWidget);
    });
  });

  group('Kanban', () {
    testWidgets('lays the three stages out with their counts', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards));
      await t.pumpAndSettle();

      for (final label in ['New', 'Contacted', 'Cancelled']) {
        expect(find.text(label), findsOneWidget, reason: 'column $label');
      }
      expect(find.text('#100001'), findsOneWidget);
      expect(find.text('Ama Mensah'), findsOneWidget);
      expect(find.textContaining('2× Jollof Rice'), findsWidgets);
    });

    testWidgets('keeps a swept order on the board and says it was swept',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards));
      await t.pumpAndSettle();

      // The sweep cancelled the ORDER; the CARD stayed in Contacted where a
      // person left it. If this ever flips to Cancelled, the pipeline is
      // decoration.
      expect(find.text('#100002'), findsOneWidget);
      expect(find.text('Auto-cancelled'), findsOneWidget);
      expect(find.text('Rang — will pay at 6'), findsOneWidget);
    });
  });

  group('Table', () {
    testWidgets('shows the same orders as rows with their stage', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards, view: BoardView.table));
      await t.pumpAndSettle();

      expect(find.text('Order'), findsOneWidget);
      expect(find.text('Customer'), findsOneWidget);
      expect(find.text('Abandoned'), findsOneWidget);
      expect(find.text('#100001'), findsOneWidget);
      expect(find.text('#100002'), findsOneWidget);
      expect(find.text('#100003'), findsOneWidget);
      // Stage lives in a chip per row rather than in columns.
      expect(find.text('Contacted'), findsOneWidget);
      expect(find.text('Kojo Boateng'), findsOneWidget);
    });
  });

  group('Accepting an unpaid order', () {
    testWidgets('spells out that no money has been taken, and how much',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(
        _board([_card(number: '#100001', stage: 'NEW', total: 100)]),
      ));
      await t.pumpAndSettle();

      await t.tap(find.byIcon(Icons.more_vert_rounded).first);
      await t.pumpAndSettle();
      expect(find.text('Accept — send to POS'), findsOneWidget);

      await t.tap(find.text('Accept — send to POS'));
      await t.pumpAndSettle();

      expect(find.text('Send to the POS?'), findsOneWidget);
      expect(find.textContaining('has NOT been paid for'), findsOneWidget);
      expect(find.textContaining('collect the full amount'), findsOneWidget);
      expect(find.text('Amount to collect'), findsOneWidget);
      expect(find.text('₵100.00'), findsWidgets);
    });

    testWidgets('offers a pre-order visibility, never the register', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(
        _board([
          _card(number: '#100009', stage: 'NEW', canSendToPos: false),
        ]),
      ));
      await t.pumpAndSettle();

      await t.tap(find.byIcon(Icons.more_vert_rounded).first);
      await t.pumpAndSettle();

      // A pre-order never reaches the cashier, so the action must not claim it.
      expect(find.text('Accept — send to POS'), findsNothing);
      expect(find.text('Accept — make visible'), findsOneWidget);

      await t.tap(find.text('Accept — make visible'));
      await t.pumpAndSettle();
      expect(find.text('Make this order visible?'), findsOneWidget);
      expect(find.textContaining('Private Orders page'), findsOneWidget);
    });
  });

  group('Hiding cancelled', () {
    testWidgets('drops the whole column, cards and all', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards, hideCancelled: true));
      await t.pumpAndSettle();

      expect(find.text('Cancelled'), findsNothing, reason: 'the column');
      expect(find.text('#100003'), findsNothing, reason: 'its card');
      expect(find.text('Yaa Asante'), findsNothing);
      // The work still on the board is untouched.
      expect(find.text('New'), findsOneWidget);
      expect(find.text('Contacted'), findsOneWidget);
      expect(find.text('#100001'), findsOneWidget);
      expect(find.text('#100002'), findsOneWidget);
    });

    testWidgets('the toggle hides them, and the header stays honest',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards));
      await t.pumpAndSettle();
      expect(find.textContaining('3 orders never paid for'), findsOneWidget);

      await t.tap(find.text('Hide cancelled'));
      await t.pumpAndSettle();

      // The count follows what is on screen, and says where the rest went —
      // a page that silently drops rows is a page nobody trusts.
      expect(find.textContaining('2 orders never paid for'), findsOneWidget);
      expect(find.textContaining('1 cancelled hidden'), findsOneWidget);
      expect(find.text('#100003'), findsNothing);
    });

    testWidgets('never changes the money — a write-off was never chase-able',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards, hideCancelled: true));
      await t.pumpAndSettle();

      // Same ₵350.00 as the un-hidden board: openValue already excludes the
      // written-off 80. Hiding is a view, never an accounting change.
      expect(find.text('₵350.00'), findsOneWidget);
      expect(find.textContaining('still worth chasing'), findsOneWidget);
    });

    testWidgets('filters the table too', (t) async {
      await _desktop(t);
      await t.pumpWidget(
        _harness(threeCards, view: BoardView.table, hideCancelled: true),
      );
      await t.pumpAndSettle();

      expect(find.text('#100001'), findsOneWidget);
      expect(find.text('#100002'), findsOneWidget);
      expect(find.text('#100003'), findsNothing);
    });

    testWidgets('is not offered when there is nothing to hide', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(
        _board([_card(number: '#100001', stage: 'NEW')]),
      ));
      await t.pumpAndSettle();

      expect(find.text('Hide cancelled'), findsNothing);
    });

    testWidgets('a board that is entirely hidden says so, and offers the way back',
        (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(
        _board([_card(number: '#100003', stage: 'CANCELLED', total: 80)]),
        hideCancelled: true,
      ));
      await t.pumpAndSettle();

      // NOT "Nothing abandoned" — there is something, the cashier hid it.
      expect(find.text('Nothing abandoned'), findsNothing);
      expect(find.text('Nothing left to chase'), findsOneWidget);
      expect(find.textContaining('1 cancelled checkout is hidden'), findsOneWidget);

      await t.tap(find.text('Show them'));
      await t.pumpAndSettle();
      expect(find.text('#100003'), findsOneWidget);
    });

    testWidgets('the extra control still fits a phone header', (t) async {
      // The header now carries two controls. On a narrow screen they stack
      // under the title and wrap — an overflow here would paint stripes across
      // the top of the page.
      //
      // Deliberately a fixture with no AUTO-CANCELLED card: that chip's row
      // overflows a 300px column under the test font (which draws every glyph
      // as a square of the font size, so a 14-character chip measures ~3× its
      // real width). That is a measuring artifact of the harness, not this
      // header, and it would mask what this test is actually watching.
      await t.binding.setSurfaceSize(const Size(420, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_harness(_board([
        _card(number: '#100001', stage: 'NEW'),
        _card(number: '#100003', stage: 'CANCELLED', total: 80),
      ])));
      await t.pumpAndSettle();

      expect(t.takeException(), isNull);
      expect(find.text('Hide cancelled'), findsOneWidget);
      expect(find.text('Board'), findsOneWidget);
    });

    testWidgets('a card can still be cancelled with the column gone', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(threeCards, hideCancelled: true));
      await t.pumpAndSettle();

      // Hiding removes the drag target, so the menu is the only route left —
      // it has to stay open.
      await t.tap(find.byIcon(Icons.more_vert_rounded).first);
      await t.pumpAndSettle();
      expect(find.text('Move to Cancelled'), findsOneWidget);
    });
  });

  group('Permissions', () {
    testWidgets('a view-only role gets no actions', (t) async {
      await _desktop(t);
      await t.pumpWidget(_harness(
        threeCards,
        keys: const {'abandoned_checkouts.view'},
      ));
      await t.pumpAndSettle();

      // They can see what was lost; they cannot work it or release it.
      expect(find.text('#100001'), findsOneWidget);
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    });
  });

  group('Nav wiring', () {
    test('the destination is gated by the view permission', () {
      final withKey = visibleGroupsFor(
        UserRole.manager,
        {'abandoned_checkouts.view'},
      ).expand((g) => g.destinations).map((d) => d.path);
      expect(withKey, contains('/abandoned-checkouts'));

      final without =
          visibleGroupsFor(UserRole.manager, {'sales.view'})
              .expand((g) => g.destinations)
              .map((d) => d.path);
      expect(without, isNot(contains('/abandoned-checkouts')));
    });

    test('and disappears entirely when the tenant lacks the feature', () {
      // What app_shell does when abandonedCheckoutsEntitledProvider is false.
      final paths = visibleGroupsFor(
        UserRole.manager,
        {'abandoned_checkouts.view'},
        hiddenPaths: kAbandonedCheckoutsPaths,
      ).expand((g) => g.destinations).map((d) => d.path);
      expect(paths, isNot(contains('/abandoned-checkouts')));
    });
  });
}
