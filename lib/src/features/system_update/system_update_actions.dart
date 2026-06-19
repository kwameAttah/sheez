import 'package:flutter/material.dart';

import 'system_update.dart';

/// Runs the in-app "Update now" action and surfaces the result to the user.
///
/// Shared by every entry point that can trigger an update — the account menu,
/// Settings, the optional `UpdateBanner`, and the `MandatoryUpdateScreen` — so
/// the `performUpdate()` → outcome → SnackBar handling lives in one place.
///
/// On [UpdateOutcome.reloading] the page is about to reload; callers should keep
/// their spinner until it does. Every other outcome shows a SnackBar (and is
/// returned, so callers can clear their own busy state).
///
/// [notReadyMessage] tailors the "nothing to activate" case: a manual
/// "Check for updates" says "You're on the latest version.", whereas a prompt
/// that already advertised a release passes "No update found yet…".
Future<UpdateOutcome> runAppUpdate(
  BuildContext context, {
  String notReadyMessage = "You're on the latest version.",
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final outcome = await performUpdate();
  if (!context.mounted) return outcome;
  final msg = switch (outcome) {
    UpdateOutcome.reloading => '', // page is reloading — keep the spinner
    UpdateOutcome.notReady => notReadyMessage,
    UpdateOutcome.offline => "Couldn't update — you appear to be offline.",
    UpdateOutcome.unsupported => 'Updates are not supported on this device.',
  };
  if (msg.isNotEmpty) {
    messenger.showSnackBar(SnackBar(content: Text(msg)));
  }
  return outcome;
}
