#!/usr/bin/env node
'use strict';
/**
 * Test for the offline/version-pinning service worker (scripts/offline_sw.js).
 *
 * THE CONTRACT — all of it learned from production:
 *  - A snapshot that cannot BOOT must never be served. The shell is served
 *    cache-first, so a cached index.html naming a bundle the cache does not
 *    hold hangs the app on the splash forever: the page's self-heal reload is
 *    answered by that same shell, and its retry guard makes it the only try.
 *    (Reported 2026-09-09: an installed PWA stuck on the splash on a good
 *    connection, after a deploy changed the hashed entry point's name.)
 *  - So: install FAILS CLOSED if a critical file did not cache, a navigation
 *    falls back to the NETWORK when the snapshot cannot boot, and a worker
 *    whose outgoing snapshot is already broken PROMOTES ITSELF (a stuck device
 *    cannot reach the app to press "Update now", so nothing else can save it).
 *  - Version pinning still holds for HEALTHY devices: no self-promotion there.
 *  - The `**` SPA rewrite answers 200 text/html for any unknown path, so a
 *    MISSING asset looks like a success. It must never enter the cache.
 *  - A published version FLOOR (force-update.json, network-only) is the ONLY
 *    way to rescue a device pinned to a build that cannot finish booting: it
 *    can never reach "Update now", so it is invisible to every deploy. A floor
 *    may only ADD a reason to promote — never block one, and never reach past
 *    a snapshot that already meets it.
 *
 * Pure node, no emulator and no browser: run with
 *   node foodbase-mobile/scripts/test-offline-sw.cjs
 */

const fs = require('fs');
const path = require('path');

const SRC = path.join(__dirname, 'offline_sw.js');
const ORIGIN = 'https://gofoodbasev2.web.app';

let pass = 0;
let fail = 0;
function eq(name, actual, expected) {
  if (JSON.stringify(actual) === JSON.stringify(expected)) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(
      `  ❌ ${name}\n     expected ${JSON.stringify(expected)}\n     got      ${JSON.stringify(actual)}`
    );
  }
}
const ok = (name, cond) => eq(name, !!cond, true);

// ── Minimal service-worker environment ──────────────────────────────────────

class FakeHeaders {
  constructor(map = {}) {
    this._m = {};
    for (const k of Object.keys(map)) this._m[k.toLowerCase()] = map[k];
  }
  get(k) {
    const v = this._m[String(k).toLowerCase()];
    return v === undefined ? null : v;
  }
}

let bodyIds = 0;
class FakeResponse {
  constructor(body, { status = 200, headers = {}, type = 'basic', tag = null } = {}) {
    this.body = body;
    this.status = status;
    this.headers = new FakeHeaders(headers);
    this.type = type;
    this.tag = tag || `r${++bodyIds}`;
  }
  clone() {
    return new FakeResponse(this.body, {
      status: this.status,
      headers: { 'content-type': this.headers.get('content-type') || '' },
      type: this.type,
      tag: this.tag,
    });
  }
  async text() {
    return this.body;
  }
  async json() {
    return JSON.parse(this.body);
  }
}

const html = (body) =>
  new FakeResponse(body, { headers: { 'content-type': 'text/html; charset=utf-8' } });
const js = (body) =>
  new FakeResponse(body, { headers: { 'content-type': 'text/javascript' } });
const json = (obj) =>
  new FakeResponse(JSON.stringify(obj), {
    headers: { 'content-type': 'application/json' },
  });

/** An index.html that names `entry` as its bundle, like Flutter's buildConfig. */
const shellHtml = (entry) =>
  `<!doctype html><script>_flutter.buildConfig = {"builds":[{"compileTarget":"dart2js","mainJsPath":"${entry}"}]};</script>`;

class FakeCache {
  constructor(net) {
    this.store = new Map();
    this.net = net;
  }
  _key(req) {
    const url = typeof req === 'string' ? req : req.url;
    return url.replace(ORIGIN + '/', '').replace(ORIGIN, '') || '/';
  }
  async add(url) {
    const resp = await this.net(url);
    if (!resp || resp.status !== 200) throw new Error(`add failed: ${url}`);
    this.store.set(this._key(url), resp);
  }
  async put(req, resp) {
    this.store.set(this._key(req), resp);
  }
  async match(req) {
    return this.store.get(this._key(req));
  }
  async keys() {
    return [...this.store.keys()];
  }
  seed(key, resp) {
    this.store.set(key, resp);
    return this;
  }
}

/**
 * Build the SW sandbox.
 *  - `origin` files: what the network serves. A path not listed answers
 *    200 text/html, exactly as the `**` SPA catch-all does in production.
 *  - `existingCaches`: {cacheName: {path: response}} — the outgoing snapshot.
 */
function load({ manifest, critical, version = 'NEW', origin = {}, existingCaches = {}, offline = false }) {
  const fetchLog = [];
  async function fakeFetch(req) {
    const url = typeof req === 'string' ? req : req.url;
    fetchLog.push(url);
    if (offline) throw new Error('offline');
    const rel = url.replace(ORIGIN + '/', '').replace(ORIGIN, '') || '/';
    if (Object.prototype.hasOwnProperty.call(origin, rel)) {
      const v = origin[rel];
      if (v === null) throw new Error('network error');
      return v;
    }
    // The SPA catch-all: 200, and it is HTML.
    return html(shellHtml('main.CURRENT.dart.js'));
  }

  const caches = new Map();
  for (const [name, files] of Object.entries(existingCaches)) {
    const c = new FakeCache(fakeFetch);
    for (const [k, v] of Object.entries(files)) c.seed(k, v);
    caches.set(name, c);
  }

  const cacheStorage = {
    async open(name) {
      if (!caches.has(name)) caches.set(name, new FakeCache(fakeFetch));
      return caches.get(name);
    },
    async keys() {
      return [...caches.keys()];
    },
    async delete(name) {
      return caches.delete(name);
    },
    async match(req) {
      for (const c of caches.values()) {
        const hit = await c.match(req);
        if (hit) return hit;
      }
      return undefined;
    },
  };

  const listeners = {};
  let skipWaitingCalls = 0;
  let claimCalls = 0;
  const self = {
    addEventListener: (type, fn) => {
      listeners[type] = fn;
    },
    location: { origin: ORIGIN },
    skipWaiting: async () => {
      skipWaitingCalls++;
    },
    clients: {
      matchAll: async () => [],
      claim: async () => {
        claimCalls++;
      },
    },
  };

  const src = fs
    .readFileSync(SRC, 'utf8')
    .split('__CACHE_VERSION__')
    .join(version)
    .split('__PRECACHE_MANIFEST__')
    .join(JSON.stringify(manifest))
    .split('__CRITICAL_MANIFEST__')
    .join(JSON.stringify(critical));

  // eslint-disable-next-line no-new-func
  new Function('self', 'caches', 'fetch', 'Response', src)(
    self,
    cacheStorage,
    fakeFetch,
    FakeResponse
  );

  return {
    listeners,
    cacheStorage,
    caches,
    fetchLog,
    get skipWaitingCalls() {
      return skipWaitingCalls;
    },
    get claimCalls() {
      return claimCalls;
    },
  };
}

/** Drive an install/activate handler and surface whether waitUntil rejected. */
async function runLifecycle(handler) {
  let promise;
  handler({ waitUntil: (p) => (promise = p) });
  try {
    await promise;
    return { ok: true, error: null };
  } catch (e) {
    return { ok: false, error: String(e.message || e) };
  }
}

/** Drive the fetch handler for one request and return the response it gave. */
async function runFetch(env, req) {
  let promise;
  env.listeners.fetch({ request: req, respondWith: (p) => (promise = p) });
  if (promise === undefined) return { handled: false, resp: null, error: null };
  try {
    return { handled: true, resp: await promise, error: null };
  } catch (e) {
    return { handled: true, resp: null, error: String(e.message || e) };
  }
}

const req = (url, mode = 'no-cors') => ({
  url: url.startsWith('http') ? url : `${ORIGIN}/${url}`,
  method: 'GET',
  mode,
});

// ── The build the tests install ─────────────────────────────────────────────
const ENTRY = 'main.NEW1234567890ab.dart.js';
const MANIFEST = ['/', 'index.html', 'flutter.js', 'flutter_bootstrap.js', ENTRY, 'assets/sounds/bell.wav'];
const CRITICAL = ['/', 'index.html', 'flutter.js', 'flutter_bootstrap.js', ENTRY];
const GOOD_ORIGIN = {
  '/': html(shellHtml(ENTRY)),
  'index.html': html(shellHtml(ENTRY)),
  'flutter.js': js('loader'),
  'flutter_bootstrap.js': js(`buildConfig {"mainJsPath":"${ENTRY}"}`),
  [ENTRY]: js('the app'),
  'assets/sounds/bell.wav': new FakeResponse('wav', { headers: { 'content-type': 'audio/wav' } }),
};

async function main() {
  console.log('▶ install fails closed rather than pinning a snapshot that cannot boot');
  {
    // The entry point is unreachable (flaky mobile data mid-install). The old
    // code counted the failure as "done" and activated anyway — which is the
    // snapshot that strands the device.
    const env = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, [ENTRY]: null },
    });
    const r = await runLifecycle(env.listeners.install);
    ok('the install is REJECTED when the bundle did not cache', !r.ok);
    ok('  ...and it names the file', /main\.NEW/.test(r.error || ''));

    const env2 = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, 'assets/sounds/bell.wav': null },
    });
    const r2 = await runLifecycle(env2.listeners.install);
    ok('a NON-critical file failing still installs (a missing sound is not a brick)', r2.ok);
  }

  console.log('\n▶ version pinning is untouched for a healthy device');
  {
    const env = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: GOOD_ORIGIN,
      existingCaches: {
        // An older, COMPLETE snapshot: shell + the bundle it names.
        'gofoodbase-shell-OLD': {
          'index.html': html(shellHtml('main.OLD.dart.js')),
          'main.OLD.dart.js': js('old app'),
        },
      },
    });
    const r = await runLifecycle(env.listeners.install);
    ok('it installs', r.ok);
    eq('it does NOT promote itself — the old build still works', env.skipWaitingCalls, 0);
  }

  console.log('\n▶ a device already stranded is rescued (it cannot press "Update now")');
  {
    const env = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: GOOD_ORIGIN,
      existingCaches: {
        // The bug: a shell naming a bundle this cache never got.
        'gofoodbase-shell-BROKEN': {
          'index.html': html(shellHtml('main.GONE.dart.js')),
        },
      },
    });
    const r = await runLifecycle(env.listeners.install);
    ok('it installs', r.ok);
    eq('it PROMOTES itself past the broken snapshot', env.skipWaitingCalls, 1);

    const act = await runLifecycle(env.listeners.activate);
    ok('activate succeeds', act.ok);
    ok('the broken cache is purged', !env.caches.has('gofoodbase-shell-BROKEN'));
    eq('and it claims the open clients', env.claimCalls, 1);
  }

  console.log('\n▶ a navigation is never answered with a shell that cannot boot');
  {
    // Healthy snapshot → served from cache, pinned, no network.
    const healthy = load({ manifest: MANIFEST, critical: CRITICAL, origin: GOOD_ORIGIN });
    const hc = await healthy.cacheStorage.open('gofoodbase-shell-NEW');
    hc.seed('index.html', html(shellHtml(ENTRY))).seed(ENTRY, js('the app'));
    const served = await runFetch(healthy, req('/', 'navigate'));
    eq('a bootable snapshot still serves the CACHED shell', await served.resp.text(), shellHtml(ENTRY));
    eq('  ...without touching the network', healthy.fetchLog.length, 0);

    // Broken snapshot → must reach for the network instead of stranding.
    const broken = load({ manifest: MANIFEST, critical: CRITICAL, origin: GOOD_ORIGIN });
    const bc = await broken.cacheStorage.open('gofoodbase-shell-NEW');
    bc.seed('index.html', html(shellHtml('main.GONE.dart.js')));
    const rescued = await runFetch(broken, req('/', 'navigate'));
    eq(
      'a shell naming a missing bundle is REPLACED by the network copy',
      await rescued.resp.text(),
      shellHtml(ENTRY)
    );
    ok('  ...and the network was actually used', broken.fetchLog.length > 0);

    // Offline with only a broken shell: it is all we have, so serve it rather
    // than a blank error — the reset affordance on the splash is the way out.
    const nonet = load({ manifest: MANIFEST, critical: CRITICAL, offline: true });
    const nc = await nonet.cacheStorage.open('gofoodbase-shell-NEW');
    nc.seed('index.html', html(shellHtml('main.GONE.dart.js')));
    const last = await runFetch(nonet, req('/', 'navigate'));
    ok('offline, the stale shell is still the last resort', !!last.resp);
  }

  console.log('\n▶ the SPA catch-all must never poison the snapshot');
  {
    const env = load({ manifest: MANIFEST, critical: CRITICAL, origin: GOOD_ORIGIN });
    const cache = await env.cacheStorage.open('gofoodbase-shell-NEW');

    // A bundle the origin no longer has: 200, but text/html.
    const r = await runFetch(env, req('main.GONE.dart.js'));
    eq('the HTML answer is passed through (the browser must fire the error event)', r.resp.status, 200);
    eq('  ...but it is NOT cached', await cache.match('main.GONE.dart.js'), undefined);

    // A real asset still caches normally.
    await runFetch(env, req('assets/sounds/bell.wav'));
    ok('a genuine asset is still cached on first use', !!(await cache.match('assets/sounds/bell.wav')));
  }

  console.log('\n▶ the paths the SW must keep its hands off');
  {
    const env = load({ manifest: MANIFEST, critical: CRITICAL, origin: GOOD_ORIGIN });
    eq('/api/** is never intercepted', (await runFetch(env, req('api/health'))).handled, false);
    eq('/order/** (its own SW scope) is never intercepted', (await runFetch(env, req('order/slug'))).handled, false);
    eq(
      'cross-origin (the gstatic renderer, Firebase) is never intercepted',
      (await runFetch(env, req('https://www.gstatic.com/flutter-canvaskit/x/canvaskit.wasm'))).handled,
      false
    );
    const post = { url: `${ORIGIN}/index.html`, method: 'POST', mode: 'navigate' };
    eq('a non-GET is never intercepted', (await runFetch(env, post)).handled, false);
  }

  console.log('\n▶ the published version floor rescues a device no deploy can reach');
  {
    const withVersion = (v, entry) => ({
      'index.html': html(shellHtml(entry)),
      [entry]: js('app'),
      'version.json': json({ version: v }),
    });

    // Pinned to an OLD build that boots fine but hangs later (the tablet).
    // Structurally healthy, so only the floor can free it.
    const stale = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, 'force-update.json': json({ minVersion: '1.0.111' }) },
      existingCaches: { 'gofoodbase-shell-OLD': withVersion('1.0.108', 'main.OLD.dart.js') },
    });
    const r1 = await runLifecycle(stale.listeners.install);
    ok('it installs', r1.ok);
    eq('a snapshot BELOW the floor is promoted past', stale.skipWaitingCalls, 1);

    // Already at the floor: pinning must be untouched.
    const current = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, 'force-update.json': json({ minVersion: '1.0.111' }) },
      existingCaches: { 'gofoodbase-shell-OK': withVersion('1.0.111', 'main.OK.dart.js') },
    });
    await runLifecycle(current.listeners.install);
    eq('a snapshot AT the floor is left pinned', current.skipWaitingCalls, 0);

    const ahead = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, 'force-update.json': json({ minVersion: '1.0.111' }) },
      existingCaches: { 'gofoodbase-shell-NEWER': withVersion('1.0.120', 'main.N.dart.js') },
    });
    await runLifecycle(ahead.listeners.install);
    eq('  ...and so is one ahead of it', ahead.skipWaitingCalls, 0);

    // No floor published: the catch-all answers HTML, which must not be
    // mistaken for a floor of any kind.
    const noFloor = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: GOOD_ORIGIN,
      existingCaches: { 'gofoodbase-shell-OLD': withVersion('1.0.108', 'main.OLD.dart.js') },
    });
    await runLifecycle(noFloor.listeners.install);
    eq('an absent floor (HTML from the catch-all) promotes nothing', noFloor.skipWaitingCalls, 0);

    // A snapshot too old to carry version.json at all: unknown reads as older,
    // because the bias is towards rescuing a device that cannot ask.
    const noVersion = load({
      manifest: MANIFEST,
      critical: CRITICAL,
      origin: { ...GOOD_ORIGIN, 'force-update.json': json({ minVersion: '1.0.111' }) },
      existingCaches: {
        'gofoodbase-shell-ANCIENT': {
          'index.html': html(shellHtml('main.A.dart.js')),
          'main.A.dart.js': js('app'),
        },
      },
    });
    await runLifecycle(noVersion.listeners.install);
    eq('an unversioned snapshot is treated as below the floor', noVersion.skipWaitingCalls, 1);
  }

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
