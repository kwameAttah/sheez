/// Locks the PWA screen orientation by device class: tablets → portrait,
/// phones → landscape.
///
/// On non-web this is a no-op (there are no native platforms today). On web it
/// only takes effect in an installed / standalone (or fullscreen) PWA — in a
/// normal browser tab the Screen Orientation API rejects `lock()`, which we
/// swallow so the app degrades gracefully.
library;

export 'orientation_lock_io.dart'
    if (dart.library.js_interop) 'orientation_lock_web.dart';
