export 'screen_wake_lock_io.dart'
    if (dart.library.html) 'screen_wake_lock_web.dart' show createScreenWakeLock;

/// Keeps the device screen on while [enable]d.
///
/// Why: on an Android tablet, Chrome freezes a page whose screen has gone to
/// sleep — its timers stop, so the POS stops asking for new online orders and
/// cannot play the new-order alert. A till that dozes off between customers
/// therefore misses every order placed meanwhile (the cause of several of
/// Crispy Crust's 10–17 minute waits, 2026-11). The web build holds a Screen
/// Wake Lock while the POS is open; the browser drops it whenever the page is
/// hidden, so it is taken again each time the page comes back.
///
/// Best effort by design: an unsupported browser, an insecure origin or a
/// refusal (battery saver) leaves the screen behaving as it always did.
abstract class ScreenWakeLock {
  /// Keep the screen on until [disable].
  void enable();

  /// Let the screen sleep again.
  void disable();
}
