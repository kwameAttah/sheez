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

// Build the precache manifest: every runtime file the deployed build emitted,
// as root-relative paths. Completeness is what makes version-pinning hold — any
// runtime file fetched fresh after a new deploy would mix versions. We exclude:
//   - the SW itself (it must not cache itself),
//   - the separate /order/ public-ordering app (its own SW scope),
//   - source maps (never fetched by the running app; just bloat the cache).
function collectManifest(dir, baseDir, out) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const abs = path.join(dir, entry.name);
    const rel = path.relative(baseDir, abs).split(path.sep).join('/');
    if (entry.isDirectory()) {
      if (rel === 'order') continue; // separate app
      collectManifest(abs, baseDir, out);
    } else {
      if (rel === 'flutter_service_worker.js') continue;
      if (rel.endsWith('.map')) continue;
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

const sw = fs
  .readFileSync(templatePath, 'utf8')
  .split('__CACHE_VERSION__')
  .join(version)
  // split/join (not String.replace) so ALL occurrences are swapped and `$` in
  // the JSON is never treated as a replacement pattern.
  .split('__PRECACHE_MANIFEST__')
  .join(JSON.stringify(manifest));
fs.writeFileSync(outPath, sw);
console.log(
  `[install-offline-sw] installed offline-first service worker ` +
    `(cache version ${version}, ${manifest.length} precached files) ` +
    `-> build/web/flutter_service_worker.js`
);
