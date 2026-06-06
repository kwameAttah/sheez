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
const bootstrapPath = path.join(root, 'build', 'web', 'flutter_bootstrap.js');
// Template lives in scripts/ (web/ is gitignored in this repo).
const templatePath = path.join(__dirname, 'offline_sw.js');
const outPath = path.join(root, 'build', 'web', 'flutter_service_worker.js');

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

const sw = fs.readFileSync(templatePath, 'utf8').split('__CACHE_VERSION__').join(version);
fs.writeFileSync(outPath, sw);
console.log(
  `[install-offline-sw] installed offline-first service worker (cache version ${version}) -> build/web/flutter_service_worker.js`
);
