#!/usr/bin/env bash
# Build the Flutter web app for deploy, with everything the staged "Update now"
# rollout needs:
#   1. Injects APP_VERSION (read from pubspec `version:`) via --dart-define, so
#      the app can report its running version to GET /api/app/update-status.
#   2. Installs the offline-first + version-pinning service worker.
#
# Forgetting the --dart-define is the easy mistake this script prevents: without
# it the app reports 0.0.0 and would nag to update against any real release.
#
# Usage (from foodbase-mobile/):
#   ./scripts/build-web.sh                 # build with pubspec version
#   ./scripts/build-web.sh --dart-define=API_BASE_URL=...   # extra flags passthrough
#
# Then deploy (per project convention):
#   firebase deploy --only hosting:gofoodbasev2 --project gofoodbase
#   (account owusuphilip98@gmail.com; preserve build/web/order/ as in the normal
#    flow — `flutter build web` clears build/web, including the /order sub-app).
#
# After deploying, publish the version in hirobase-admin → App Updates so tenants
# on the update channel are offered it.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(grep -E '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
if [ -z "$VERSION" ]; then
  echo "Could not parse version from pubspec.yaml" >&2
  exit 1
fi

echo "→ flutter build web --dart-define=APP_VERSION=$VERSION"
flutter build web --dart-define=APP_VERSION="$VERSION" "$@"

echo "→ node scripts/install-offline-sw.cjs"
node scripts/install-offline-sw.cjs

echo ""
echo "✓ Web build ready (APP_VERSION=$VERSION baked in)."
echo "  Next: firebase deploy --only hosting:gofoodbasev2 --project gofoodbase"
echo "  Then: set 'Latest version' = $VERSION in hirobase-admin → App Updates."
