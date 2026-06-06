'use strict';
// Offline-first service worker for the goFoodBase Flutter web app.
//
// Flutter's generated `flutter_service_worker.js` is a no-op stub that just
// unregisters itself (modern Flutter dropped app-shell precaching). We overwrite
// it at build time with this file (see scripts/install-offline-sw.cjs) so the
// EXISTING loader registration is reused — no index.html changes needed.
//
// Strategy:
//   - app shell + static assets (js/wasm/fonts/png) → cache-first (so /pos and
//     /sales load with no internet after one online visit);
//   - SPA navigations → network-first, fall back to the cached shell;
//   - /api/** → never cached (live data; offline data comes from Hive).
//
// `__CACHE_VERSION__` is replaced with the build's serviceWorkerVersion so each
// deploy gets a fresh cache and old caches are purged on activate.
//
// NOTE: this lives in scripts/ (not web/) because web/ is gitignored in this
// repo; the build step copies it into build/web/flutter_service_worker.js.

const CACHE = 'gofoodbase-shell-__CACHE_VERSION__';
const CORE = [
  '/',
  'index.html',
  'flutter_bootstrap.js',
  'flutter.js',
  'main.dart.js',
  'manifest.json',
  'favicon.png',
];

self.addEventListener('install', (event) => {
  self.skipWaiting();
  event.waitUntil(
    caches.open(CACHE).then((cache) =>
      // Best-effort: a single missing asset must not fail the whole install.
      Promise.all(CORE.map((u) => cache.add(u).catch(() => undefined)))
    )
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
      await self.clients.claim();
    })()
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;

  const url = new URL(req.url);
  // Only manage same-origin requests; let the browser handle the rest
  // (Firebase auth, googleapis, etc.).
  if (url.origin !== self.location.origin) return;

  // Never cache API calls — they carry live data (and are already `no-store`);
  // offline reads/writes are served by the Hive cache + outbox, not the SW.
  if (url.pathname.startsWith('/api/')) return;

  // SPA navigations: try the network, fall back to the cached shell so deep
  // links (/pos, /sales) and reloads open offline.
  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req).catch(() =>
        caches.match('/index.html').then((r) => r || caches.match('/'))
      )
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
