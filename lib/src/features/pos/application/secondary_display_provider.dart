import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'secondary_display_controller.dart';

/// App-wide singleton for the customer-facing secondary display. Resolves to the
/// native (Android) implementation or the no-op stub via conditional import.
/// Held as a provider so the native display connection persists across POS
/// rebuilds and is torn down on dispose.
final secondaryDisplayControllerProvider =
    Provider<SecondaryDisplayController>((ref) {
  final controller = SecondaryDisplayController();
  ref.onDispose(controller.dispose);
  return controller;
});
