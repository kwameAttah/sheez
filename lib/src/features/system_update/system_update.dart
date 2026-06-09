/// Cross-platform facade for the in-app "Update now" action.
///
/// Web builds resolve to `system_update_web.dart` (real service-worker
/// handshake); everything else resolves to `system_update_stub.dart` (no-op).
/// Mirrors the conditional-import idiom used by `receipt_preview_*` /
/// `receipt_settings_page.dart`.
///
/// Exposes:
///   - `bool get isServiceWorkerSupported`
///   - `Future<UpdateOutcome> performUpdate()`
library;

export 'system_update_types.dart';
export 'system_update_stub.dart'
    if (dart.library.js_interop) 'system_update_web.dart';
