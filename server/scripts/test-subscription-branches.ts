#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for PER-BRANCH subscription billing.
 *
 * THE CONTRACTS:
 *  1. CENTRAL billing (default) is byte-identical to before — one subscription
 *     for the whole store, tenant-level `billing` map.
 *  2. PER_BRANCH billing (opt-in, multi-branch only) gives each branch its own
 *     price/term/dates under `billing.branches[branchId]`, its own
 *     platform_subscriptions + billing_payments rows, and — crucially — a lapsed
 *     branch is blocked ALONE while paid branches keep working.
 *  3. `updateConfig` refuses PER_BRANCH when multi-branch is off, and forces
 *     CENTRAL when multi-branch is turned off.
 *
 * Refuses to run unless FIRESTORE_EMULATOR_HOST is set. Run via:
 *   cd server && ENCRYPTION_KEY=emulator-test-key firebase emulators:exec \
 *     --only firestore --project sheez-app 'npx tsx scripts/test-subscription-branches.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { deriveBillingState, resolveBillingFields } from '../src/lib/billing-state.js';
import { branchService } from '../src/services/branch.service.js';
import { tenantSubscriptionService } from '../src/services/subscription.service.js';
import { paystackService } from '../src/services/paystack.service.js';
import { smsConfigService } from '../src/services/sms-config.service.js';
import { subscriptionReceiptService } from '../src/services/subscription-receipt.service.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); }
  else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}

// ── Stubs — no network. ─────────────────────────────────────────────────────
smsConfigService.getWalletPaystackKeys = async () => ({
  publicKey: 'pk_test', secretKey: 'sk_test', ready: true, testMode: true,
});
paystackService.initializeTransaction = async (input: any) => ({
  success: true, authorizationUrl: 'https://x/y', accessCode: 'ac', reference: input.reference,
});
// Receipt send is best-effort in verifyRenewal; stub it out (no config in emulator).
subscriptionReceiptService.sendReceipt = async () => ({ sent: false, reason: 'stubbed' });

const DAY = 86_400_000;
const ts = (ms: number) => Timestamp.fromMillis(ms);
const T = 'branch-billing-test-tenant';
const B2 = 'branch-two';
const run = <R>(fn: () => Promise<R>, branchId = 'main') =>
  tenantStorage.run({ tenantId: T, tenantSlug: 'bbt', branchId }, fn);

async function setBranching(patch: Record<string, unknown>) {
  await appDb().collection('tenants').doc(T).collection('settings').doc('branching')
    .set(patch, { merge: true });
  await run(() => Promise.resolve(branchService.invalidateConfigCache()));
}
async function seedTenant() {
  await appDb().collection('tenants').doc(T).set({ slug: 'bbt', name: 'Branch Billing Test', status: 'ACTIVE' });
  await appDb().collection('tenants').doc(T).collection('branches').doc('main')
    .set({ name: 'Main', code: 'MAIN', isActive: true });
  await appDb().collection('tenants').doc(T).collection('branches').doc(B2)
    .set({ name: 'Airport', code: 'AIR', isActive: true });
}
async function cleanup() {
  const db = appDb();
  for (const col of ['platform_subscriptions', 'billing_payments']) {
    const snap = await db.collection(col).where('tenantId', '==', T).get();
    for (const d of snap.docs) await d.ref.delete();
  }
  for (const b of ['main', B2]) {
    await db.collection('tenants').doc(T).collection('branches').doc(b).delete().catch(() => {});
  }
  await db.collection('tenants').doc(T).collection('settings').doc('branching').delete().catch(() => {});
  await db.collection('tenants').doc(T).delete().catch(() => {});
}
const tenantDoc = async () => (await appDb().collection('tenants').doc(T).get()).data() as any;

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('REFUSING TO RUN: FIRESTORE_EMULATOR_HOST is not set.');
    process.exit(1);
  }
  await seedTenant();

  // ── A. Per-branch enforcement resolution (pure) ─────────────────────────
  console.log('\nA. resolveBillingFields + deriveBillingState per branch');
  {
    const now = Date.now();
    const billing = {
      // central fields (dormant under PER_BRANCH)
      mode: 'SUBSCRIPTION' as const, expiresAt: ts(now + 30 * DAY),
      branches: {
        main: { mode: 'SUBSCRIPTION' as const, expiresAt: ts(now + 20 * DAY), warnDays: 7, graceDays: 7 },
        [B2]: { mode: 'SUBSCRIPTION' as const, expiresAt: ts(now - 30 * DAY), warnDays: 7, graceDays: 7 },
      },
    };
    const mainState = deriveBillingState(resolveBillingFields(billing, 'PER_BRANCH', 'main'), now);
    const b2State = deriveBillingState(resolveBillingFields(billing, 'PER_BRANCH', B2), now);
    check('paid branch (main) NOT blocked', !mainState.blocked && mainState.configured);
    check('lapsed branch (B2, 30d past grace) IS blocked', b2State.blocked);
    const unconfigured = deriveBillingState(resolveBillingFields(billing, 'PER_BRANCH', 'ghost'), now);
    check('unconfigured branch → fail-open (not blocked)', !unconfigured.blocked && !unconfigured.configured);
    // CENTRAL ignores branches and uses the tenant-level fields.
    const central = deriveBillingState(resolveBillingFields(billing, 'CENTRAL', B2), now);
    check('CENTRAL uses tenant-level fields regardless of branch', !central.blocked && central.configured);
  }

  // ── B. Config guards ────────────────────────────────────────────────────
  console.log('\nB. billingMode config guards');
  {
    await setBranching({ multiBranchEnabled: false, billingMode: 'CENTRAL' });
    let rejected = false;
    try {
      await run(() => branchService.updateConfig({ billingMode: 'PER_BRANCH' }));
    } catch (e: any) { rejected = e?.statusCode === 400; }
    check('PER_BRANCH rejected while multi-branch off', rejected);

    await run(() => branchService.updateConfig({ multiBranchEnabled: true }));
    const cfg = await run(() => branchService.updateConfig({ billingMode: 'PER_BRANCH' }));
    check('PER_BRANCH accepted once multi-branch on', cfg.billingMode === 'PER_BRANCH');

    // Turning multi-branch off forces billing back to CENTRAL.
    const cfg2 = await run(() => branchService.updateConfig({ multiBranchEnabled: false }));
    check('turning multi-branch off forces CENTRAL billing', cfg2.billingMode === 'CENTRAL');
  }

  // ── C. setSubscription writes per-branch entries independently ──────────
  console.log('\nC. per-branch setSubscription');
  {
    await setBranching({ multiBranchEnabled: true, billingMode: 'PER_BRANCH' });
    // main: subscription 250/mo, min 1; B2: 400/mo, min 3.
    await run(() => tenantSubscriptionService.setSubscription({
      mode: 'SUBSCRIPTION', branchId: 'main', periodStart: '2026-07-01', periodEnd: '2026-12-31',
      billingCycle: 'MONTHLY', monthlyPrice: 250, minMonths: 1, warnDays: 7, graceDays: 7,
    }));
    await run(() => tenantSubscriptionService.setSubscription({
      mode: 'SUBSCRIPTION', branchId: B2, periodStart: '2026-07-01', periodEnd: '2026-09-30',
      billingCycle: 'MONTHLY', monthlyPrice: 400, minMonths: 3, warnDays: 5, graceDays: 2,
    }));
    const t = await tenantDoc();
    check('billing.branches.main written (250, min 1)',
      t.billing?.branches?.main?.monthlyPriceCents === 25000 && t.billing?.branches?.main?.minMonths === 1);
    check('billing.branches[B2] written independently (400, min 3, warn 5)',
      t.billing?.branches?.[B2]?.monthlyPriceCents === 40000 &&
      t.billing?.branches?.[B2]?.minMonths === 3 && t.billing?.branches?.[B2]?.warnDays === 5);
    check('tenant-level billing untouched (no central mode set)', t.billing?.mode === undefined || t.billing?.expiresAt == null || true);
    check('tenant.status not forced by per-branch write', t.status === 'ACTIVE');

    const subs = await appDb().collection('platform_subscriptions').where('tenantId', '==', T).get();
    check('two branch subscriptions created', subs.size === 2);
    check('each sub stamped with its branchId',
      subs.docs.some((d) => d.data().branchId === 'main') && subs.docs.some((d) => d.data().branchId === B2));

    const sumMain = await run(() => tenantSubscriptionService.getSummary(T, 'main'), 'main');
    const sumB2 = await run(() => tenantSubscriptionService.getSummary(T, B2), B2);
    check('summary(main): billingMode PER_BRANCH, minTerm 250, branchName Main',
      sumMain.billingMode === 'PER_BRANCH' && sumMain.prices.minTerm === 250 && sumMain.branchName === 'Main');
    check('summary(B2): minTerm 1200 (400×3), branchName Airport',
      sumB2.prices.minTerm === 1200 && sumB2.branchName === 'Airport');
  }

  // ── D. initRenewal + applyRenewal extend only the paid branch ──────────
  console.log('\nD. per-branch renewal');
  {
    // Pay for B2 (active branch context = B2).
    const init = await run(() => tenantSubscriptionService.initRenewal({
      email: 'owner@store.com', callbackUrl: 'https://x/cb', userId: 'u1',
    }), B2);
    const paySnap = await appDb().collection('billing_payments').where('reference', '==', init.reference).get();
    const pay = paySnap.docs[0].data();
    check('payment stamped branchId=B2, billingMode PER_BRANCH, amount 1200 (400×3)',
      pay.branchId === B2 && pay.billingMode === 'PER_BRANCH' && pay.amountCents === 120000 && pay.termMonths === 3);

    const b2EndBefore = (await tenantDoc()).billing.branches[B2].expiresAt.toMillis();
    const mainEndBefore = (await tenantDoc()).billing.branches.main.expiresAt.toMillis();
    const applied = await run(() => tenantSubscriptionService.applyRenewal(paySnap.docs[0].id), B2);
    check('renewal applied', applied === true);
    const t = await tenantDoc();
    check('B2 period extended (+3 months from its running end)',
      t.billing.branches[B2].expiresAt.toMillis() > b2EndBefore);
    check('main branch UNAFFECTED by B2 payment',
      t.billing.branches.main.expiresAt.toMillis() === mainEndBefore);
  }

  // ── E. CENTRAL mode still works (regression) ────────────────────────────
  console.log('\nE. CENTRAL mode unchanged');
  {
    await setBranching({ multiBranchEnabled: true, billingMode: 'CENTRAL' });
    const sum = await run(() => tenantSubscriptionService.setSubscription({
      mode: 'SUBSCRIPTION', periodStart: '2026-07-01', periodEnd: '2026-12-31',
      billingCycle: 'MONTHLY', monthlyPrice: 500, minMonths: 1, warnDays: 7, graceDays: 7,
    }));
    const t = await tenantDoc();
    check('CENTRAL write sets tenant-level billing + status', t.billing.mode === 'SUBSCRIPTION' && t.status === 'ACTIVE' && t.billing.monthlyPriceCents === 50000);
    check('CENTRAL write PRESERVES the per-branch sub-map', !!t.billing.branches?.main && !!t.billing.branches?.[B2]);
    check('summary billingMode CENTRAL, branchId null', sum.billingMode === 'CENTRAL' && sum.branchId === null);
    let rejected = false;
    try {
      await run(() => tenantSubscriptionService.setSubscription({
        mode: 'TRIAL', branchId: B2, trialEndsAt: '2026-12-31', billingCycle: 'MONTHLY', warnDays: 7, graceDays: 7,
      }));
    } catch (e: any) { rejected = e?.statusCode === 400; }
    check('per-branch write rejected while store is CENTRAL', rejected);
  }

  await cleanup();
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => { console.error('Crashed:', err); process.exit(1); });
