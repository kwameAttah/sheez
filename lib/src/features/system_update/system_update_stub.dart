import 'system_update_types.dart';

/// Native / non-web stub. The staged "Update now" flow is web-only (the user
/// opted into web/PWA only); native builds update through the app store.
/// Exists so the conditional import in `system_update.dart` resolves to a real
/// symbol off the web. Mirrors `receipt_preview_stub.dart`.

bool get isServiceWorkerSupported => false;

Future<UpdateOutcome> performUpdate({
  void Function(UpdateProgress)? onProgress,
}) async => UpdateOutcome.unsupported;

// No-op markers off the web (native updates through the app store).
void setUpdatePending(String fromVersion) {}
void clearUpdatePending() {}
String? takeUpdatePending() => null;
