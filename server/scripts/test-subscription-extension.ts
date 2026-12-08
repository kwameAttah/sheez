#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for subscription extensions ON CREDIT —
 * "they asked for more time to pay and we agreed".
 *
 * THE CONTRACTS:
 *  1. **An extension holds the block off without pretending the store paid.**
 *     `expiresAt` stays the paid-up date; access pauses at the later of the
 *     grace end and the extension end; the line reads as in grace (red banner,
 *     SMS reminders) the whole time. An extension can only ADD time.
 *  2. **A payment made while it runs covers the extension days first.** It
 *     starts from `owedFrom`, not today — otherwise the extension is free. Paid
 *     past today → the extension goes. Still short → it stays, owed from where
 *     the payment left off.
 *  3. **The locked-out days are not owed.** Granted to an already-paused store,
 *     the debt starts at the grant. Paid after an extension ran out, the period
 *     starts today, as for any lapsed store.
 *  4. **The price quoted is the price charged.** While owing, the checkout buys
 *     enough months to clear the debt (`renewalTermMonths`), never less than
 *     the minimum term.
 *  5. **A manual edit that moves the paid-up date ends the extension**; one
 *     that leaves it alone (price, warn days…) keeps it.
 *  6. **The note is staff-only** — the store's own summary never carries it.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-subscription-extension.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import {
  addMonths,
  deriveBillingState,
  monthsToClear,
  renewalTermMonths,
} from '../src/lib/billing-state.js';
import { decideGraceReminder, EMPTY_REMINDER_STATE } from '../src/lib/grace-reminder-schedule.js';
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

async function expectError(name: string, fn: () => Promise<unknown>, match: RegExp) {
  try {
    await fn();
    check(name, false, '(no error thrown)');
  } catch (e) {
    const msg = (e as Error).message;
    check(name, match.test(msg), `got "${msg}"`);
  }
}

// ── Stubs — NOTHING in this file may reach the network. ─────────────────────
smsConfigService.getWalletPaystackKeys = async () => ({
  publicKey: 'pk_test_central',
  secretKey: 'sk_test_central',
  ready: true,
  testMode: true,
});
paystackService.initializeTransaction = async (input: any) => ({
  success: true,
  authorizationUrl: 'https://checkout.example/test',
  accessCode: 'ac_test',
  reference: input.reference,
});

const DAY = 86_400_000;
const ts = (ms: number) => Timestamp.fromMillis(ms);
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 10);
/** The end of the UTC day `offset` days from now — how the console stores dates. */
const endOfDayIn = (offset: number) => {
  const d = new Date(Date.now() + offset * DAY);
  return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate(), 23, 59, 59, 999);
};
const near = (a: number, b: number, tolMs = 5 * 60_000) => Math.abs(a - b) <= tolMs;

const T = 'sub-extension-test-tenant';
const runInTenant = <R>(fn: () => Promise<R>) =>
  tenantStorage.run({ tenantId: T, tenantSlug: 'sub-extension-test' }, fn);

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error(
      'REFUSING TO RUN: FIRESTORE_EMULATOR_HOST is not set — this script seeds and ' +
        'mutates tenants/subscriptions and must never touch production Firestore.',
    );
    process.exit(1);
  }
  const db = appDb();

  async function reset(opts: {
    status?: string;
    billing?: Record<string, unknown> | null;
    periodEndMs?: number | null;
  }) {
    for (const col of ['platform_subscriptions', 'billing_payments']) {
      const snap = await db.collection(col).where('tenantId', '==', T).get();
      for (const d of snap.docs) await d.ref.delete();
    }
    await db.collection('tenants').doc(T).set({
      slug: 'sub-extension-test',
      name: 'Extension Test',
      status: opts.status ?? 'ACTIVE',
      trialEndsAt: null,
      ...(opts.billing ? { billing: opts.billing } : {}),
    });
    if (opts.periodEndMs != null) {
      await db.collection('platform_subscriptions').doc().set({
        tenantId: T,
        planId: 'standard',
        billingCycle: 'MONTHLY',
        status: 'ACTIVE',
        currentPeriodStart: ts(addMonths(new Date(opts.periodEndMs), -1).getTime()),
        currentPeriodEnd: ts(opts.periodEndMs),
        createdAt: Timestamp.now(),
        updatedAt: Timestamp.now(),
      });
    }
  }

  const line = (expiresAtMs: number, extra: Record<string, unknown> = {}) => ({
    mode: 'SUBSCRIPTION',
    expiresAt: ts(expiresAtMs),
    warnDays: 7,
    graceDays: 7,
    warnMessage: null,
    monthlyPriceCents: 25000,
    minMonths: 1,
    updatedAt: Timestamp.now(),
    ...extra,
  });
  const ext = (untilMs: number, owedFromMs: number, note: string | null = null) => ({
    until: ts(untilMs),
    owedFrom: ts(owedFromMs),
    note,
    grantedAt: Timestamp.now(),
    grantedBy: 'staff@test',
  });

  async function pay(termMonths: number) {
    const ref = db.collection('billing_payments').doc();
    await ref.set({
      tenantId: T,
      subscriptionId: null,
      provider: 'MANUAL',
      reference: `ext-test-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`,
      amountCents: 25000 * termMonths,
      currency: 'GHS',
      billingCycle: 'MONTHLY',
      termMonths,
      status: 'PENDING',
      description: 'test',
      isTest: true,
      userId: 'test',
      periodStart: null,
      periodEnd: null,
      createdAt: Timestamp.now(),
      paidAt: null,
    });
    const applied = await tenantSubscriptionService.applyRenewal(ref.id);
    return { applied, payment: (await ref.get()).data()!, tenant: (await db.collection('tenants').doc(T).get()).data()! };
  }
  const tenantBilling = async () => (await db.collection('tenants').doc(T).get()).data()!.billing;

  // ── A. Pure derivation ────────────────────────────────────────────────────
  console.log('\nA. deriveBillingState / renewalTermMonths with an extension');
  {
    const now = Date.UTC(2026, 10, 14, 12, 0, 0);
    const expired20 = now - 20 * DAY;
    const base = line(expired20) as any;

    check('no extension, 20d past (grace 7) → blocked', deriveBillingState(base, now).blocked);

    const on = deriveBillingState({ ...base, extension: ext(now + 10 * DAY, expired20) } as any, now);
    check(
      'extension to +10d → not blocked, in grace (red banner), on extension',
      !on.blocked && on.inGrace && on.onExtension,
    );
    check('access pauses at the extension end', on.graceEndsAtMs === now + 10 * DAY);
    check('owedFrom = the paid-up date', on.owedFromMs === expired20);
    check('daysLeft still counts from the paid-up date', on.daysLeft === -20, `got ${on.daysLeft}`);

    const ran = deriveBillingState({ ...base, extension: ext(now - DAY, expired20) } as any, now);
    check('extension that ran out → blocked, not on extension', ran.blocked && !ran.onExtension && ran.owedFromMs === null);

    const exp2 = now - 2 * DAY;
    const short = deriveBillingState({ ...line(exp2), extension: ext(now + DAY, exp2) } as any, now);
    check(
      'extension shorter than grace never SHORTENS access (only adds)',
      short.graceEndsAtMs === exp2 + 7 * DAY && !short.blocked,
    );

    const early = deriveBillingState(
      { ...line(now + 3 * DAY), extension: ext(now + 20 * DAY, now + 3 * DAY) } as any,
      now,
    );
    check('granted before expiry → warning, not grace, still on extension', early.warningActive && !early.inGrace && early.onExtension);

    const broken = deriveBillingState({ ...base, extension: { note: 'no until' } } as any, now);
    check('malformed extension (no until) is ignored', broken.blocked && !broken.onExtension);

    const noOwed = deriveBillingState(
      { ...base, extension: { until: ts(now + 10 * DAY), note: null } } as any,
      now,
    );
    check('missing owedFrom falls back to the paid-up date', noOwed.owedFromMs === expired20);

    check('monthsToClear: 20 days owed → 1', monthsToClear(expired20, now) === 1);
    check('monthsToClear: 40 days owed → 2', monthsToClear(now - 40 * DAY, now) === 2);
    check(
      'monthsToClear: exactly one month owed → 2 (must reach PAST today)',
      monthsToClear(Date.UTC(2026, 9, 14, 12), now) === 2,
    );

    const owing40 = { ...line(now - 40 * DAY), extension: ext(now + 10 * DAY, now - 40 * DAY) } as any;
    check('renewalTermMonths: owing 40d, min 1 → 2', renewalTermMonths(owing40, now) === 2);
    check('renewalTermMonths: owing 40d, min 3 → 3', renewalTermMonths({ ...owing40, minMonths: 3 }, now) === 3);
    check('renewalTermMonths: no extension → min term', renewalTermMonths(line(now - 3 * DAY, { minMonths: 2 }) as any, now) === 2);
    check(
      'renewalTermMonths: extension before expiry (owes nothing yet) → min term',
      renewalTermMonths({ ...line(now + 3 * DAY), extension: ext(now + 20 * DAY, now + 3 * DAY) } as any, now) === 1,
    );

    const reminder = decideGraceReminder(
      { ...base, extension: ext(now + 10 * DAY, expired20) } as any,
      EMPTY_REMINDER_STATE,
      now,
    );
    check(
      'SMS reminders keep going through the extension, pausing at its end',
      reminder.inGrace && reminder.due && reminder.graceEndsAtMs === now + 10 * DAY && reminder.daysUntilBlocked === 10,
      JSON.stringify(reminder),
    );
  }

  // ── B. Granting ──────────────────────────────────────────────────────────
  console.log('\nB. grantExtension');
  {
    await reset({ status: 'TRIAL', billing: null });
    await expectError(
      'unconfigured store → refused',
      () => runInTenant(() => tenantSubscriptionService.grantExtension({ until: iso(Date.now() + 10 * DAY) }, 'a@b')),
      /no end date/i,
    );

    const expires = endOfDayIn(10);
    await reset({ billing: line(expires), periodEndMs: expires });
    await expectError(
      'until before the paid-up date → refused',
      () => runInTenant(() => tenantSubscriptionService.grantExtension({ until: iso(Date.now() + 5 * DAY) }, 'a@b')),
      /paid up to/i,
    );
    await expectError(
      'until in the past → refused',
      () => runInTenant(() => tenantSubscriptionService.grantExtension({ until: iso(Date.now() - 2 * DAY) }, 'a@b')),
      /after today/i,
    );
    await expectError(
      'more than a year → refused',
      () => runInTenant(() => tenantSubscriptionService.grantExtension({ until: iso(Date.now() + 400 * DAY) }, 'a@b')),
      /year/i,
    );

    // In grace (still has access) → the debt starts at the paid-up date.
    const graceExp = endOfDayIn(-3);
    await reset({ billing: line(graceExp), periodEndMs: graceExp });
    const s1 = await runInTenant(() =>
      tenantSubscriptionService.grantExtension(
        { until: iso(Date.now() + 15 * DAY), note: 'promised momo on the 15th' },
        'staff@test',
      ),
    );
    check('in grace → owedFrom = the paid-up date', s1.extension?.owedFrom === new Date(graceExp).toISOString(), JSON.stringify(s1.extension));
    check('summary says on extension + in grace', s1.extension?.active === true && s1.inGrace && !s1.blocked);
    check('staff summary carries the note and who gave it', (s1.extension as any)?.note === 'promised momo on the 15th' && (s1.extension as any)?.grantedBy === 'staff@test');
    check('owing: 1 month, GHS 250', s1.owing?.months === 1 && s1.owing?.amount === 250, JSON.stringify(s1.owing));
    check('paid-up date did NOT move', (await tenantBilling()).expiresAt.toMillis() === graceExp);

    const tenantView = await runInTenant(() => tenantSubscriptionService.getSummary(T));
    check(
      "the store's own summary never carries the note or who gave it",
      tenantView.extension != null && !('note' in tenantView.extension) && !('grantedBy' in tenantView.extension),
    );

    // Changing it keeps when the debt started.
    const s2 = await runInTenant(() =>
      tenantSubscriptionService.grantExtension({ until: iso(Date.now() + 30 * DAY) }, 'other@test'),
    );
    check('changing the date keeps owedFrom', s2.extension?.owedFrom === new Date(graceExp).toISOString());
    check('…and moves the end', s2.extension?.until?.startsWith(iso(Date.now() + 30 * DAY)) === true);

    // Already paused → the locked-out days are not owed; the debt starts now.
    const pausedExp = endOfDayIn(-20);
    await reset({ billing: line(pausedExp), periodEndMs: pausedExp });
    const before = Date.now();
    const s3 = await runInTenant(() =>
      tenantSubscriptionService.grantExtension({ until: iso(Date.now() + 10 * DAY) }, 'staff@test'),
    );
    const owed3 = Date.parse(s3.extension!.owedFrom);
    check('granted to a paused store → owedFrom = now, not the old expiry', near(owed3, before), `owedFrom ${s3.extension?.owedFrom}`);
    check('…and it is unpaused', !s3.blocked && s3.inGrace);
  }

  // ── C. Paying ────────────────────────────────────────────────────────────
  console.log('\nC. applyRenewal with an extension');
  {
    // Full payment: covers the extension days, then the extension goes.
    const exp = endOfDayIn(-20);
    await reset({ billing: line(exp, { extension: ext(endOfDayIn(15), exp) }), periodEndMs: exp });
    const r1 = await pay(1);
    const expected = addMonths(new Date(exp), 1).getTime();
    check('payment applied', r1.applied);
    check(
      'period runs from the paid-up date, not today (the extension is not free)',
      r1.tenant.billing.expiresAt.toMillis() === expected,
      `got ${r1.tenant.billing.expiresAt.toDate().toISOString()}`,
    );
    check('payment periodStart = the old paid-up date', (r1.payment.periodStart as Timestamp).toMillis() === exp);
    check('paid past today → extension cleared', r1.tenant.billing.extension === undefined);
    check('store is no longer in grace', !deriveBillingState(r1.tenant.billing, Date.now()).inGrace);

    // Partial payment: still short of today → extension stays, owed from the new end.
    const exp45 = endOfDayIn(-45);
    await reset({ billing: line(exp45, { extension: ext(endOfDayIn(30), exp45) }), periodEndMs: exp45 });
    const r2 = await pay(1);
    const newEnd = addMonths(new Date(exp45), 1).getTime();
    check('partial: paid-up date moves by one month', r2.tenant.billing.expiresAt.toMillis() === newEnd);
    check('partial: extension kept', r2.tenant.billing.extension != null);
    check(
      'partial: now owed from where the payment left off',
      (r2.tenant.billing.extension.owedFrom as Timestamp).toMillis() === newEnd,
    );
    const st2 = deriveBillingState(r2.tenant.billing, Date.now());
    check('partial: still on extension, still in grace', st2.onExtension && st2.inGrace && !st2.blocked);
    const r3 = await pay(1);
    check(
      'second payment reaches past today → extension cleared',
      r3.tenant.billing.extension === undefined && r3.tenant.billing.expiresAt.toMillis() === addMonths(new Date(newEnd), 1).getTime(),
    );

    // The extension ran out and the store was paused → it starts today.
    const exp40 = endOfDayIn(-40);
    await reset({ billing: line(exp40, { extension: ext(endOfDayIn(-2), exp40) }), periodEndMs: exp40 });
    const before = Date.now();
    const r4 = await pay(1);
    check(
      'paid after the extension ran out → starts today (locked-out days not owed)',
      near(r4.tenant.billing.expiresAt.toMillis(), addMonths(new Date(before), 1).getTime()),
      `got ${r4.tenant.billing.expiresAt.toDate().toISOString()}`,
    );
    check('…and the stale extension is cleared', r4.tenant.billing.extension === undefined);

    // A trial store on an extension: paying converts it, from the trial end.
    const trialEnd = endOfDayIn(-10);
    await reset({
      status: 'TRIAL',
      billing: line(trialEnd, { mode: 'TRIAL', extension: ext(endOfDayIn(10), trialEnd) }),
    });
    const r5 = await pay(1);
    check(
      'trial on extension → ACTIVE, period from the trial end',
      r5.tenant.status === 'ACTIVE' && r5.tenant.billing.mode === 'SUBSCRIPTION' &&
        r5.tenant.billing.expiresAt.toMillis() === addMonths(new Date(trialEnd), 1).getTime(),
    );
  }

  // ── D. The price quoted is the price charged ──────────────────────────────
  console.log('\nD. checkout buys enough months to clear the debt');
  {
    const exp = endOfDayIn(-40);
    await reset({ billing: line(exp, { extension: ext(endOfDayIn(10), exp) }), periodEndMs: exp });
    const summary = await runInTenant(() => tenantSubscriptionService.getSummary(T));
    check('summary: renewMonths 2, renew price GHS 500', summary.renewMonths === 2 && summary.prices.renew === 500, JSON.stringify({ m: summary.renewMonths, p: summary.prices }));
    check('summary: minTerm price unchanged (GHS 250)', summary.prices.minTerm === 250);
    await runInTenant(() =>
      tenantSubscriptionService.initRenewal({ email: 'o@test.com', callbackUrl: 'https://x.test/cb', userId: 'u' }),
    );
    const pending = (await db.collection('billing_payments').where('tenantId', '==', T).get()).docs
      .map((d) => d.data())
      .find((p) => p.status === 'PENDING')!;
    check('checkout charges 2 months (GHS 500)', pending.termMonths === 2 && pending.amountCents === 50000, JSON.stringify({ t: pending.termMonths, a: pending.amountCents }));

    const fresh = endOfDayIn(-3);
    await reset({ billing: line(fresh, { minMonths: 3 }), periodEndMs: fresh });
    const plain = await runInTenant(() => tenantSubscriptionService.getSummary(T));
    check('no extension → renewMonths = the minimum term', plain.renewMonths === 3 && plain.extension === null && plain.owing === null);
  }

  // ── E. Manual edits ──────────────────────────────────────────────────────
  console.log('\nE. setSubscription keeps or ends the extension');
  {
    const exp = endOfDayIn(-5);
    const start = addMonths(new Date(exp), -1).getTime();
    await reset({ billing: line(exp, { extension: ext(endOfDayIn(20), exp, 'keep me') }), periodEndMs: exp });
    const edit = (periodEnd: string) =>
      runInTenant(() =>
        tenantSubscriptionService.setSubscription({
          mode: 'SUBSCRIPTION',
          periodStart: iso(start),
          periodEnd,
          billingCycle: 'MONTHLY',
          monthlyPrice: 300,
          minMonths: 1,
          warnDays: 7,
          graceDays: 7,
        }),
      );
    const kept = await edit(iso(exp));
    check('same paid-up date (price changed) → extension kept', kept.extension != null && (await tenantBilling()).extension?.note === 'keep me');
    const dropped = await edit(iso(endOfDayIn(-1)));
    check('paid-up date moved → extension ended', dropped.extension === null && (await tenantBilling()).extension === undefined);
  }

  // ── F. Ending ────────────────────────────────────────────────────────────
  console.log('\nF. endExtension');
  {
    const exp = endOfDayIn(-20);
    await reset({ billing: line(exp, { extension: ext(endOfDayIn(10), exp) }), periodEndMs: exp });
    const ended = await runInTenant(() => tenantSubscriptionService.endExtension({}));
    check('ending it past grace → paused at once', ended.blocked && ended.extension === null);
    check('…the paid-up date is untouched', (await tenantBilling()).expiresAt.toMillis() === exp);
    await expectError(
      'nothing to end → 404',
      () => runInTenant(() => tenantSubscriptionService.endExtension({})),
      /no extension/i,
    );
  }

  // ── Cleanup ──────────────────────────────────────────────────────────────
  for (const col of ['platform_subscriptions', 'billing_payments']) {
    const snap = await db.collection(col).where('tenantId', '==', T).get();
    for (const d of snap.docs) await d.ref.delete();
  }
  await db.collection('tenants').doc(T).delete();

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error('Test run crashed:', err);
  process.exit(1);
});
