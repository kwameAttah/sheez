import 'package:flutter/material.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';

/// The server's machine-readable refusal when an online order is closed at the
/// register while its kitchen ticket is still New or Preparing. Mirrors
/// `KITCHEN_NOT_READY` in `server/src/lib/kitchen-gate.ts`.
const kKitchenNotReadyCode = 'KITCHEN_NOT_READY';

/// True when [e] is that refusal — the one API error the register answers with a
/// question instead of a dead-end message.
bool isKitchenNotReady(ApiException e) => e.code == kKitchenNotReadyCode;

/// Ask the cashier whether to close an order the kitchen hasn't finished.
///
/// Closing an online order force-clears its kitchen ticket to Served, so doing it
/// while the ticket is live wipes the order off the only screen that can cook it
/// — the order reaches "delivered" having never been made. That is legitimate at
/// a counter (a drink, a shop whose kitchen works off paper) and a mistake in a
/// kitchen-run shop, and only the person standing there can tell the difference.
/// So this asks rather than blocking, and the answer travels back as
/// `closeUnfinishedKitchen`.
///
/// [message] is the server's own wording ("The kitchen hasn't started this order
/// yet." / "…is still preparing…"), so the dialog names the actual stage without
/// this layer having to re-derive it.
Future<bool> confirmCloseUnfinishedKitchen(
  BuildContext context, {
  required String message,
  required String orderNumber,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Close without the kitchen?'),
      content: Text(
        '$message\n\nClosing $orderNumber now takes it off the kitchen display, '
        'so nobody will cook it. Only do this if the food has already been '
        'handed over.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Leave it open'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Close anyway'),
        ),
      ],
    ),
  );
  return ok == true;
}
