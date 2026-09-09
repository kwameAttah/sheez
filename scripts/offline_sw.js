'use strict';
// Offline-first + version-pinning service worker for the goFoodBase Flutter web
// app.
//
// Flutter's generated `flutter_service_worker.js` is a no-op stub that just
// unregisters itself (modern Flutter dropped app-shell precaching). We overwrite
// it at build time with this file (see scripts/install-offline-sw.cjs) so the
// EXISTING loader registration is reused — no index.html changes needed.
//
// Strategy:
//   - The active SW serves an IMMUTABLE snapshot of the build it installed with:
//     app shell + every runtime asset → cache-first; SPA navigations → cached
//     shell. So a tenant STAYS on its installed version even after a NEW build
//     is deployed to the shared origin — it never silently jumps versions.
//   - A newly deployed SW installs but PARKS in `waiting` (no skipWaiting). It
//     only activates when the app posts FOODBASE_DO_UPDATE (the "Update now"
//     button), gated upstream by the per-tenant rollout flag. On activate it
//     purges old caches, claims clients (→ controllerchange → the app reloads)
//     and the new snapshot takes over.
//   - /api/** → never cached (live data; offline reads come from Hive).
//   - /order/** → bypassed entirely (separate public-ordering app, own SW scope).
//
// The cache-version placeholder is replaced with the build's serviceWorkerVersion
// (fresh cache per deploy). The precache-manifest placeholder is replaced with the
// full list of build/web runtime files so the snapshot is COMPLETE — pinning
// depends on it: any runtime file fetched fresh after a deploy would mix versions.
//
// NOTE: this lives in scripts/ (not web/) because web/ is gitignored in this
// repo; the build step copies it into build/web/flutter_service_worker.js.

const CACHE = 'gofoodbase-shell-__CACHE_VERSION__';

// Full deployed-build manifest, injected at install time. Falls back to a
// minimal core if the installer didn't inject one (e.g. dev/manual copy).
const PRECACHE = __PRECACHE_MANIFEST__;

// The files without which the cached shell CANNOT boot: the shell itself, the
// loader, and the hashed entry point it names. Injected by the installer,
// which is the only place that knows the hashed bundle's name.
//
// These are separated from the rest of the manifest because a snapshot missing
// any of them is not "slightly incomplete", it is unbootable — and an
// unbootable snapshot served cache-first is the stuck-on-splash bug this file
// caused twice. Everything else (a sound, a shader, one font) degrades.
const CRITICAL = __CRITICAL_MANIFEST__;
const CRITICAL_SET = new Set(Array.isArray(CRITICAL) ? CRITICAL : []);

// The entry point a cached index.html names, from Flutter's buildConfig blob.
// A shell whose bundle we cannot even identify is treated as broken.
function entryPointOf(html) {
  const m = html.match(/"mainJsPath"\s*:\s*"([^"]+)"/);
  return m ? m[1] : null;
}

async function shellOf(cache) {
  return (await cache.match('index.html')) || (await cache.match('/'));
}

/// The app version a snapshot was built from, per its own cached version.json.
async function snapshotVersion(cache) {
  const r = await cache.match('version.json');
  if (!r) return null;
  try {
    const v = JSON.parse(await r.clone().text());
    return (v && v.version) || null;
  } catch (_) {
    return null;
  }
}

// x.y.z compare, digits only. Anything unparseable sorts as older, which keeps
// the bias below: an unknown version is treated as needing rescue.
function versionBelow(a, b) {
  const parts = (v) => String(v || '').split('.').map((n) => parseInt(n, 10) || 0);
  const [x, y] = [parts(a), parts(b)];
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    const d = (x[i] || 0) - (y[i] || 0);
    if (d !== 0) return d < 0;
  }
  return false;
}

// The operator's remote escape hatch. A device pinned to a build that cannot
// finish booting can never reach "Update now", so it is invisible to every
// deploy — the tablet reported on 2026-09-09 sat on an old snapshot while two
// fixes shipped past it. A version FLOOR published on the origin (no-store)
// gives a newly-installed worker permission to promote itself past any older
// snapshot, without needing the app to ask.
//
// Read from the NETWORK, never the snapshot, and failure means "do nothing":
// the floor may only ever ADD a reason to update, never block one.
async function outgoingBelowFloor() {
  let floor = null;
  try {
    const resp = await fetch('force-update.json', { cache: 'no-store' });
    if (!resp || resp.status !== 200) return false;
    // The `**` SPA rewrite answers 200 text/html for a file that is not there,
    // so confirm this is really JSON before trusting it.
    if (isHtml(resp)) return false;
    floor = (await resp.json()).minVersion;
  } catch (_) {
    return false;
  }
  if (!floor) return false;

  const keys = (await caches.keys()).filter(
    (k) => k.startsWith('gofoodbase-shell-') && k !== CACHE
  );
  for (const k of keys) {
    const cache = await caches.open(k);
    if (!(await shellOf(cache))) continue;
    const version = await snapshotVersion(cache);
    if (version === null || versionBelow(version, floor)) return true;
  }
  return false;
}

// Can this snapshot actually paint? Serving a shell that names a bundle the
// snapshot does not hold hangs the app on the splash forever: the page's
// self-heal reload is answered by this same cached shell, and its retry guard
// makes that the only attempt it gets.
//
// Deliberately biased towards "no": every uncertain case (no shell, an
// unreadable body, a shell whose entry point we cannot even identify) answers
// false. The two mistakes are not symmetrical — guessing "broken" costs one
// network round trip and this navigation's pinning, while guessing "bootable"
// strands the device with no way back. Keep new cleverness here on that side.
async function snapshotCanBoot(cache) {
  const shell = await shellOf(cache);
  if (!shell) return false;
  let html;
  try {
    html = await shell.clone().text();
  } catch (_) {
    return false;
  }
  const entry = entryPointOf(html);
  if (!entry) return false;
  return !!(await cache.match(entry));
}
const CORE =
  Array.isArray(PRECACHE) && PRECACHE.length
    ? PRECACHE
    : [
        '/',
        'index.html',
        'flutter_bootstrap.js',
        'flutter.js',
        'main.dart.js',
        'manifest.json',
        'version.json',
        'favicon.png',
      ];

// Progress reporting for the in-app "Updating…" screen.
//
// Install is the only part of the handshake that does a measurable amount of
// work — it downloads and caches the whole build — so it is the only place the
// UI can honestly show a determinate bar instead of an idle spinner. We report
// each file as it lands.
//
// `includeUncontrolled` matters: during install this worker controls nobody (the
// OLD worker still does), so without it matchAll() returns an empty list and the
// running page would never hear a thing.
const PROGRESS_MSG = 'FOODBASE_PRECACHE_PROGRESS';

async function notifyClients(message) {
  try {
    const clients = await self.clients.matchAll({
      includeUncontrolled: true,
      type: 'window',
    });
    for (const client of clients) client.postMessage(message);
  } catch (_) {
    // Reporting is decoration; never let it break an install.
  }
}

// A handful of files at a time, not Promise.all over the whole manifest: the
// install often runs while the page is still fetching its own data (or, during
// an update, while the OLD build is live in front of the user), and firing the
// entire manifest at once saturates the connection those requests need.
const PRECACHE_CONCURRENCY = 4;

async function precache({ report = false, onlyMissing = false } = {}) {
  const cache = await caches.open(CACHE);
  let urls = CORE;
  if (onlyMissing) {
    const missing = [];
    for (const u of urls) {
      if (!(await cache.match(u))) missing.push(u);
    }
    urls = missing;
  }
  const total = urls.length;
  let done = 0;
  let next = 0;
  // Best-effort for the PROGRESS BAR: a single missing asset must not stall it
  // at 53/54 forever, so a failed file still counts as done. The failures are
  // now RETURNED rather than swallowed, because the caller has to know whether
  // a critical one was among them.
  const failed = [];
  async function pump() {
    while (next < urls.length) {
      const u = urls[next++];
      await cache.add(u).catch(() => {
        failed.push(u);
      });
      done += 1;
      if (report) notifyClients({ type: PROGRESS_MSG, done, total });
    }
  }
  await Promise.all(
    Array.from({ length: Math.min(PRECACHE_CONCURRENCY, urls.length) }, pump)
  );
  return failed;
}

// Is the snapshot we would REPLACE already unbootable? If so this worker must
// not park in `waiting` behind it: the device is stuck on the splash and cannot
// reach the app, so it can never press "Update now" to promote us. Promoting
// ourselves is the only way back, and it costs healthy devices nothing because
// they answer false here.
async function outgoingSnapshotIsBroken() {
  const keys = (await caches.keys()).filter(
    (k) => k.startsWith('gofoodbase-shell-') && k !== CACHE
  );
  for (const k of keys) {
    const cache = await caches.open(k);
    // A cache with no shell isn't answering navigations, so it cannot be the
    // thing stranding the user.
    if (!(await shellOf(cache))) continue;
    if (!(await snapshotCanBoot(cache))) return true;
  }
  return false;
}

self.addEventListener('install', (event) => {
  // NO unconditional skipWaiting: a freshly deployed worker waits until the app
  // explicitly asks to update (FOODBASE_DO_UPDATE), so non-selected tenants
  // stay pinned.
  event.waitUntil(
    (async () => {
      const failed = await precache({ report: true });
      const criticalFailures = failed.filter((u) => CRITICAL_SET.has(u));
      if (criticalFailures.length) {
        // Fail the install rather than activate a snapshot that cannot paint.
        // The browser discards this worker and retries on a later navigation,
        // so the device keeps whatever worked before and tries again on a
        // better connection. Activating here is what bricks a device: the
        // shell gets served cache-first and hangs on the splash with no way
        // back. Losing offline support until the next attempt is strictly
        // better than losing the app.
        throw new Error(
          'offline-sw: critical precache failed (' + criticalFailures.join(', ') + ')'
        );
      }
      // Two independent reasons to promote past the outgoing snapshot: it is
      // structurally unbootable, or the operator has published a floor above
      // it. Either way the device cannot rescue itself.
      if ((await outgoingSnapshotIsBroken()) || (await outgoingBelowFloor())) {
        await self.skipWaiting();
      }
    })()
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      const keys = await caches.keys();
      await Promise.all(
        keys
          .filter((k) => k.startsWith('gofoodbase-shell-') && k !== CACHE)
          .map((k) => caches.delete(k))
      );
      // Ensure the new snapshot is fully populated before we serve from it —
      // but fetch ONLY entries the install missed. Re-fetching everything here
      // would (a) re-download the no-store shell files a second time and
      // (b) worse, mix versions: a worker can sit parked in `waiting` for days,
      // and by activation the origin may already carry a NEWER deploy than the
      // one this worker snapshotted at install.
      await precache({ onlyMissing: true });
      await self.clients.claim();
    })()
  );
});

self.addEventListener('message', (event) => {
  const data = event.data;
  if (data && data.type === 'FOODBASE_DO_UPDATE') {
    // Promote this waiting worker → activate → claim → app reloads.
    self.skipWaiting();
  }
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;

  const url = new URL(req.url);
  // Only manage same-origin requests; let the browser handle the rest
  // (Firebase auth, googleapis, etc.).
  if (url.origin !== self.location.origin) return;

  // The public-ordering app under /order/ has its own SW scope — never touch it.
  if (url.pathname.startsWith('/order/')) return;

  // Never cache API calls — they carry live data (and are already `no-store`);
  // offline reads/writes are served by the Hive cache + outbox, not the SW.
  if (url.pathname.startsWith('/api/')) return;

  // SPA navigations: serve the CACHED app shell first (cache-first) so the
  // running page stays pinned to its installed build regardless of what's now
  // on the origin. Only hit the network on a true first visit (empty cache).
  if (req.mode === 'navigate') {
    event.respondWith(serveShell(req));
    return;
  }

  // Static assets: cache-first, populating the cache on first online load.
  event.respondWith(
    caches.match(req).then((cached) => {
      if (cached) return cached;
      return fetch(req)
        .then((resp) => {
          // The `**` SPA rewrite answers 200 text/html for ANY path it does not
          // recognise, so a MISSING asset arrives looking like a success. Never
          // write that into the snapshot — it would pin the device to a shell
          // serving HTML where the app expects a bundle. It is still passed
          // through: the browser refuses to run an HTML-typed script and fires
          // the error event the page's self-heal listens for, which is how the
          // device gets out.
          if (resp && resp.status === 200 && resp.type === 'basic' && !isHtml(resp)) {
            const clone = resp.clone();
            caches.open(CACHE).then((cache) => cache.put(req, clone));
          }
          return resp;
        })
        .catch(() => cached);
    })
  );
});

function isHtml(resp) {
  const type = resp.headers && resp.headers.get && resp.headers.get('content-type');
  return !!type && type.toLowerCase().indexOf('text/html') !== -1;
}

// SPA navigations: serve the CACHED app shell first so the running page stays
// pinned to its installed build regardless of what is now on the origin — but
// ONLY while that snapshot can actually boot. A shell whose bundle is missing
// is worse than no shell at all: it hangs on the splash and answers its own
// self-heal reload with the identical failure, so the device never recovers.
// In that case the network is the safer answer, and the stale shell is kept
// only as the offline last resort.
async function serveShell(req) {
  const cache = await caches.open(CACHE);
  const shell = await shellOf(cache);
  if (shell && (await snapshotCanBoot(cache))) return shell;
  try {
    return await fetch(req);
  } catch (_) {
    if (shell) return shell;
    throw new Error('offline-sw: no usable shell and the network is unreachable');
  }
}
