import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/kitchen_not_ready_dialog.dart';

/// Closing an online order at the register force-clears its kitchen ticket to
/// Served. Doing that while the ticket is still New or Preparing takes the order
/// off the only screen that can cook it — which is how a real order (#466560)
/// went straight from "payment taken" to "delivered" with the kitchen never
/// having touched it.
///
/// The server now refuses that close with `KITCHEN_NOT_READY` and the register
/// answers by ASKING. These pin the asking half: the code the client recognises,
/// and a dialog that says what closing actually costs. The refusal itself, and
/// that an acknowledged close still goes through, are pinned server-side in
/// `server/scripts/test-kitchen-gate.ts`.
void main() {
  /// Opens the confirm on a bare screen and settles it, handing back the pending
  /// answer so a test can act on the dialog and then assert what it returned.
  Future<Future<bool>> openConfirm(WidgetTester t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox.shrink();
      }),
    ));
    final answer = confirmCloseUnfinishedKitchen(
      ctx,
      message: "The kitchen hasn't started this order yet.",
      orderNumber: '#466560',
    );
    await t.pumpAndSettle();
    return answer;
  }

  group('the KITCHEN_NOT_READY refusal', () {
    test('is recognised by its code, not its wording', () {
      expect(
        isKitchenNotReady(ApiException('anything at all',
            statusCode: 409, code: 'KITCHEN_NOT_READY')),
        isTrue,
      );
      // A message that merely mentions the kitchen is NOT this refusal — the
      // register must not offer "close anyway" for an unrelated 409.
      expect(
        isKitchenNotReady(ApiException('The kitchen is closed', statusCode: 409)),
        isFalse,
      );
      expect(
        isKitchenNotReady(ApiException('Order already settled',
            statusCode: 409, code: 'SOMETHING_ELSE')),
        isFalse,
      );
    });

    test('carries the same code string the server sends', () {
      // Mirrors `KITCHEN_NOT_READY` in server/src/lib/kitchen-gate.ts. If one
      // side is renamed the register silently stops asking and starts showing a
      // dead-end error, so the literal is pinned here.
      expect(kKitchenNotReadyCode, 'KITCHEN_NOT_READY');
    });
  });

  group('the confirm', () {
    testWidgets('names the order and says nobody will cook it', (t) async {
      final answer = await openConfirm(t);

      expect(find.text('Close without the kitchen?'), findsOneWidget);
      // The server's own wording, so the dialog names the actual stage.
      expect(
        find.textContaining("The kitchen hasn't started this order yet."),
        findsOneWidget,
      );
      expect(find.textContaining('#466560'), findsOneWidget);
      expect(find.textContaining('nobody will cook it'), findsOneWidget);

      // Both ways out are offered, and neither is the default-looking one.
      expect(find.text('Leave it open'), findsOneWidget);
      expect(find.text('Close anyway'), findsOneWidget);

      await t.tap(find.text('Leave it open'));
      await t.pumpAndSettle();
      expect(await answer, isFalse);
    });

    testWidgets('dismissing it is a no, not a yes', (t) async {
      final answer = await openConfirm(t);

      // Tapping the barrier is how a dialog is dismissed by accident. It must
      // never read as consent to close an uncooked order.
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      expect(await answer, isFalse);
    });

    testWidgets('"Close anyway" is the only yes', (t) async {
      final answer = await openConfirm(t);

      await t.tap(find.text('Close anyway'));
      await t.pumpAndSettle();
      expect(await answer, isTrue);
    });
  });
}
