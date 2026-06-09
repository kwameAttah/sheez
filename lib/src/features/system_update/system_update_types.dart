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
