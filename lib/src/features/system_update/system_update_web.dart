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

/// Message the installing SW sends as it precaches the build, one per file:
/// `{ type, done, total }`. The only real progress signal in the handshake —
/// every other step is a state transition with no measurable size.
const _progressMessage = 'FOODBASE_PRECACHE_PROGRESS';

/// How long "Restarting…" stays up before the reload actually fires.
///
/// On a warm cache the whole handshake can finish inside a frame, and a
/// fullscreen that flashes and vanishes reads as a crash, not an update. This
/// buys the last stage enough time to be seen. It delays nothing real — the new
/// build is already installed and claimed by the time it runs.
const _restartHold = Duration(milliseconds: 750);

web.ServiceWorkerContainer? get _container {
  // `navigator.serviceWorker` is undefined in insecure contexts and on
  // browsers without SW support; probe before touching it.
  final nav = web.window.navigator as JSObject;
  if (!nav.has('serviceWorker')) return null;
  return web.window.navigator.serviceWorker;
}

bool get isServiceWorkerSupported => _container != null;

/// [onProgress] receives every real stage transition, plus the installing
/// worker's live file counts while it downloads the build. Optional: callers that
/// only need the outcome (the account menu's silent path) can ignore it.
Future<UpdateOutcome> performUpdate({
  void Function(UpdateProgress)? onProgress,
}) async {
  void emit(UpdateStage stage, {int done = 0, int total = 0}) =>
      onProgress?.call(UpdateProgress(stage, done: done, total: total));

  final container = _container;
  if (container == null) {
    // No SW → no pinning anyway; a plain reload pulls the freshly deployed build.
    emit(UpdateStage.restarting);
    Timer(_restartHold, () => web.window.location.reload());
    return UpdateOutcome.reloading;
  }

  emit(UpdateStage.checking);

  // The installing worker reports each file as it caches it. Listen BEFORE
  // kicking the install off, or the early files are missed and the bar jumps.
  late final JSFunction onMessage;
  onMessage = ((web.Event e) {
    // `data` can be anything any worker in scope posts — dartify() + a type test
    // is what keeps a stray message from throwing in here.
    final data = (e as web.MessageEvent).data?.dartify();
    if (data is! Map || data['type'] != _progressMessage) return;
    final done = (data['done'] as num?)?.toInt() ?? 0;
    final total = (data['total'] as num?)?.toInt() ?? 0;
    emit(UpdateStage.downloading, done: done, total: total);
  }).toJS;
  container.addEventListener('message', onMessage);

  // Arm a ONE-SHOT controllerchange → reload. Critical: armed only here (never
  // globally), so a pinned tenant never reloads just because some SW took
  // control. When our skipWaiting lands, the new worker claims clients →
  // controllerchange fires → we reload onto the new snapshot exactly once.
  var reloaded = false;
  late final JSFunction onControllerChange;
  onControllerChange = ((web.Event _) {
    if (reloaded) return;
    reloaded = true;
    emit(UpdateStage.restarting);
    Timer(_restartHold, () => web.window.location.reload());
  }).toJS;
  container.addEventListener('controllerchange', onControllerChange);

  // Only on the paths that DON'T reload — the listeners must stay armed through
  // the hand-off, or we'd tear down the very events we're waiting on.
  void disarm() {
    container.removeEventListener('controllerchange', onControllerChange);
    container.removeEventListener('message', onMessage);
  }

  void activate(web.ServiceWorker worker) {
    emit(UpdateStage.applying);
    worker.postMessage({'type': _doUpdateMessage}.jsify());
  }

  try {
    final reg = await container.getRegistration().toDart;
    if (reg == null) {
      // Container exists but nothing registered in scope yet → reload to boot
      // the freshly deployed build directly.
      emit(UpdateStage.restarting);
      Timer(_restartHold, () => web.window.location.reload());
      return UpdateOutcome.reloading;
    }

    // Fast path: the new worker is already downloaded and waiting. Nothing to
    // download, so no counts to report — jump straight to the hand-off.
    final waiting = reg.waiting;
    if (waiting != null) {
      emit(UpdateStage.installing);
      activate(waiting);
      return UpdateOutcome.reloading;
    }

    // It's mid-install — wait for it to finish, then activate.
    final installing = reg.installing;
    if (installing != null) {
      emit(UpdateStage.downloading);
      if (await _whenInstalled(installing) && reg.waiting != null) {
        emit(UpdateStage.installing);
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
      emit(UpdateStage.downloading);
      if (await _whenInstalled(freshlyInstalling) && reg.waiting != null) {
        emit(UpdateStage.installing);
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
