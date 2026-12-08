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
# Usage (from the repo root):
#   ./scripts/build-web.sh                 # build with pubspec version
#   ./scripts/build-web.sh --dart-define=API_BASE_URL=...   # extra flags passthrough
#
# Then deploy (per project convention):
#   firebase deploy --only hosting:sheez-app --project sheez-app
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

# web/ is gitignored (machine-local), so index.html's source of truth is the
# TRACKED copy at scripts/web_index.html — same arrangement as the service
# worker template. Install it before building so no checkout can silently build
# with a stale index.html (it carries the pre-boot splash + the conditional SW
# registration that fixed the storefront's 2-minute white screen).
echo "→ installing scripts/web_index.html -> web/index.html"
cp scripts/web_index.html web/index.html
# Same arrangement for the favicon, PWA icons and manifest (regenerate the
# icons from the logo with tool/gen_icons.py).
echo "→ installing scripts/web_icons + scripts/web_manifest.json -> web/"
mkdir -p web/icons
cp scripts/web_icons/favicon.png web/favicon.png
cp scripts/web_icons/icons/*.png web/icons/
cp scripts/web_manifest.json web/manifest.json

echo "→ flutter build web --dart-define=APP_VERSION=$VERSION"
flutter build web --dart-define=APP_VERSION="$VERSION" "$@"

# The engine is loaded from gstatic's revision-pinned CDN at runtime (no
# --no-web-resources-cdn), so the local canvaskit/ tree is never fetched by
# anyone — it only bloats the deploy (~37MB) and, before it was excluded, the
# SW precache that customers' phones downloaded on first visit. Same for
# compiler debug *.symbols. Delete BEFORE install-offline-sw.cjs walks the
# tree, so the precache manifest reflects what is actually deployed.
echo "→ pruning unreachable build output (canvaskit/, *.symbols, legacy order/)"
rm -rf build/web/canvaskit
find build/web -name '*.symbols' -delete
# The legacy React public-ordering app (client/ was retired 2026-07-06; the
# Flutter app itself serves /order/{slug} via the SPA rewrite) can survive in
# build/web/order/ from old deploy checkouts. Never ship it: it carries its own
# workbox service worker registered at scope /order/, which would hijack the
# Flutter storefront's /order/{slug} pages on any device that ever loads bare
# /order/. The live site has served /order/ from the Flutter app for weeks.
rm -rf build/web/order

# Content-hash the entry point so browsers can cache it forever. main.dart.js
# is ~1.25MB on the wire and used to ship `no-store` — every repeat scan of a
# store QR re-paid the whole download. Renaming it per build
# (main.<hash>.dart.js, referenced via buildConfig.mainJsPath) plus the
# immutable /main.*.dart.js header in firebase.json gives repeat visitors a
# free cache hit, and a new deploy changes the name so staleness is
# impossible. Runs BEFORE install-offline-sw.cjs so the SW precache manifest
# carries the hashed name.
echo "→ content-hashing main.dart.js"
# flutter build web does not clean files it didn't emit — drop hashed entry
# points left by previous builds or every deploy ships every old app bundle.
find build/web -maxdepth 1 -name 'main.*.dart.js' -delete
MAIN_HASH=$(shasum -a 256 build/web/main.dart.js | cut -c1-16)
MAIN_JS="main.$MAIN_HASH.dart.js"
mv build/web/main.dart.js "build/web/$MAIN_JS"
perl -pi -e "s/\"mainJsPath\":\"main\.dart\.js\"/\"mainJsPath\":\"$MAIN_JS\"/" \
  build/web/index.html build/web/flutter_bootstrap.js
if ! grep -qF "\"mainJsPath\":\"$MAIN_JS\"" build/web/index.html || \
   ! grep -qF "\"mainJsPath\":\"$MAIN_JS\"" build/web/flutter_bootstrap.js; then
  echo "✗ loader still points at main.dart.js — mainJsPath rewrite failed. Aborting." >&2
  exit 1
fi
# Keep an UNHASHED copy too. Releases replace the whole file set at once, but
# a document served seconds before the release (or from an edge node that
# hasn't propagated yet) still asks for the previous entry-point name; without
# this copy that request falls through the SPA rewrite to index.html and the
# app never boots (learned live on 2026-07-26: stuck splash + "Unexpected
# token '<'"). The copy serves whatever names old indexes used; it stays
# no-store in firebase.json, while the hashed name is immutable-cached.
cp "build/web/$MAIN_JS" build/web/main.dart.js

# The version floor for pinned devices (see scripts/force_update.json). Copied
# rather than generated so an operator can raise it in one tracked file. It is
# fetched from the NETWORK by the service worker, never from the snapshot, so it
# is deliberately kept OUT of the precache manifest.
echo "→ installing scripts/force_update.json -> force-update.json"
cp scripts/force_update.json build/web/force-update.json

echo "→ node scripts/install-offline-sw.cjs"
node scripts/install-offline-sw.cjs

# Fail closed: never let a broken build reach `firebase deploy`. These are the
# two exact defects a bare `flutter build web` produces — the app reporting
# 0.0.0 (missing --dart-define=APP_VERSION) and Flutter's no-op unregister SW
# stub (missing install-offline-sw.cjs) — either of which makes the "Update now"
# banner nag every tenant forever.
if ! grep -qF "$VERSION" "build/web/$MAIN_JS"; then
  echo "✗ APP_VERSION=$VERSION is not baked into build/web/$MAIN_JS." >&2
  echo "  The app would report 0.0.0 and nag to update against any release forever. Aborting." >&2
  exit 1
fi
if ! grep -q 'FOODBASE_DO_UPDATE' build/web/flutter_service_worker.js; then
  echo "✗ version-pinning service worker not installed — build/web/flutter_service_worker.js" >&2
  echo "  is missing the FOODBASE_DO_UPDATE handler (it's Flutter's no-op stub)." >&2
  echo "  'Update now' could not self-update the app. Aborting." >&2
  exit 1
fi
# The custom index.html bootstrap relies on Flutter substituting its template
# tokens ({{flutter_js}} etc.); a leftover token means the page ships broken JS.
if grep -q '{{flutter_' build/web/index.html; then
  echo "✗ build/web/index.html still contains unsubstituted {{flutter_*}} tokens." >&2
  echo "  This Flutter version did not process the index.html template. Aborting." >&2
  exit 1
fi
if ! grep -q 'fb-splash' build/web/index.html || \
   ! grep -q 'flutter_service_worker.js?v=' build/web/index.html; then
  echo "✗ build/web/index.html lost the pre-boot splash and/or the deferred SW" >&2
  echo "  registration (see web/index.html). Aborting." >&2
  exit 1
fi
# Guard the fix for the 2-minute white screen: the precache manifest must never
# again include the unreachable canvaskit tree, and must still be a real
# manifest (not the tiny fallback list).
node -e "
  const m = require('fs').readFileSync('build/web/flutter_service_worker.js','utf8')
    .match(/const PRECACHE = (\[.*?\]);/s);
  if (!m) { console.error('no PRECACHE manifest in SW'); process.exit(1); }
  const list = JSON.parse(m[1]);
  if (list.some(f => f.includes('canvaskit') || f.endsWith('.symbols'))) {
    console.error('PRECACHE contains canvaskit/symbols entries again'); process.exit(1);
  }
  if (list.length < 15) { console.error('PRECACHE suspiciously small: ' + list.length); process.exit(1); }
  console.log('  precache manifest OK (' + list.length + ' files, no canvaskit/symbols)');
" || { echo "✗ service worker precache manifest check failed. Aborting." >&2; exit 1; }

echo ""
echo "✓ Web build ready (APP_VERSION=$VERSION baked in, version-pinning SW installed)."
echo "  Next: firebase deploy --only hosting:sheez-app --project sheez-app"
echo "  Then: set 'Latest version' = $VERSION in hirobase-admin → App Updates."
