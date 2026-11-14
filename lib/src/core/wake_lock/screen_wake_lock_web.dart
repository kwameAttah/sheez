import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'screen_wake_lock.dart';

/// Web: the Screen Wake Lock API (Chrome 84+, Safari 16.4+).
class _WebWakeLock implements ScreenWakeLock {
  bool _wanted = false;
  bool _requesting = false;
  web.WakeLockSentinel? _sentinel;
  JSFunction? _onVisibility;

  @override
  void enable() {
    if (_wanted) return;
    _wanted = true;
    // The browser releases the lock whenever the page is hidden (another app,
    // screen off by the power button). Take it again when the page is back.
    // A JS callback may not return a Future (dart2js refuses to compile it).
    _onVisibility = ((web.Event _) {
      _acquire();
    }).toJS;
    web.document.addEventListener('visibilitychange', _onVisibility);
    _acquire();
  }

  @override
  void disable() {
    _wanted = false;
    final listener = _onVisibility;
    if (listener != null) {
      web.document.removeEventListener('visibilitychange', listener);
      _onVisibility = null;
    }
    final sentinel = _sentinel;
    _sentinel = null;
    if (sentinel != null) {
      sentinel.release().toDart.catchError((Object _) => null);
    }
  }

  Future<void> _acquire() async {
    if (!_wanted || _requesting || _sentinel != null) return;
    if (web.document.visibilityState != 'visible') return;
    final navigator = web.window.navigator;
    if (!(navigator as JSObject).has('wakeLock')) return;
    _requesting = true;
    try {
      final sentinel = await navigator.wakeLock.request('screen').toDart;
      if (!_wanted) {
        sentinel.release().toDart.catchError((Object _) => null);
        return;
      }
      _sentinel = sentinel;
      sentinel.onrelease = ((web.Event _) {
        if (identical(_sentinel, sentinel)) _sentinel = null;
      }).toJS;
    } catch (_) {
      // Refused (battery saver, not allowed): the screen sleeps as before.
    } finally {
      _requesting = false;
    }
  }
}

ScreenWakeLock createScreenWakeLock() => _WebWakeLock();
