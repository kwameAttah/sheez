import 'customer_display_snapshot.dart';

/// No-op customer-display controller for platforms without a native secondary
/// display (web, desktop). [isSupported] is false, so callers skip all work.
class SecondaryDisplayController {
  SecondaryDisplayController();

  /// Whether this platform can drive a customer-facing secondary screen.
  bool get isSupported => false;

  /// Start the secondary display (if a second screen is present) and push the
  /// initial [snapshot]. Idempotent. No-op on unsupported platforms.
  void ensureRunning(CustomerDisplaySnapshot snapshot) {}

  /// Push an updated snapshot to the customer display. No-op here.
  void push(CustomerDisplaySnapshot snapshot) {}

  /// Hide/stop the secondary display (e.g. the setting was turned off).
  void stop() {}

  void dispose() {}
}
