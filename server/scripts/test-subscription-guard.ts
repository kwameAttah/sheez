#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for in-app subscription management.
 *
 * THE CONTRACTS:
 *  1. **Enforcement math is exact and fail-open.** warn → grace → blocked derive
 *     from the denormalized tenants/{id}.billing map; an unconfigured tenant is
 *     never warned or blocked, and the guard's path allowlist keeps the pay/fix
 *     surfaces reachable while blocked.
 *  2. **A renewal is applied exactly once.** The webhook and the client's
 *     "I've paid" verify race routinely (Paystack fires the webhook during the
 *     redirect); the PENDING→SUCCESS flip is claimed inside one transaction that
 *     also writes the entitlement, so a payment can never extend the period twice.
 *  3. **Paying on TRIAL converts; paying while ACTIVE extends from the running
 *     period's end; calendar-month addition clamps (Jan 31 + 1mo = Feb 28/29).**
 *  4. **The System PUT denormalizes correctly** — tenant status, trialEndsAt,
 *     billing map and platform_subscriptions stay in sync (switching to TRIAL
 *     expires stray ACTIVE subs so the hirobase console stays coherent).
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator (which sets that var):
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-subscription-guard.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import {
  addMonths,
  deriveBillingState,
  endOfDayUtc,
  startOfDayUtc,
} from '../src/lib/billing-state.js';
import { isBillingExempt } from '../src/middleware/subscriptionGuard.js';
import { tenantSubscriptionService } from '../src/services/subscription.service.js';
import { paystackService } from '../src/services/paystack.service.js';
import { smsConfigService } from '../src/services/sms-config.service.js';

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

// ── Stubs — NOTHING in this file may reach the network. ─────────────────────
smsConfigService.getWalletPaystackKeys = async () => ({
  publicKey: 'pk_test_central',
  secretKey: 'sk_test_central',
  ready: true,
  testMode: true,
});
paystackService.verifyTransaction = async (reference: string) => ({
  success: true,
  status: 'success',
  amount: 250,
  reference,
});
paystackService.initializeTransaction = async (input: any) => ({
  success: true,
  authorizationUrl: 'https://checkout.example/test',
  accessCode: 'ac_test',
  reference: input.reference,
});

const DAY = 86_400_000;
const ts = (ms: number) => Timestamp.fromMillis(ms);

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error(
      'REFUSING TO RUN: FIRESTORE_EMULATOR_HOST is not set — this script seeds and ' +
        'mutates tenants/subscriptions and must never touch production Firestore.',
    );
    process.exit(1);
  }
  const db = appDb();

  // ── A. Window derivation (pure) ─────────────────────────────────────────
  console.log('\nA. deriveBillingState windows');
  {
    const now = Date.UTC(2026, 6, 17, 12, 0, 0); // 2026-07-17T12:00Z
    const b = (expiresOffsetDays: number, warnDays = 7, graceDays = 7) => ({
      mode: 'SUBSCRIPTION' as const,
      expiresAt: ts(now + expiresOffsetDays * DAY),
      warnDays,
      graceDays,
    });

    const unconfigured = deriveBillingState(null, now);
    check(
      'unconfigured (no map) → nothing active',
      !unconfigured.configured &&
        !unconfigured.warningActive &&
        !unconfigured.inGrace &&
        !unconfigured.blocked &&
        unconfigured.daysLeft === null,
    );
    check(
      'null expiresAt → unconfigured',
      !deriveBillingState({ mode: 'TRIAL', expiresAt: null }, now).configured,
    );

    const calm = deriveBillingState(b(10), now);
    check('10d out (warn 7) → calm', calm.configured && !calm.warningActive && !calm.blocked);

    const warn = deriveBillingState(b(3), now);
    check('3d out (warn 7) → warning, not grace', warn.warningActive && !warn.inGrace && !warn.blocked);
    check('3d out daysLeft = 3', warn.daysLeft === 3, `got ${warn.daysLeft}`);

    const edgeWarn = deriveBillingState(b(7), now);
    check('exactly warnDays out → warning starts', edgeWarn.warningActive);

    const grace = deriveBillingState(b(-2), now);
    check('2d past expiry (grace 7) → inGrace + warning', grace.inGrace && grace.warningActive && !grace.blocked);
    check('2d past expiry daysLeft = -2', grace.daysLeft === -2, `got ${grace.daysLeft}`);

    const blockedEdge = deriveBillingState(b(-7), now);
    check('exactly grace end → blocked', blockedEdge.blocked && !blockedEdge.inGrace);

    const zeroZero = deriveBillingState(b(-0.0001, 0, 0), now);
    check('warn 0 + grace 0 → blocked the instant it expires', zeroZero.blocked);

    const zeroWarnCalm = deriveBillingState(b(1, 0, 0), now);
    check('warn 0, not yet expired → no warning', !zeroWarnCalm.warningActive && !zeroWarnCalm.blocked);

    const negDefaults = deriveBillingState(
      { mode: 'TRIAL', expiresAt: ts(now - 8 * DAY), warnDays: -3, graceDays: Number.NaN },
      now,
    );
    check('garbage warn/grace fall back to defaults (8d past, grace 7) → blocked', negDefaults.blocked);
  }

  // ── B. Guard path allowlist ─────────────────────────────────────────────
  console.log('\nB. isBillingExempt allowlist');
  {
    check('/subscription exempt', isBillingExempt('/subscription'));
    check('/subscription/verify/x exempt', isBillingExempt('/subscription/verify/sub-renew-1'));
    check('/system/subscription exempt', isBillingExempt('/system/subscription'));
    check('/auth/login exempt', isBillingExempt('/auth/login'));
    check('/products NOT exempt', !isBillingExempt('/products'));
    check('/settings NOT exempt', !isBillingExempt('/settings'));
    check('/subscriptionsX NOT exempt (no prefix bleed)', !isBillingExempt('/subscriptionsX'));
    check('/systemic NOT exempt (no prefix bleed)', !isBillingExempt('/systemic'));
  }

  // ── C. addMonths calendar math ──────────────────────────────────────────
  console.log('\nC. addMonths clamping');
  {
    const jan31 = new Date(Date.UTC(2026, 0, 31, 23, 59, 59, 999));
    const feb = addMonths(jan31, 1);
    check('Jan 31 2026 + 1mo = Feb 28 (2026 not leap)', feb.toISOString().startsWith('2026-02-28'));
    const jan31Leap = new Date(Date.UTC(2028, 0, 31));
    check(
      'Jan 31 2028 + 1mo = Feb 29 (leap)',
      addMonths(jan31Leap, 1).toISOString().startsWith('2028-02-29'),
    );
    const feb29 = new Date(Date.UTC(2028, 1, 29));
    check(
      'Feb 29 2028 + 12mo = Feb 28 2029',
      addMonths(feb29, 12).toISOString().startsWith('2029-02-28'),
    );
    const may15 = new Date(Date.UTC(2026, 4, 15, 10, 30));
    check('May 15 + 1mo = Jun 15 (time preserved)', addMonths(may15, 1).toISOString() === '2026-06-15T10:30:00.000Z');
    const aug31 = new Date(Date.UTC(2026, 7, 31));
    check('Aug 31 + 6mo = Feb 28 2027 (clamped)', addMonths(aug31, 6).toISOString().startsWith('2027-02-28'));
    check('startOfDayUtc', startOfDayUtc('2026-07-01').toISOString() === '2026-07-01T00:00:00.000Z');
    check('endOfDayUtc', endOfDayUtc('2026-07-31').toISOString() === '2026-07-31T23:59:59.999Z');
  }

  // ── Seed helpers ─────────────────────────────────────────────────────────
  const T1 = 'sub-guard-test-tenant';
  const runInTenant = <T>(fn: () => Promise<T>) =>
    tenantStorage.run({ tenantId: T1, tenantSlug: 'sub-guard-test' }, fn);

  async function resetTenant(data: Record<string, unknown>) {
    // Wipe this test tenant's subs + payments, then write the tenant doc fresh.
    for (const col of ['platform_subscriptions', 'billing_payments']) {
      const snap = await db.collection(col).where('tenantId', '==', T1).get();
      for (const d of snap.docs) await d.ref.delete();
    }
    await db.collection('tenants').doc(T1).set({
      slug: 'sub-guard-test',
      name: 'Sub Guard Test',
      ...data,
    });
  }

  async function seedPendingPayment(
    reference: string,
    termMonths = 1,
  ) {
    const ref = db.collection('billing_payments').doc();
    await ref.set({
      tenantId: T1,
      subscriptionId: null,
      provider: 'PAYSTACK',
      reference,
      amountCents: 25000 * termMonths,
      currency: 'GHS',
      billingCycle: 'MONTHLY',
      termMonths,
      status: 'PENDING',
      description: 'test renewal',
      isTest: true,
      userId: 'test-user',
      periodStart: null,
      periodEnd: null,
      createdAt: Timestamp.now(),
      paidAt: null,
    });
    return ref;
  }

  // ── D. Concurrent applyRenewal applies exactly once ─────────────────────
  console.log('\nD. webhook/verify race → single extension');
  {
    // Aug 31 2030: must stay in the FUTURE vs the real clock (applyRenewal reads
    // `new Date()`), or the renewal starts today instead. 2026 rotted on Sep 1.
    const periodEnd = Date.UTC(2030, 7, 31, 23, 59, 59, 999);
    await resetTenant({ status: 'ACTIVE', trialEndsAt: null });
    const subRef = db.collection('platform_subscriptions').doc();
    await subRef.set({
      tenantId: T1,
      planId: 'standard',
      billingCycle: 'MONTHLY',
      status: 'ACTIVE',
      currentPeriodStart: ts(Date.UTC(2030, 6, 31)),
      currentPeriodEnd: ts(periodEnd),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });
    const payRef = await seedPendingPayment('sub-renew-race-1');

    const results = await Promise.all([
      tenantSubscriptionService.applyRenewal(payRef.id),
      tenantSubscriptionService.applyRenewal(payRef.id),
    ]);
    check(
      'exactly one of two concurrent applies wins',
      results.filter(Boolean).length === 1,
      `got ${JSON.stringify(results)}`,
    );

    const subAfter = (await subRef.get()).data()!;
    const endAfter = (subAfter.currentPeriodEnd as Timestamp).toDate();
    check(
      'period extended exactly one month (Aug 31 → Sep 30, clamped)',
      endAfter.toISOString().startsWith('2030-09-30'),
      `got ${endAfter.toISOString()}`,
    );
    const payAfter = (await payRef.get()).data()!;
    check('payment SUCCESS with periodEnd stamped', payAfter.status === 'SUCCESS' && !!payAfter.periodEnd);
    const tenantAfter = (await db.collection('tenants').doc(T1).get()).data()!;
    check(
      'tenant billing.expiresAt mirrors new period end',
      (tenantAfter.billing?.expiresAt as Timestamp)?.toDate().toISOString().startsWith('2030-09-30'),
    );
    check(
      'third apply is a no-op',
      (await tenantSubscriptionService.applyRenewal(payRef.id)) === false,
    );
  }

  // ── E. Trial conversion + extension bases ────────────────────────────────
  console.log('\nE. trial conversion & extension bases');
  {
    // TRIAL tenant pays → ACTIVE now, trial cleared, period starts today.
    await resetTenant({
      status: 'TRIAL',
      trialEndsAt: ts(Date.now() + 5 * DAY),
      billing: {
        mode: 'TRIAL',
        expiresAt: ts(Date.now() + 5 * DAY),
        warnDays: 10,
        graceDays: 3,
        warnMessage: 'custom warn',
        monthlyPriceCents: 25000,
        minMonths: 1,
        updatedAt: Timestamp.now(),
      },
    });
    const payRef = await seedPendingPayment('sub-renew-trial-1');
    const applied = await tenantSubscriptionService.applyRenewal(payRef.id);
    const tenant = (await db.collection('tenants').doc(T1).get()).data()!;
    const subs = await db.collection('platform_subscriptions').where('tenantId', '==', T1).get();
    const sub = subs.docs[0]?.data();
    check('trial payment applied', applied === true);
    check('tenant → ACTIVE, trialEndsAt cleared', tenant.status === 'ACTIVE' && tenant.trialEndsAt === null);
    check('subscription doc created ACTIVE', subs.size === 1 && sub?.status === 'ACTIVE');
    const startMs = (sub?.currentPeriodStart as Timestamp)?.toMillis() ?? 0;
    const endMs = (sub?.currentPeriodEnd as Timestamp)?.toMillis() ?? 0;
    check('period starts ~now', Math.abs(startMs - Date.now()) < 5 * 60_000, `start ${new Date(startMs).toISOString()}`);
    check('period ends ~1 month out', endMs > Date.now() + 27 * DAY && endMs < Date.now() + 32 * DAY);
    check(
      'warn/grace/message/prices carried through conversion',
      tenant.billing?.warnDays === 10 &&
        tenant.billing?.graceDays === 3 &&
        tenant.billing?.warnMessage === 'custom warn' &&
        tenant.billing?.monthlyPriceCents === 25000 &&
        tenant.billing?.minMonths === 1,
    );
    check('billing.mode flips to SUBSCRIPTION', tenant.billing?.mode === 'SUBSCRIPTION');

    // Expired subscription pays → extends from NOW, not from the stale end.
    const staleEnd = Date.now() - 10 * DAY;
    await resetTenant({ status: 'ACTIVE', trialEndsAt: null });
    const subRef = db.collection('platform_subscriptions').doc();
    await subRef.set({
      tenantId: T1,
      planId: 'standard',
      billingCycle: 'MONTHLY',
      status: 'ACTIVE',
      currentPeriodStart: ts(staleEnd - 30 * DAY),
      currentPeriodEnd: ts(staleEnd),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });
    const payRef2 = await seedPendingPayment('sub-renew-expired-1');
    await tenantSubscriptionService.applyRenewal(payRef2.id);
    const subAfter = (await subRef.get()).data()!;
    const end2 = (subAfter.currentPeriodEnd as Timestamp).toMillis();
    check(
      'expired sub extends from now (not stale end)',
      end2 > Date.now() + 27 * DAY,
      `got ${new Date(end2).toISOString()}`,
    );
    const start2 = (subAfter.currentPeriodStart as Timestamp).toMillis();
    check('expired sub period start resets to ~now', Math.abs(start2 - Date.now()) < 5 * 60_000);

    // A 6-month term payment extends the period by exactly 6 calendar months.
    await resetTenant({ status: 'ACTIVE', trialEndsAt: null });
    const sub6Ref = db.collection('platform_subscriptions').doc();
    const runningEnd = Date.UTC(2030, 7, 31, 23, 59, 59, 999); // Aug 31 2030, in the future
    await sub6Ref.set({
      tenantId: T1,
      planId: 'standard',
      billingCycle: 'MONTHLY',
      status: 'ACTIVE',
      currentPeriodStart: ts(Date.UTC(2030, 6, 31)),
      currentPeriodEnd: ts(runningEnd),
      createdAt: Timestamp.now(),
      updatedAt: Timestamp.now(),
    });
    const pay6 = await seedPendingPayment('sub-renew-6mo-1', 6);
    await tenantSubscriptionService.applyRenewal(pay6.id);
    const sub6After = (await sub6Ref.get()).data()!;
    check(
      '6-month term extends Aug 31 → Feb 28 2031 (clamped)',
      (sub6After.currentPeriodEnd as Timestamp).toDate().toISOString().startsWith('2031-02-28'),
      `got ${(sub6After.currentPeriodEnd as Timestamp).toDate().toISOString()}`,
    );
    const pay6After = (await pay6.get()).data()!;
    check('6-month payment records termMonths + amount 6×', pay6After.termMonths === 6 && pay6After.amountCents === 150000);
  }

  // ── E2. initRenewal charges monthly × minMonths and stamps termMonths ────
  console.log('\nE2. initRenewal min-term pricing');
  {
    await resetTenant({
      status: 'TRIAL',
      trialEndsAt: ts(Date.now() + 5 * DAY),
      billing: {
        mode: 'TRIAL',
        expiresAt: ts(Date.now() + 5 * DAY),
        warnDays: 7,
        graceDays: 7,
        warnMessage: null,
        monthlyPriceCents: 25000,
        minMonths: 6,
        updatedAt: Timestamp.now(),
      },
    });
    await runInTenant(() =>
      tenantSubscriptionService.initRenewal({
        email: 'owner@example.com',
        callbackUrl: 'https://example.com/cb',
        userId: 'test-user',
      }),
    );
    const pend = await db
      .collection('billing_payments')
      .where('tenantId', '==', T1)
      .where('status', '==', 'PENDING')
      .get();
    check('one PENDING payment created', pend.size === 1);
    const p = pend.docs[0]?.data();
    check(
      'charges monthly × minMonths (6 × 25000 = 150000) with termMonths 6',
      p?.amountCents === 150000 && p?.termMonths === 6,
      `got amount=${p?.amountCents} term=${p?.termMonths}`,
    );

    const sum = await runInTenant(() => tenantSubscriptionService.getSummary(T1));
    check(
      'summary exposes minMonths + minTerm price',
      sum.minMonths === 6 && sum.prices.minTerm === 1500 && sum.prices.monthly === 250,
      `got minMonths=${sum.minMonths} minTerm=${sum.prices.minTerm}`,
    );
  }

  // ── F. verifyRenewal wrapper (idempotence + cross-tenant) ───────────────
  console.log('\nF. verifyRenewal');
  {
    await resetTenant({ status: 'ACTIVE', trialEndsAt: null });
    const payRef = await seedPendingPayment('sub-renew-verify-1');
    const first = await runInTenant(() =>
      tenantSubscriptionService.verifyRenewal('sub-renew-verify-1', { expectedTenantId: T1 }),
    );
    check('first verify applies', first.applied === true);
    const second = await runInTenant(() =>
      tenantSubscriptionService.verifyRenewal('sub-renew-verify-1', { expectedTenantId: T1 }),
    );
    check('second verify no-ops', second.applied === false);
    let crossTenant404 = false;
    try {
      await tenantSubscriptionService.verifyRenewal('sub-renew-verify-1', {
        expectedTenantId: 'someone-else',
      });
    } catch (e: any) {
      crossTenant404 = e?.statusCode === 404;
    }
    check('foreign tenantId → 404', crossTenant404);
    void payRef;
  }

  // ── G. setSubscription (System PUT) denormalization ─────────────────────
  console.log('\nG. setSubscription');
  {
    await resetTenant({ status: 'TRIAL', trialEndsAt: ts(Date.now() + 3 * DAY) });

    // SUBSCRIPTION mode creates the sub doc + flips tenant ACTIVE.
    const summary = await runInTenant(() =>
      tenantSubscriptionService.setSubscription({
        mode: 'SUBSCRIPTION',
        periodStart: '2026-07-01',
        periodEnd: '2026-07-31',
        billingCycle: 'MONTHLY',
        monthlyPrice: 250,
        minMonths: 6,
        warnDays: 5,
        graceDays: 2,
        warnMessage: 'Renew soon o!',
      }),
    );
    const tenant = (await db.collection('tenants').doc(T1).get()).data()!;
    check('tenant ACTIVE + trial cleared', tenant.status === 'ACTIVE' && tenant.trialEndsAt === null);
    check(
      'billing map denormalized (mode/expiresAt/price/term/config)',
      tenant.billing?.mode === 'SUBSCRIPTION' &&
        (tenant.billing?.expiresAt as Timestamp)?.toDate().toISOString() === '2026-07-31T23:59:59.999Z' &&
        tenant.billing?.monthlyPriceCents === 25000 &&
        tenant.billing?.minMonths === 6 &&
        tenant.billing?.warnDays === 5 &&
        tenant.billing?.graceDays === 2 &&
        tenant.billing?.warnMessage === 'Renew soon o!',
    );
    const subs = await db.collection('platform_subscriptions').where('tenantId', '==', T1).get();
    check('sub doc upserted ACTIVE with the period', subs.size === 1 && subs.docs[0].data().status === 'ACTIVE');
    check(
      'summary reflects it (minMonths + minTerm price = 250×6)',
      summary.prices.monthly === 250 &&
        summary.minMonths === 6 &&
        summary.prices.minTerm === 1500 &&
        summary.mode === 'SUBSCRIPTION',
    );

    // Switch back to TRIAL: stray ACTIVE sub is EXPIRED, tenant back on trial.
    await runInTenant(() =>
      tenantSubscriptionService.setSubscription({
        mode: 'TRIAL',
        trialEndsAt: '2026-08-15',
        billingCycle: 'MONTHLY',
        monthlyPrice: 250,
        warnDays: 5,
        graceDays: 2,
      }),
    );
    const tenant2 = (await db.collection('tenants').doc(T1).get()).data()!;
    const subs2 = await db.collection('platform_subscriptions').where('tenantId', '==', T1).get();
    check('tenant back to TRIAL with trialEndsAt end-of-day', tenant2.status === 'TRIAL' &&
      (tenant2.trialEndsAt as Timestamp)?.toDate().toISOString() === '2026-08-15T23:59:59.999Z');
    check('stray ACTIVE sub expired', subs2.docs.every((d) => d.data().status === 'EXPIRED'));
    check('billing.mode back to TRIAL', tenant2.billing?.mode === 'TRIAL');

    // getSummary on a fully unconfigured tenant: nothing derived, legacy dates shown.
    await resetTenant({ status: 'TRIAL', trialEndsAt: ts(Date.now() + 9 * DAY) });
    const raw = await runInTenant(() => tenantSubscriptionService.getSummary(T1));
    check(
      'unconfigured tenant → configured:false, no flags, trial date still displayed',
      raw.configured === false &&
        !raw.blocked &&
        !raw.warningActive &&
        raw.expiresAt !== null &&
        raw.canPay === false,
    );
  }

  // ── Cleanup ──────────────────────────────────────────────────────────────
  for (const col of ['platform_subscriptions', 'billing_payments']) {
    const snap = await db.collection(col).where('tenantId', '==', T1).get();
    for (const d of snap.docs) await d.ref.delete();
  }
  await db.collection('tenants').doc(T1).delete();

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error('Test run crashed:', err);
  process.exit(1);
});
