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
  // Best-effort: a single missing asset must not fail the whole install. A
  // failed file still counts as done, or the bar would stall at 53/54 forever.
  async function pump() {
    while (next < urls.length) {
      const u = urls[next++];
      await cache.add(u).catch(() => undefined);
      done += 1;
      if (report) notifyClients({ type: PROGRESS_MSG, done, total });
    }
  }
  await Promise.all(
    Array.from({ length: Math.min(PRECACHE_CONCURRENCY, urls.length) }, pump)
  );
}

self.addEventListener('install', (event) => {
  // NO skipWaiting: a freshly deployed worker waits until the app explicitly
  // asks to update (FOODBASE_DO_UPDATE), so non-selected tenants stay pinned.
  event.waitUntil(precache({ report: true }));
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
    event.respondWith(
      caches
        .match('index.html')
        .then((r) => r || caches.match('/'))
        .then((r) => r || fetch(req))
    );
    return;
  }

  // Static assets: cache-first, populating the cache on first online load.
  event.respondWith(
    caches.match(req).then((cached) => {
      if (cached) return cached;
      return fetch(req)
        .then((resp) => {
          if (resp && resp.status === 200 && resp.type === 'basic') {
            const clone = resp.clone();
            caches.open(CACHE).then((cache) => cache.put(req, clone));
          }
          return resp;
        })
        .catch(() => cached);
    })
  );
});
