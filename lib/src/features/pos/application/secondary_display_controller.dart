/// Drives a customer-facing secondary display (dual-screen POS terminal).
///
/// Conditional-import seam (same idiom as `core/web/orientation_lock.dart`):
/// web/desktop get the no-op stub; native (`dart.library.io`) gets the Android
/// implementation. The public surface is identical in both files.
///
/// The actual second screen is an Android *secondary display* reachable only via
/// the native `Presentation` API — so the live wiring lives behind the `_io`
/// implementation and only activates on the Android terminal build with a
/// connected second screen. Everywhere else `isSupported` is false and every
/// method is a cheap no-op.
library;

export 'secondary_display_controller_stub.dart'
    if (dart.library.io) 'secondary_display_controller_io.dart';
