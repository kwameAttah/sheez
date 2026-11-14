import 'screen_wake_lock.dart';

/// Native builds: a no-op. The Android terminal build keeps its own display
/// settings, and pulling in a wakelock plugin for it is not worth a dependency.
class _NoopWakeLock implements ScreenWakeLock {
  @override
  void enable() {}

  @override
  void disable() {}
}

ScreenWakeLock createScreenWakeLock() => _NoopWakeLock();
