#!/usr/bin/env node
'use strict';
// Post-build step: install the offline-first service worker.
//
// `flutter build web` regenerates `build/web/flutter_service_worker.js` as a
// no-op unregister stub. This script overwrites it with `web/offline_sw.js`
// (our caching SW), injecting the build's serviceWorkerVersion as the cache
// name so each deploy busts the old cache. The Flutter loader already registers
// `flutter_service_worker.js?v=<version>`, so no index.html change is needed.
//
// Run AFTER `flutter build web` and BEFORE `firebase deploy`:
//   node scripts/install-offline-sw.cjs

const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..'); // foodbase-mobile/
const webDir = path.join(root, 'build', 'web');
const bootstrapPath = path.join(webDir, 'flutter_bootstrap.js');
// Template lives in scripts/ (web/ is gitignored in this repo).
const templatePath = path.join(__dirname, 'offline_sw.js');
const outPath = path.join(webDir, 'flutter_service_worker.js');

// Build the precache manifest: every file the running app can actually fetch
// FROM THIS ORIGIN, as root-relative paths. Completeness (over that set) is
// what makes version-pinning hold — any runtime file fetched fresh after a new
// deploy would mix versions. Precaching anything OUTSIDE that set is pure
// download cost for every first-time visitor: the un-slimmed manifest (all
// canvaskit variants + debug symbols, ~48MB raw) is what made customers stare
// at a white storefront for ~2 minutes while the install swamped their
// connection. We exclude:
//   - the SW itself (it must not cache itself),
//   - the separate /order/ public-ordering app (its own SW scope),
//   - source maps / *.symbols (debug artifacts; never fetched by the app),
//   - canvaskit/** — the engine loads canvaskit from gstatic's revision-pinned
//     CDN URLs (see buildConfig; no `useLocalCanvasKit`), so the local copy is
//     unreachable dead weight. If the build ever switches to
//     --no-web-resources-cdn, re-include the served variant here.
//   - assets/NOTICES + assets/assets/landing/** — fetched lazily (licenses
//     page, marketing landing) and staleness-harmless; the SW's runtime
//     cache-first handler still caches them on first use.
const PRECACHE_SKIP_DIRS = new Set(['order', 'canvaskit']);

function skipFile(rel) {
  return (
    rel === 'flutter_service_worker.js' ||
    // The version floor is read from the NETWORK on every install (it is the
    // remote escape hatch for a device pinned to a build that cannot boot); a
    // precached copy would pin the floor to the snapshot too, defeating it.
    rel === 'force-update.json' ||
    // The unhashed main.dart.js is a cross-deploy compatibility COPY of the
    // hashed entry point (see build-web.sh); a pinned snapshot references the
    // hashed name only, so precaching the copy would download the app twice.
    rel === 'main.dart.js' ||
    rel.endsWith('.map') ||
    rel.endsWith('.symbols') ||
    rel === 'assets/NOTICES' ||
    rel.startsWith('assets/assets/landing/')
  );
}

function collectManifest(dir, baseDir, out) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const abs = path.join(dir, entry.name);
    const rel = path.relative(baseDir, abs).split(path.sep).join('/');
    if (entry.isDirectory()) {
      if (PRECACHE_SKIP_DIRS.has(rel)) continue;
      collectManifest(abs, baseDir, out);
    } else {
      if (skipFile(rel)) continue;
      out.push(rel);
    }
  }
  return out;
}

if (!fs.existsSync(bootstrapPath)) {
  console.error(
    '[install-offline-sw] build/web/flutter_bootstrap.js not found — run `flutter build web` first.'
  );
  process.exit(1);
}
if (!fs.existsSync(templatePath)) {
  console.error('[install-offline-sw] scripts/offline_sw.js template not found.');
  process.exit(1);
}

const bootstrap = fs.readFileSync(bootstrapPath, 'utf8');
const match = bootstrap.match(/serviceWorkerVersion:\s*"(\w+)"/);
const version = match ? match[1] : String(Date.now());

// Ensure the app shell entry points are present (and first) even if a future
// build layout changes; the rest is whatever the build emitted.
const files = collectManifest(webDir, webDir, []);
const shell = ['/', 'index.html'];
const manifest = shell.concat(files.filter((f) => f !== 'index.html'));

// The files the shell cannot boot without. Only this script knows the hashed
// entry point's name (build-web.sh renames it per build and rewrites
// buildConfig.mainJsPath), so the SW gets the list injected rather than
// guessing it. A snapshot missing any of these is unbootable, and the SW fails
// its install rather than serving it — see CRITICAL in offline_sw.js.
const mainJsPath = (() => {
  const m = bootstrap.match(/"mainJsPath"\s*:\s*"([^"]+)"/);
  return m ? m[1] : 'main.dart.js';
})();
const critical = ['/', 'index.html', 'flutter.js', 'flutter_bootstrap.js', mainJsPath];
// Every critical file except '/' must be a real entry in the manifest we are
// about to install; otherwise the SW would fail every install and the app
// would silently lose offline support on every device.
const missingCritical = critical.filter((f) => f !== '/' && !manifest.includes(f));
if (missingCritical.length) {
  console.error(
    `[install-offline-sw] critical files missing from the precache manifest: ` +
      `${missingCritical.join(', ')}\n` +
      `  The service worker would refuse to install on every device. ` +
      `Check build-web.sh's hashing step and skipFile() above.`
  );
  process.exit(1);
}

const sw = fs
  .readFileSync(templatePath, 'utf8')
  .split('__CACHE_VERSION__')
  .join(version)
  .split('__CRITICAL_MANIFEST__')
  .join(JSON.stringify(critical))
  // split/join (not String.replace) so ALL occurrences are swapped and `$` in
  // the JSON is never treated as a replacement pattern.
  .split('__PRECACHE_MANIFEST__')
  .join(JSON.stringify(manifest));
fs.writeFileSync(outPath, sw);
console.log(
  `[install-offline-sw] installed offline-first service worker ` +
    `(cache version ${version}, ${manifest.length} precached files, ` +
    `entry point ${mainJsPath}) ` +
    `-> build/web/flutter_service_worker.js`
);
