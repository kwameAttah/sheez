import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Locks the PWA orientation by device class. Uses the generic `'portrait'` /
/// `'landscape'` lock types (not the `*-primary` variants) so the device may
/// sit in either of its two matching orientations.
void applyOrientationLock({required bool isTablet}) {
  try {
    final type = isTablet ? 'portrait' : 'landscape';
    // lock() returns a Promise that rejects when the app isn't installed /
    // standalone (e.g. a normal browser tab) or the API is unsupported —
    // swallow it.
    web.window.screen.orientation.lock(type).toDart.then(
      (_) {},
      onError: (Object _) {},
    );
  } catch (_) {
    // Screen Orientation API missing on very old browsers.
  }
}
