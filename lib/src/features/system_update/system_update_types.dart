/// Result of attempting an in-app "Update now" action.
enum UpdateOutcome {
  /// The new build is activating; the page will reload momentarily.
  reloading,

  /// Couldn't reach the network to fetch the new build (offline / fetch error).
  offline,

  /// Online, but no newer build was found to activate yet — retry later.
  notReady,

  /// Service workers aren't available (native build, or unsupported browser).
  unsupported,
}

/// A step in the service-worker handshake, so the updating screen can narrate
/// what is actually happening instead of spinning in silence.
///
/// These are real transitions, not a script: each is emitted when the worker
/// genuinely reaches that state (see `system_update_web.dart`).
enum UpdateStage {
  /// Asking the service worker whether a newer build exists.
  checking,

  /// The new worker is installing — downloading and caching the build. The ONLY
  /// stage that does a measurable amount of work, and so the only one that can
  /// honestly show a determinate bar.
  downloading,

  /// Download finished. The worker is parked in `waiting`, ready to take over.
  installing,

  /// `skipWaiting` posted — the new build is claiming this client.
  applying,

  /// `controllerchange` fired — the page is about to reload onto the new build.
  restarting,
}

/// Live progress of an update in flight.
///
/// [done] / [total] are REAL file counts reported by the installing service
/// worker as it precaches the build (`scripts/offline_sw.js`), not a synthetic
/// timer. They stay 0 until the worker starts reporting — which is exactly what
/// a null [fraction] means: show an indeterminate bar rather than invent a
/// number.
class UpdateProgress {
  const UpdateProgress(this.stage, {this.done = 0, this.total = 0});

  final UpdateStage stage;
  final int done;
  final int total;

  /// 0..1 once the worker is reporting real counts; null = indeterminate.
  double? get fraction =>
      total > 0 ? (done / total).clamp(0.0, 1.0).toDouble() : null;
}
