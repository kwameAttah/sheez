import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'system_update_types.dart';

// Web implementation of the "Update now" action. The companion service worker
// (scripts/offline_sw.js) no longer auto-activates new builds: a freshly
// deployed worker parks in the `waiting` state and serves nobody until told.
// This file performs the explicit hand-off — skipWaiting → controllerchange →
// reload — that moves THIS client onto the new build, gated upstream by the
// per-tenant rollout flag. See the plan/SW for why pinning needs this.

/// Message the SW listens for to promote a waiting worker (see offline_sw.js).
const _doUpdateMessage = 'FOODBASE_DO_UPDATE';

web.ServiceWorkerContainer? get _container {
  // `navigator.serviceWorker` is undefined in insecure contexts and on
  // browsers without SW support; probe before touching it.
  final nav = web.window.navigator as JSObject;
  if (!nav.has('serviceWorker')) return null;
  return web.window.navigator.serviceWorker;
}

bool get isServiceWorkerSupported => _container != null;

Future<UpdateOutcome> performUpdate() async {
  final container = _container;
  if (container == null) {
    // No SW → no pinning anyway; a plain reload pulls the freshly deployed build.
    web.window.location.reload();
    return UpdateOutcome.reloading;
  }

  // Arm a ONE-SHOT controllerchange → reload. Critical: armed only here (never
  // globally), so a pinned tenant never reloads just because some SW took
  // control. When our skipWaiting lands, the new worker claims clients →
  // controllerchange fires → we reload onto the new snapshot exactly once.
  var reloaded = false;
  late final JSFunction onControllerChange;
  onControllerChange = ((web.Event _) {
    if (reloaded) return;
    reloaded = true;
    web.window.location.reload();
  }).toJS;
  container.addEventListener('controllerchange', onControllerChange);

  void disarm() =>
      container.removeEventListener('controllerchange', onControllerChange);

  void activate(web.ServiceWorker worker) =>
      worker.postMessage({'type': _doUpdateMessage}.jsify());

  try {
    final reg = await container.getRegistration().toDart;
    if (reg == null) {
      // Container exists but nothing registered in scope yet → reload to boot
      // the freshly deployed build directly.
      web.window.location.reload();
      return UpdateOutcome.reloading;
    }

    // Fast path: the new worker is already downloaded and waiting.
    final waiting = reg.waiting;
    if (waiting != null) {
      activate(waiting);
      return UpdateOutcome.reloading;
    }

    // It's mid-install — wait for it to finish, then activate.
    final installing = reg.installing;
    if (installing != null) {
      if (await _whenInstalled(installing) && reg.waiting != null) {
        activate(reg.waiting!);
        return UpdateOutcome.reloading;
      }
    }

    // Nothing pending: force a check. Each deploy changes the SW bytes (a fresh
    // cache name is injected), so update() reliably discovers a new worker when
    // one is live.
    await reg.update().toDart;
    final freshlyInstalling = reg.installing;
    if (freshlyInstalling != null) {
      if (await _whenInstalled(freshlyInstalling) && reg.waiting != null) {
        activate(reg.waiting!);
        return UpdateOutcome.reloading;
      }
    }

    // No newer build materialised (already latest, or the check failed).
    disarm();
    return UpdateOutcome.notReady;
  } catch (_) {
    // Network/fetch failure → almost certainly offline. Don't reload.
    disarm();
    return UpdateOutcome.offline;
  }
}

// ---- Cross-reload "you just updated" marker --------------------------------
// The update applies via a full page reload, which tears down any in-app
// "Updating…" UI. We stash the version we're leaving FROM just before the
// reload so the next launch can confirm the result (updated vs. already latest)
// instead of going silent.

const _pendingKey = 'fb_update_from';

void setUpdatePending(String fromVersion) {
  try {
    web.window.localStorage.setItem(_pendingKey, fromVersion);
  } catch (_) {
    // localStorage can throw in private mode / blocked storage — non-fatal.
  }
}

void clearUpdatePending() {
  try {
    web.window.localStorage.removeItem(_pendingKey);
  } catch (_) {}
}

/// Reads AND clears the marker. Returns the version we updated *from* (so the
/// caller can tell "updated to vX" from "already on the latest"), or null.
String? takeUpdatePending() {
  try {
    final v = web.window.localStorage.getItem(_pendingKey);
    if (v != null) web.window.localStorage.removeItem(_pendingKey);
    return v;
  } catch (_) {
    return null;
  }
}

/// Resolves true once [worker] reaches `installed`/`activated`, false if it goes
/// `redundant` or a 10s safety timeout elapses.
Future<bool> _whenInstalled(web.ServiceWorker worker) {
  final state = worker.state;
  if (state == 'installed' || state == 'activated') return Future.value(true);

  final completer = Completer<bool>();
  late final JSFunction onStateChange;

  void finish(bool ok) {
    worker.removeEventListener('statechange', onStateChange);
    if (!completer.isCompleted) completer.complete(ok);
  }

  onStateChange = ((web.Event _) {
    final s = worker.state;
    if (s == 'installed' || s == 'activated') {
      finish(true);
    } else if (s == 'redundant') {
      finish(false);
    }
  }).toJS;
  worker.addEventListener('statechange', onStateChange);

  Timer(const Duration(seconds: 10), () {
    if (!completer.isCompleted) finish(false);
  });

  return completer.future;
}
