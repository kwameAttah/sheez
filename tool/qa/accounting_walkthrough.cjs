/**
 * LOCAL QA: drives the Accounting module end-to-end in headless Chromium
 * against the Firebase emulators + a local server (never production).
 *
 *   firebase emulators:start --only firestore,auth --project gofoodbase
 *   cd server && FIRESTORE_EMULATOR_HOST=127.0.0.1:8181 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
 *     npx tsx scripts/qa/seed-accounting-demo.ts
 *   cd server && FIRESTORE_EMULATOR_HOST=127.0.0.1:8181 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
 *     GCLOUD_PROJECT=gofoodbase PORT=3000 npx tsx src/index.ts
 *   cd foodbase-mobile && flutter build web --no-web-resources-cdn \
 *     --dart-define=USE_FIREBASE_EMULATORS=true --dart-define=APP_VERSION=1.0.0
 *   node tool/qa/serve_local.cjs "$PWD/build/web"          # :8080, proxies /api → :3000
 *   node tool/qa/accounting_walkthrough.cjs /tmp/shots     # screenshots land here
 *
 * Flutter web paints to a canvas, so the script turns on the semantics tree
 * and drives it; text goes in with click-then-type (fill() lands in the wrong
 * field), and pages are reached in-app via history (a full reload signs the
 * emulator session out).
 */
const { chromium } = require('playwright');
const OUT = process.argv[2];
const BASE = 'http://localhost:8080';
const log = (...a) => console.log(new Date().toISOString().slice(11, 19), ...a);

async function enableSemantics(page) {
  await page.waitForSelector('flt-semantics-placeholder, flt-semantics', { timeout: 30000, state: 'attached' });
  await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
  await page.waitForTimeout(800);
}
async function go(page, path, wait = 3500) {
  // Close any open sheet/dialog the way a person would, then navigate in-app
  // (no reload): the router follows the browser history.
  await page.keyboard.press('Escape');
  await page.waitForTimeout(500);
  await page.evaluate((p) => {
    window.history.pushState({ serialCount: Date.now() % 100000, state: null }, '', p);
    window.dispatchEvent(new PopStateEvent('popstate', { state: window.history.state }));
  }, path);
  await page.waitForTimeout(wait);
  await enableSemantics(page);
}
function node(page, text, role = 'button') {
  return page.locator(`flt-semantics[role="${role}"]`).filter({ hasText: text }).last();
}
async function click(page, text, role = 'button') {
  const n = node(page, text, role);
  await n.waitFor({ timeout: 15000 });
  await n.click();
  await page.waitForTimeout(1200);
}
async function shot(page, name) {
  await page.screenshot({ path: `${OUT}/${name}.png` });
  log('shot', name);
}
async function texts(page) {
  return page.$$eval('flt-semantics', (els) => els.map((e) => e.getAttribute('aria-label') || '').concat(els.map((e) => e.textContent || '')).join(' | '));
}
async function typeInto(page, selector, text, nth = 0) {
  const l = page.locator(selector).nth(nth);
  await l.waitFor({ timeout: 20000, state: 'attached' });
  await l.click({ force: true });
  await page.waitForTimeout(400);
  await page.keyboard.press('Control+A');
  await page.keyboard.type(text, { delay: 20 });
  await page.waitForTimeout(400);
}
async function login(page, email) {
  await page.goto(BASE + '/login');
  await page.waitForTimeout(8000);
  await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
  await page.waitForTimeout(1000);
  for (const [sel, v] of [['input[aria-label="Email"]', email], ['input[aria-label="Password"]', 'Passw0rd!']]) {
    await page.locator(sel).click({ force: true });
    await page.waitForTimeout(300);
    await page.keyboard.type(v, { delay: 20 });
  }
  await page.locator('flt-semantics[role="button"]').filter({ hasText: 'Sign in' }).click();
  await page.waitForTimeout(9000);
  if (page.url().includes('/login')) throw new Error('still on login');
}

(async () => {
  const browser = await chromium.launch({ proxy: { server: process.env.HTTPS_PROXY, bypass: 'localhost,127.0.0.1' } });
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 860 }, deviceScaleFactor: 1 });
  const page = await ctx.newPage();
  page.on('console', (m) => { if (m.type() === 'error') log('console:', m.text().slice(0, 160)); });
  page.on('response', (r) => { if (r.url().includes('/api/accounting') && r.status() >= 400) log('API', r.status(), r.url()); });
  const step = async (name, fn) => {
    try { await fn(); log('OK  ', name); } catch (e) { log('FAIL', name, String(e).slice(0, 300)); await shot(page, `fail-${name.replace(/\W+/g, '-')}`); }
  };

  await step('login as owner', () => login(page, 'owner@demo.test'));
  await step('nav shows Accounting group', async () => {
    await shot(page, '01-after-login');
  });
  await step('setup screen', async () => {
    await go(page, '/accounting');
    await shot(page, '02-setup');
    await click(page, 'Set up my books');
    await page.waitForTimeout(6000);
    await shot(page, '03-overview-after-setup');
    const t = await texts(page);
    if (!/Balanced/.test(t)) throw new Error('no Balanced tile: ' + t.slice(0, 400));
  });
  await step('approvals: till short GHS 10', async () => {
    await go(page, '/accounting/approvals');
    await shot(page, '04-approvals');
    await click(page, 'See lines');
    await page.waitForTimeout(2000);
    await shot(page, '05-till-journal-sheet');
    await click(page, 'Approve and post');
    await page.waitForTimeout(2500);
    await shot(page, '06-after-approve');
  });
  await step('journals list', async () => {
    await go(page, '/accounting/journals');
    await shot(page, '07-journals');
    await page.locator('flt-semantics').filter({ hasText: /^Sale RCP/ }).first().click();
    await page.waitForTimeout(2500);
    await shot(page, '07b-sale-journal-sheet');
  });
  await step('manual journal (owner capital, above threshold)', async () => {
    await go(page, '/accounting/journals/new');
    await typeInto(page, 'input[aria-label^="Description"]', 'Owner capital: opening bank balance');
    await typeInto(page, 'input[aria-label^="Reason"]', 'Opening balances at start of books');
    // line 1
    await page.locator('flt-semantics[role="button"]').filter({ hasText: 'Choose account' }).first().click();
    await page.waitForTimeout(1200);
    await page.waitForTimeout(800);
    await typeInto(page, 'input[aria-label="Search by code or name"], input', '1020', 0);
    await page.waitForTimeout(800);
    await click(page, 'Bank account');
    await typeInto(page, 'input[aria-label="Debit"]', '5000', 0);
    // line 2
    await click(page, 'Choose account');
    await page.waitForTimeout(800);
    await typeInto(page, 'input[aria-label="Search by code or name"], input', '3000', 0);
    await page.waitForTimeout(800);
    await click(page, "Owner's capital");
    await typeInto(page, 'input[aria-label="Credit"]', '5000', 1);
    await page.waitForTimeout(1200);
    await shot(page, '08-journal-editor-balanced');
    await click(page, 'Submit for approval');
    await page.waitForTimeout(3000);
    await shot(page, '09-after-submit');
  });

  // Second person approves it.
  const ctx2 = await browser.newContext({ viewport: { width: 1280, height: 860 } });
  const p2 = await ctx2.newPage();
  await step('accountant approves the owner journal', async () => {
    await login(p2, 'accountant@demo.test');
    await go(p2, '/accounting/approvals');
    await p2.screenshot({ path: `${OUT}/10-accountant-approvals.png` });
    const n = p2.locator('flt-semantics[role="button"]').filter({ hasText: /^Approve$/ }).first();
    await n.click();
    await p2.waitForTimeout(3000);
    await p2.screenshot({ path: `${OUT}/11-accountant-approved.png` });
  });

  await step('trial balance', async () => {
    await go(page, '/accounting/trial-balance');
    await shot(page, '12-trial-balance');
    const t = await texts(page);
    if (!/Balanced/.test(t)) throw new Error('TB not balanced');
  });
  await step('general ledger: till cash', async () => {
    await go(page, '/accounting/ledger?account=1000');
    await shot(page, '13-ledger-cash');
  });
  await step('chart of accounts', async () => {
    await go(page, '/accounting/accounts');
    await shot(page, '14-chart');
  });
  await step('periods & settings', async () => {
    await go(page, '/accounting/settings');
    await shot(page, '15-periods');
    await page.locator('flt-semantics').filter({ hasText: /^Limits$/ }).last().click();
    await page.waitForTimeout(2000);
    await shot(page, '16-limits');
    await page.locator('flt-semantics').filter({ hasText: /^Posting$/ }).last().click();
    await page.waitForTimeout(2000);
    await shot(page, '17-posting');
  });
  await step('overview after everything', async () => {
    await go(page, '/accounting');
    await shot(page, '18-overview-final');
  });

  // Phone width.
  const phone = await browser.newContext({ viewport: { width: 360, height: 780 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
  const pp = await phone.newPage();
  await step('phone: overview + trial balance + journal sheet', async () => {
    await login(pp, 'owner@demo.test');
    await go(pp, '/accounting');
    await pp.screenshot({ path: `${OUT}/19-phone-overview.png` });
    await go(pp, '/accounting/trial-balance');
    await pp.screenshot({ path: `${OUT}/20-phone-trial-balance.png` });
    await go(pp, '/accounting/journals');
    await pp.screenshot({ path: `${OUT}/21-phone-journals.png` });
  });
  await browser.close();
})();
