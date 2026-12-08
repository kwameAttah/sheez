#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the Paystack keys/mode contract.
 *
 * THE CONTRACT: **keys and mode are separate concepts.** The System Console card
 * (PUT /api/sms/config/paystack → updatePaystackKeys) manages a tenant's own
 * Paystack *keys*. The collecting *mode* is the tenant's own choice on
 * /settings/payments (updateTenantPaystack). Saving keys must NEVER overwrite an
 * explicit mode.
 *
 * Bug this pins (reported as "it keeps going back to my own Paystack although I
 * keep changing it"): updatePaystackKeys used to force `paystackMode: 'OWN'`
 * whenever both keys were on file. Because that check falls back to the keys
 * ALREADY stored — and choosing CENTRAL deliberately leaves them on file — it was
 * permanently true, so every System Console save silently reverted the tenant's
 * explicit CENTRAL to OWN. The card has no mode selector, so it could never undo it.
 *
 * Only two narrow derivations survive: a legacy tenant with no mode stored yet
 * (null) is promoted to OWN once both keys are on file, and an OWN tenant whose
 * keys are both cleared falls back to CENTRAL (OWN without keys cannot resolve).
 *
 * Covers: explicit CENTRAL survives repeated console saves (A), explicit OWN
 * survives and demotes only when keys are cleared (A2), partial saves are not
 * falsely activated (B), the legacy null-mode path still promotes (C), and an
 * explicit CENTRAL still routes money to the platform gateway (D).
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator (which sets that var):
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-paystack-mode.ts'
 */

// Self-contained: encrypt()/decrypt() need a key; default one for the emulator so
// the run command doesn't have to remember it (getKey() reads this lazily).
process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { smsConfigService } from '../src/services/sms-config.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { encrypt } from '../src/lib/encryption.js';

/**
 * Seed (or clear) the CENTRAL Paystack gateway in platform_config/singleton, then
 * drop the 60s cache so the next read sees it. Keys are stored encrypted, exactly
 * as the super-admin route writes them.
 */
async function platformPaystack(
  keys: { isEnabled: boolean; publicKey: string; secretKey: string } | null,
) {
  const ref = appDb().collection('platform_config').doc('singleton');
  await ref.set(
    {
      paystackGatewayKeys: keys
        ? {
            isEnabled: keys.isEnabled,
            publicKey: encrypt(keys.publicKey),
            secretKey: encrypt(keys.secretKey),
          }
        : null,
    },
    { merge: true },
  );
  smsConfigService.__resetCentralCachesForTests();
}

let pass = 0;
let fail = 0;

function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

const cfgDoc = (tenant: string) => appDb().doc(`tenants/${tenant}/sms_config/config`);

async function readStored(tenant: string): Promise<Record<string, unknown>> {
  const snap = await cfgDoc(tenant).get();
  return (snap.data() as Record<string, unknown>) || {};
}

/** Run `fn` under a fresh tenant context, then best-effort-clean its config doc. */
async function scenario(
  title: string,
  tenant: string,
  fn: (tenant: string) => Promise<void>,
) {
  console.log(`\n== ${title} ==`);
  await tenantStorage.run({ tenantId: tenant, tenantSlug: tenant }, () => fn(tenant));
  await cfgDoc(tenant).delete().catch(() => {});
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  // ── A. THE REPORTED BUG. A tenant picks "Use Sheez's account" (CENTRAL) on
  //      the Payments page. Its own keys stay on file (a CENTRAL save never clears
  //      them). A SYSTEM_ADMIN then saves keys on the System Console card — which
  //      used to force paystackMode: 'OWN' whenever both keys were on file, silently
  //      clobbering the tenant's explicit choice back to OWN with no way to undo it.
  //      An explicit mode must now survive any number of System Console key saves.
  await scenario('A: explicit CENTRAL survives a System Console key save', 'test-ps-central', async (T) => {
    // A tenant can only BE on CENTRAL if the platform gateway actually works (guard E).
    await platformPaystack({ isEnabled: true, publicKey: 'pk_central', secretKey: 'sk_central' });
    // The tenant chooses CENTRAL and keeps its own keys on file.
    await smsConfigService.updateTenantPaystack(
      { mode: 'CENTRAL', paystackPublicKey: 'pk_test_ownA', paystackSecretKey: 'sk_test_ownA' },
      'tester');
    const seeded = await readStored(T);
    check('precondition: stored mode CENTRAL', seeded.paystackMode === 'CENTRAL',
      `got ${seeded.paystackMode}`);

    // SYSTEM_ADMIN re-saves the keys from the System Console (the exact action that
    // used to revert the tenant to OWN).
    const cfg = await smsConfigService.updatePaystackKeys(
      { paystackPublicKey: 'pk_test_ownA2', paystackSecretKey: 'sk_test_ownA2' }, 'tester');

    const stored = await readStored(T);
    check('stored paystackMode STAYS CENTRAL (the bug)', stored.paystackMode === 'CENTRAL',
      `got ${stored.paystackMode}`);
    check('keys were still saved', cfg.hasOwnPaystackKeys === true);
    check('but not routing to own keys', cfg.onlinePaymentsOwnKeys === false,
      `got ${cfg.onlinePaymentsOwnKeys}`);

    const order = await smsConfigService.getOrderPaystackKeys();
    check('order still managedCentrally', order.managedCentrally === true,
      `got ${order.managedCentrally}`);

    // Repeated saves must not erode the choice either.
    await smsConfigService.updatePaystackKeys({ paystackSecretKey: 'sk_test_ownA3' }, 'tester');
    const again = await readStored(T);
    check('still CENTRAL after a second console save', again.paystackMode === 'CENTRAL',
      `got ${again.paystackMode}`);

    // Clearing the keys must not flip a CENTRAL tenant either — it is already central.
    await smsConfigService.updatePaystackKeys(
      { paystackPublicKey: '', paystackSecretKey: '' }, 'tester');
    const clearedC = await readStored(T);
    check('CENTRAL + cleared keys → still CENTRAL', clearedC.paystackMode === 'CENTRAL',
      `got ${clearedC.paystackMode}`);
  });

  // ── A2. The mirror: an explicit OWN choice must equally survive console saves,
  //       but an OWN tenant left with NO keys cannot resolve, so it falls back to
  //       CENTRAL rather than sitting in a broken state.
  await scenario('A2: explicit OWN survives; OWN with no keys falls back', 'test-ps-own', async (T) => {
    await platformPaystack(null);
    await smsConfigService.updateTenantPaystack(
      { mode: 'OWN', paystackPublicKey: 'pk_own', paystackSecretKey: 'sk_own' }, 'tester');

    await smsConfigService.updatePaystackKeys(
      { paystackPublicKey: 'pk_own2', paystackSecretKey: 'sk_own2' }, 'tester');
    const s = await readStored(T);
    check('explicit OWN stays OWN after console save', s.paystackMode === 'OWN',
      `got ${s.paystackMode}`);

    const order = await smsConfigService.getOrderPaystackKeys();
    check('routes to the own account', order.managedCentrally === false,
      `got ${order.managedCentrally}`);
    check('publicKey decrypts to the latest own key', order.publicKey === 'pk_own2',
      `got ${order.publicKey}`);

    // Both keys cleared → OWN can no longer resolve → demote to CENTRAL.
    const cleared = await smsConfigService.updatePaystackKeys(
      { paystackPublicKey: '', paystackSecretKey: '' }, 'tester');
    check('clear both → no longer own keys', cleared.onlinePaymentsOwnKeys === false);
    const storedCleared = await readStored(T);
    check('OWN + cleared keys → demoted to CENTRAL', storedCleared.paystackMode === 'CENTRAL',
      `got ${storedCleared.paystackMode}`);
  });

  // ── B. Partial save must NOT falsely activate OWN; completing the pair does.
  await scenario('B: partial save is not falsely activated', 'test-ps-partial', async (T) => {
    await platformPaystack(null); // no central fallback, or "not ready" would be false
    const one = await smsConfigService.updatePaystackKeys({ paystackPublicKey: 'pk_only' }, 'tester');
    check('public-only save → not ready', one.onlinePaymentsReady === false,
      `got ${one.onlinePaymentsReady}`);
    const s1 = await readStored(T);
    check('public-only save → mode not OWN', s1.paystackMode !== 'OWN', `got ${s1.paystackMode}`);

    // Add the secret (public left blank → kept). Now the pair is complete.
    const two = await smsConfigService.updatePaystackKeys({ paystackSecretKey: 'sk_added' }, 'tester');
    check('completing the pair → ready', two.onlinePaymentsReady === true,
      `got ${two.onlinePaymentsReady}`);
    check('completing the pair → own keys', two.onlinePaymentsOwnKeys === true);
    const s2 = await readStored(T);
    check('completing the pair → mode OWN', s2.paystackMode === 'OWN', `got ${s2.paystackMode}`);
  });

  // ── C. Legacy tenant (paystackMode null) + both keys → still resolves (regression).
  await scenario('C: legacy null-mode + both keys → OWN', 'test-ps-legacy', async (T) => {
    await platformPaystack(null);
    const cfg = await smsConfigService.updatePaystackKeys(
      { paystackPublicKey: 'pk_legacy', paystackSecretKey: 'sk_legacy' }, 'tester');
    check('legacy null-mode resolves', cfg.onlinePaymentsReady === true, `got ${cfg.onlinePaymentsReady}`);
    const s = await readStored(T);
    check('legacy null-mode → mode OWN', s.paystackMode === 'OWN', `got ${s.paystackMode}`);
  });

  // ── D. Explicit CENTRAL (chosen via the tenant Payments page) is still honoured:
  //      own keys on file but money routes to the platform gateway. Proves the fix
  //      did not weaken the resolve gate.
  await scenario('D: explicit CENTRAL keeps routing central', 'test-ps-explicit', async (T) => {
    await platformPaystack({ isEnabled: true, publicKey: 'pk_central', secretKey: 'sk_central' });
    const cfg = await smsConfigService.updateTenantPaystack(
      { mode: 'CENTRAL', paystackPublicKey: 'pk_dx', paystackSecretKey: 'sk_dx' }, 'tester');
    check('keys on file (hasOwnPaystackKeys)', cfg.hasOwnPaystackKeys === true);
    check('but not routing to own keys', cfg.onlinePaymentsOwnKeys === false,
      `got ${cfg.onlinePaymentsOwnKeys}`);
    const order = await smsConfigService.getOrderPaystackKeys();
    check('order managedCentrally === true', order.managedCentrally === true,
      `got ${order.managedCentrally}`);
    const s = await readStored(T);
    check('stored paystackMode stays CENTRAL', s.paystackMode === 'CENTRAL', `got ${s.paystackMode}`);
  });

  // ── E. THE OUTAGE GUARD. Switching to CENTRAL while the platform gateway has no
  //      usable keys resolves order payments to NOTHING. On 2026-07-11 smoovie did
  //      exactly that, and because pay-on-delivery was off it could take no payment
  //      at all for 11 minutes. The switch must now be refused.
  await scenario('E: cannot switch to CENTRAL when the platform gateway has no keys', 'test-ps-guard', async (T) => {
    await platformPaystack(null); // gateway unconfigured
    await smsConfigService.updateTenantPaystack(
      { mode: 'OWN', paystackPublicKey: 'pk_g', paystackSecretKey: 'sk_g' }, 'tester');

    let threw = false;
    let msg = '';
    try {
      await smsConfigService.updateTenantPaystack({ mode: 'CENTRAL' }, 'tester');
    } catch (e: any) {
      threw = true;
      msg = e.message || '';
    }
    check('switch to CENTRAL is REFUSED', threw, 'it was allowed — the outage can recur');
    check('error explains why', /Sheez account isn't set up|stop your online payments/i.test(msg),
      `got "${msg}"`);

    const s = await readStored(T);
    check('mode stayed OWN', s.paystackMode === 'OWN', `got ${s.paystackMode}`);
    const order = await smsConfigService.getOrderPaystackKeys();
    check('payments still work', order.ready === true, `got ready=${order.ready}`);
  });

  // ── F. …but a properly configured gateway MUST still be selectable, or payouts
  //      could never be turned on at all.
  await scenario('F: CAN switch to CENTRAL once the gateway is configured', 'test-ps-ok', async (T) => {
    await smsConfigService.updateTenantPaystack(
      { mode: 'OWN', paystackPublicKey: 'pk_f', paystackSecretKey: 'sk_f' }, 'tester');
    await platformPaystack({ isEnabled: true, publicKey: 'pk_central', secretKey: 'sk_central' });

    await smsConfigService.updateTenantPaystack({ mode: 'CENTRAL' }, 'tester');
    const s = await readStored(T);
    check('mode switched to CENTRAL', s.paystackMode === 'CENTRAL', `got ${s.paystackMode}`);

    const order = await smsConfigService.getOrderPaystackKeys();
    check('payments route centrally', order.managedCentrally === true);
    check('and still resolve', order.ready === true, `got ready=${order.ready}`);
    check('using the CENTRAL public key', order.publicKey === 'pk_central', `got ${order.publicKey}`);
    await platformPaystack(null);
  });

  // ── G. The toggles are not the truth. "At least one payment method" passed while
  //      the only enabled method could not actually transact — which is how the
  //      storefront ended up unable to take any money.
  await scenario('G: cannot leave online-pay as the only method when it cannot transact', 'test-ps-inv', async (T) => {
    await platformPaystack(null);
    await settingsService.get(); // seed the settings doc
    // Online on, no usable Paystack anywhere (no own keys, no central).
    await cfgDoc(T).set({ paystackMode: 'CENTRAL' }, { merge: true });
    smsConfigService.__resetCentralCachesForTests();

    const keys = await smsConfigService.getOrderPaystackKeys();
    check('precondition: paystack does NOT resolve', keys.ready === false, `got ready=${keys.ready}`);

    let threw = false;
    let msg = '';
    try {
      await settingsService.update({ onlinePayEnabled: true, payOnDeliveryEnabled: false });
    } catch (e: any) {
      threw = true;
      msg = e.message || '';
    }
    check('turning pay-on-delivery OFF is REFUSED', threw, 'it was allowed — checkout could go dead');
    check('error names the real problem', /cannot take payments yet|no usable Paystack keys/i.test(msg),
      `got "${msg}"`);

    // Recovery must always be possible: turning pay-on-delivery back ON is allowed
    // even while payments are broken, or a store could get permanently stuck.
    let recovered = true;
    try {
      await settingsService.update({ payOnDeliveryEnabled: true });
    } catch {
      recovered = false;
    }
    check('but turning pay-on-delivery back ON is allowed (recovery)', recovered);
  });

  // ── H. A VALID key is not a LIVE key. Paystack TEST credentials pass every
  //      "usable?" check — GET /balance succeeds, the Test button goes green — but a
  //      store collecting through them cannot take a real card or momo payment. On
  //      2026-07-12 smoovie was switched to CENTRAL while the platform gateway held
  //      pk_test_ keys and, with pay-on-delivery off, spent the morning unable to
  //      collect a single real cedi while looking perfectly healthy. Presence +
  //      enabled is not enough.
  await scenario('H: cannot switch to CENTRAL while the gateway holds TEST keys', 'test-ps-test', async (T) => {
    await smsConfigService.updateTenantPaystack(
      { mode: 'OWN', paystackPublicKey: 'pk_live_own', paystackSecretKey: 'sk_live_own' }, 'tester');
    await platformPaystack({
      isEnabled: true,
      publicKey: 'pk_test_central',
      secretKey: 'sk_test_central',
    });

    let threw = false;
    let msg = '';
    try {
      await smsConfigService.updateTenantPaystack({ mode: 'CENTRAL' }, 'tester');
    } catch (e: any) {
      threw = true;
      msg = e.message || '';
    }
    check('switch to CENTRAL is REFUSED on test keys', threw,
      'it was allowed — a live store could silently stop taking real money');
    check('error names TEST keys', /TEST keys|pk_live_/i.test(msg), `got "${msg}"`);

    const s = await readStored(T);
    check('mode stayed OWN', s.paystackMode === 'OWN', `got ${s.paystackMode}`);

    // …and the moment real keys go in, the switch is allowed again.
    await platformPaystack({
      isEnabled: true,
      publicKey: 'pk_live_central',
      secretKey: 'sk_live_central',
    });
    await smsConfigService.updateTenantPaystack({ mode: 'CENTRAL' }, 'tester');
    const after = await readStored(T);
    check('LIVE keys → the switch is allowed', after.paystackMode === 'CENTRAL',
      `got ${after.paystackMode}`);

    const order = await smsConfigService.getOrderPaystackKeys();
    check('collects on the LIVE central key', order.publicKey === 'pk_live_central',
      `got ${order.publicKey}`);
    await platformPaystack(null);
  });

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
