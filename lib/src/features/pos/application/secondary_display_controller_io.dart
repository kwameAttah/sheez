import 'dart:convert';

import 'customer_display_snapshot.dart';

/// Native (Android) customer-display controller.
///
/// IMPLEMENTATION STATUS: transport seam. The cart→snapshot pipeline and the
/// POS wiring are complete and already call this controller. What remains —
/// done together with the Android build milestone (it cannot run until the
/// `android/` runner + Firebase Android app exist) — is connecting the two
/// plugin calls below. When that lands, flip [isSupported] to detect a real
/// secondary display.
///
/// Recipe (using `presentation_displays`, the chosen plugin — isolate it to
/// this one file so swapping plugins for a different terminal stays a 1-file
/// change):
///   final _manager = DisplayManager();
///   // start():
///   final displays = await _manager.getDisplays();          // displays[1] = customer screen
///   if (displays != null && displays.length > 1) {
///     await _manager.showSecondaryDisplay(
///       displayId: displays[1].displayId!, routerName: 'customerDisplay');
///     _running = true;
///   }
///   // push(): _manager.transferDataToPresentation(jsonEncode(snapshot.toJson()));
/// The secondary engine is `secondaryDisplayMain()` (see secondary_display_main.dart),
/// which renders a `SecondaryDisplay(callback: ...)` decoding that same JSON.
class SecondaryDisplayController {
  SecondaryDisplayController();

  bool _running = false;

  /// Flip to a real check (e.g. `Platform.isAndroid` + a detected second
  /// display) once the plugin is wired. Until then this stays false so the
  /// controller is an inert no-op even on Android.
  bool get isSupported => false;

  void ensureRunning(CustomerDisplaySnapshot snapshot) {
    if (!isSupported || _running) return;
    _running = true;
    // start the secondary display, then push the initial snapshot
    push(snapshot);
  }

  void push(CustomerDisplaySnapshot snapshot) {
    if (!isSupported || !_running) return;
    final _ = jsonEncode(snapshot.toJson()); // → transferDataToPresentation(...)
  }

  void stop() {
    if (!_running) return;
    _running = false;
    // hide the secondary presentation
  }

  void dispose() {
    stop();
  }
}
