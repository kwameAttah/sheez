#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for the subscription revenue report
 * (Console → Subscription → Reports).
 *
 * THE CONTRACT — the definitions the UI prints under each number:
 *  - MRR = Σ monthly price over SUBSCRIPTION lines that are current, due or in
 *    grace (per-branch stores contribute one line per branch). ARR = MRR × 12.
 *  - MRR at risk = the in-grace part of MRR. Lost MRR = blocked lines, NOT in
 *    MRR. Trial pipeline = priced trials, NOT in MRR.
 *  - Collected = cash by paid month. Recognized = each payment spread evenly
 *    across the months its term covers. Test-mode and non-SUCCESS rows count
 *    for nothing.
 *
 * Refuses to run unless FIRESTORE_EMULATOR_HOST is set. Run via:
 *   cd server && firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-subscription-reports.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { subscriptionReportsService } from '../src/services/subscription-reports.service.js';

let pass = 0;
let fail = 0;
function eq(name: string, actual: unknown, expected: unknown) {
  if (JSON.stringify(actual) === JSON.stringify(expected)) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name}\n     expected ${JSON.stringify(expected)}\n     got      ${JSON.stringify(actual)}`);
  }
}

const DAY = 86_400_000;
const ACTIVE = 'test-rep-active';
const GRACE = 'test-rep-grace';
const BLOCKED = 'test-rep-blocked';
const TRIAL = 'test-rep-trial';
const BRANCHY = 'test-rep-branchy';
const EMPTY = 'test-rep-empty';
const PLATFORM = 'test-rep-platform';
const ALL = [ACTIVE, GRACE, BLOCKED, TRIAL, BRANCHY, EMPTY, PLATFORM];

const line = (mode: 'TRIAL' | 'SUBSCRIPTION', expiresAtMs: number, priceCents: number, minMonths = 1) => ({
  mode, expiresAt: Timestamp.fromMillis(expiresAtMs), warnDays: 7, graceDays: 7,
  warnMessage: null, monthlyPriceCents: priceCents, minMonths,
});

async function cleanup() {
  const db = appDb();
  for (const t of ALL) {
    const snap = await db.collection('billing_payments').where('tenantId', '==', t).get();
    for (const d of snap.docs) await d.ref.delete();
    const ref = db.collection('tenants').doc(t);
    for (const col of ['payout_credits', 'delivery_orders', 'sms_wallet_transactions', 'sms_wallet']) {
      const sub = await ref.collection(col).get();
      for (const d of sub.docs) await d.ref.delete();
    }
    await ref.collection('settings').doc('branching').delete();
    await ref.delete();
  }
}

// A fixed "now" mid-month so month arithmetic is unambiguous: 2026-09-15T12:00Z.
const NOW = Date.UTC(2026, 8, 15, 12);

async function seed() {
  const db = appDb();
  const t = db.collection('tenants');
  await t.doc(ACTIVE).set({ name: 'Active Store', slug: 'active', status: 'ACTIVE', billing: line('SUBSCRIPTION', NOW + 20 * DAY, 15000) });
  await t.doc(GRACE).set({ name: 'Grace Store', slug: 'grace', status: 'ACTIVE', billing: line('SUBSCRIPTION', NOW - 3 * DAY, 20000, 3) });
  await t.doc(BLOCKED).set({ name: 'Blocked Store', slug: 'blocked', status: 'ACTIVE', billing: line('SUBSCRIPTION', NOW - 30 * DAY, 10000) });
  await t.doc(TRIAL).set({ name: 'Trial Store', slug: 'trial', status: 'TRIAL', billing: line('TRIAL', NOW + 10 * DAY, 12000) });
  await t.doc(BRANCHY).set({
    name: 'Branchy Store', slug: 'branchy', status: 'ACTIVE',
    billing: {
      ...line('SUBSCRIPTION', NOW + 60 * DAY, 0), // central fields ignored when PER_BRANCH
      branches: { osu: line('SUBSCRIPTION', NOW + 60 * DAY, 8000), tema: line('SUBSCRIPTION', NOW + 25 * DAY, 9000) },
    },
  });
  await t.doc(BRANCHY).collection('settings').doc('branching').set({ multiBranchEnabled: true, billingMode: 'PER_BRANCH' });
  await t.doc(EMPTY).set({ name: 'Empty Store', slug: 'empty', status: 'TRIAL' });
  await t.doc(PLATFORM).set({ name: 'Platform', slug: 'platform', status: 'ACTIVE', isPlatform: true, billing: line('SUBSCRIPTION', NOW + 400 * DAY, 999900) });

  const pay = (o: Record<string, unknown>) => db.collection('billing_payments').add({
    provider: 'PAYSTACK', currency: 'GHS', billingCycle: 'MONTHLY', isTest: false, userId: 'u', subscriptionId: null,
    description: '', receiptSentAt: null, ...o,
  });
  // 6 months for GHS 900, paid 2 months ago (July), covering Jul..Dec.
  const july = Date.UTC(2026, 6, 10, 9);
  await pay({ tenantId: ACTIVE, reference: 'r-6m', amountCents: 90000, termMonths: 6, status: 'SUCCESS', channel: 'mobile_money',
    createdAt: Timestamp.fromMillis(july), paidAt: Timestamp.fromMillis(july),
    periodStart: Timestamp.fromMillis(july), periodEnd: Timestamp.fromMillis(Date.UTC(2027, 0, 10)) });
  // An offline 1-month payment this month.
  const thisMonth = Date.UTC(2026, 8, 3, 9);
  await pay({ tenantId: GRACE, provider: 'MANUAL', reference: 'r-manual', amountCents: 20000, termMonths: 1, status: 'SUCCESS', channel: 'CASH',
    createdAt: Timestamp.fromMillis(thisMonth), paidAt: Timestamp.fromMillis(thisMonth),
    periodStart: Timestamp.fromMillis(thisMonth), periodEnd: Timestamp.fromMillis(Date.UTC(2026, 9, 3)) });
  // An old card payment, before the 12-month window (Aug 2025) — lifetime only.
  const old = Date.UTC(2025, 7, 1, 9);
  await pay({ tenantId: BLOCKED, reference: 'r-old', amountCents: 10000, termMonths: 1, status: 'SUCCESS', channel: 'card',
    createdAt: Timestamp.fromMillis(old), paidAt: Timestamp.fromMillis(old), periodStart: Timestamp.fromMillis(old), periodEnd: null });
  // Noise that must count for nothing: a test-mode row, a FAILED row, a PENDING row.
  await pay({ tenantId: ACTIVE, reference: 'r-test', amountCents: 100, termMonths: 1, status: 'SUCCESS', isTest: true,
    createdAt: Timestamp.fromMillis(thisMonth), paidAt: Timestamp.fromMillis(thisMonth), periodStart: null, periodEnd: null });
  await pay({ tenantId: ACTIVE, reference: 'r-failed', amountCents: 15000, termMonths: 1, status: 'FAILED',
    createdAt: Timestamp.fromMillis(thisMonth), paidAt: null, periodStart: null, periodEnd: null });
  await pay({ tenantId: TRIAL, reference: 'r-pending', amountCents: 12000, termMonths: 1, status: 'PENDING',
    createdAt: Timestamp.fromMillis(thisMonth), paidAt: null, periodStart: null, periodEnd: null });

  // ── The other streams, on the ACTIVE store ──────────────────────────────
  const active = t.doc(ACTIVE);
  // Online order fees: two payout credits (gross 500 → net 490 = 2% fee; gross
  // 1000 → net 980), the first this month and the second in August.
  await active.collection('payout_credits').doc('c1').set({
    reference: 'ord-1', grossCents: 50000, netCents: 49000, platformFeePercent: 2, processingFeeCents: 1000,
    payoutId: null, createdAt: Timestamp.fromMillis(thisMonth),
  });
  await active.collection('payout_credits').doc('c2').set({
    reference: 'ord-2', grossCents: 100000, netCents: 98000, platformFeePercent: 2, processingFeeCents: 2000,
    payoutId: 'p1', createdAt: Timestamp.fromMillis(Date.UTC(2026, 7, 20, 9)),
  });
  // Processing fees on the orders themselves: one CENTRAL and paid (ours), one
  // CENTRAL but never paid (not charged), one OWN (the store's, not ours).
  await active.collection('delivery_orders').doc('o1').set({
    orderNumber: '1', paymentStatus: 'COMPLETED', processingFeeCents: 1000, processingFeeMode: 'CENTRAL',
    createdAt: Timestamp.fromMillis(thisMonth),
  });
  await active.collection('delivery_orders').doc('o2').set({
    orderNumber: '2', paymentStatus: 'PENDING', processingFeeCents: 900, processingFeeMode: 'CENTRAL',
    createdAt: Timestamp.fromMillis(thisMonth),
  });
  await active.collection('delivery_orders').doc('o3').set({
    orderNumber: '3', paymentStatus: 'COMPLETED', processingFeeCents: 5000, processingFeeMode: 'OWN',
    createdAt: Timestamp.fromMillis(thisMonth),
  });
  // Wallet: a Paystack top-up (this month), a manual one (August), a PENDING
  // Paystack one and a TEST one (neither is money), two debits and a refund.
  const wtx = active.collection('sms_wallet_transactions');
  await wtx.add({ type: 'TOP_UP', amountCents: 10000, paystackStatus: 'SUCCESS', paystackReference: 'w1', createdAt: Timestamp.fromMillis(thisMonth) });
  await wtx.add({ type: 'TOP_UP', amountCents: 20000, source: 'MANUAL', paystackStatus: null, createdAt: Timestamp.fromMillis(Date.UTC(2026, 7, 5, 9)) });
  await wtx.add({ type: 'TOP_UP', amountCents: 7000, paystackStatus: 'PENDING', createdAt: Timestamp.fromMillis(thisMonth) });
  await wtx.add({ type: 'TOP_UP', amountCents: 500, paystackStatus: 'SUCCESS', isTest: true, createdAt: Timestamp.fromMillis(thisMonth) });
  await wtx.add({ type: 'DEBIT', amountCents: 2500, createdAt: Timestamp.fromMillis(thisMonth) });
  await wtx.add({ type: 'DEBIT', amountCents: 1000, createdAt: Timestamp.fromMillis(thisMonth) });
  await wtx.add({ type: 'REFUND', amountCents: 500, createdAt: Timestamp.fromMillis(thisMonth) });
  await active.collection('sms_wallet').doc('wallet').set({ balanceCents: 27000, totalTopUpsCents: 30000, totalSpentCents: 3000, totalMessages: 60 });
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  await cleanup();
  await seed();

  const r = await subscriptionReportsService.build({ months: 12, nowMs: NOW });
  // Other tests may leave stores behind; scope every store-level assertion.
  const mine = r.stores.filter((s) => ALL.includes(s.tenantId));
  const c = r.contracted;

  console.log('\n▶ contracted (the book of business)');
  {
    // Only OUR seeded stores are deterministic; compute the seeded share.
    const seededMrr = mine.reduce((s, x) => s + x.mrr, 0);
    eq('MRR = active 150 + grace 200 + branches 80 + 90', seededMrr, 520);
    eq('the platform tenant is not a store and adds nothing', mine.some((s) => s.tenantId === PLATFORM), false);
    const graceRow = mine.find((s) => s.tenantId === GRACE)!;
    const blockedRow = mine.find((s) => s.tenantId === BLOCKED)!;
    const trialRow = mine.find((s) => s.tenantId === TRIAL)!;
    const branchy = mine.find((s) => s.tenantId === BRANCHY)!;
    const empty = mine.find((s) => s.tenantId === EMPTY)!;
    eq('a store in grace still counts toward MRR', graceRow.mrr, 200);
    eq('  ...and reads In grace', graceRow.state, 'In grace');
    eq('a blocked store contributes no MRR', blockedRow.mrr, 0);
    eq('  ...and reads Blocked', blockedRow.state, 'Blocked');
    eq('a trial contributes no MRR', trialRow.mrr, 0);
    eq('a per-branch store is one line per branch', [branchy.lines, branchy.mrr, branchy.monthlyPrice], [2, 170, 170]);
    eq('  ...with its state from the WORST branch (tema is due in 25d, inside the 7d warn? no — Active)', branchy.state, 'Active');
    eq('an unconfigured store reads so', [empty.state, empty.mrr], ['Unconfigured', 0]);
    eq('stores sort by MRR, highest first', mine.slice(0, 3).map((s) => s.tenantId), [GRACE, BRANCHY, ACTIVE]);
    // Platform-wide figures include whatever else is in the emulator, so assert
    // them as "at least ours" and by internal consistency.
    eq('ARR is MRR × 12', c.arr, Math.round(c.mrr * 12 * 100) / 100);
    eq('MRR at risk includes the grace store', c.mrrAtRisk >= 200, true);
    eq('lost MRR includes the blocked store', c.lostMrr >= 100, true);
    eq('the trial pipeline includes the priced trial', c.trialPipeline >= 120, true);
    // Due in 30 days: active (150×1, 20d) + grace (200×3, already past) + tema
    // (90×1, 25d) = 840. The blocked store is past grace and is NOT "due".
    eq('due in 30 days = price × min term for lines expiring within 30 days', c.dueIn30Days >= 840, true);
    eq('ARPA = MRR ÷ paying stores', c.arpa, Math.round((c.mrr / c.payingStores) * 100) / 100);
  }

  console.log('\n▶ realized (cash)');
  {
    const active = mine.find((s) => s.tenantId === ACTIVE)!;
    const grace = mine.find((s) => s.tenantId === GRACE)!;
    const blocked = mine.find((s) => s.tenantId === BLOCKED)!;
    eq('lifetime paid per store counts SUCCESS, real rows only', [active.lifetimePaid, active.payments], [900, 1]);
    eq('  (the test-mode, FAILED and PENDING rows count for nothing)', mine.find((s) => s.tenantId === TRIAL)!.payments, 0);
    eq('paid-in-window excludes a payment older than the window', [blocked.lifetimePaid, blocked.paidInWindow], [100, 0]);
    eq('last paid is stamped', grace.lastPaidAt?.slice(0, 10), '2026-09-03');

    const sep = r.monthly.find((m) => m.month === '2026-09')!;
    const jul = r.monthly.find((m) => m.month === '2026-07')!;
    const dec = r.monthly.find((m) => m.month === '2026-12')!;
    const aug = r.monthly.find((m) => m.month === '2026-08')!;
    eq('the series ends on the current month', r.monthly[r.monthly.length - 1].month, '2026-09');
    eq('the series is 12 months long', r.monthly.length, 12);
    eq('collected: the 6-month payment is all July cash', jul.collected >= 900, true);
    eq('collected: this month has the offline payment', sep.collected >= 200, true);
    eq('  ...split by source', sep.manual >= 200, true);
    eq('recognized: July carries 1/6 of the 6-month payment', jul.recognized >= 150 && jul.recognized < 900, true);
    eq('recognized: August (no cash) still earns its 1/6', aug.recognized >= 150, true);
    eq('recognized: September = 150 (6-month share) + 200 (this month\'s 1-month)', sep.recognized >= 350, true);
    eq('recognized: a future month inside the term is not in the window', dec, undefined);

    const cash = mine.find((s) => s.tenantId === GRACE)!;
    eq('an offline payment shows under offline, by its method', [
      r.realized.bySource.manual.amount >= 200,
      r.realized.byMethod.some((m) => m.method === 'cash' && m.amount >= 200),
      r.realized.byMethod.some((m) => m.method === 'mobile_money' && m.amount >= 900),
      cash.payments,
    ], [true, true, true, 1]);
  }

  console.log('\n▶ the other streams (order fees, wallet top-ups)');
  {
    const active = mine.find((s) => s.tenantId === ACTIVE)!;
    // Platform fee = gross − net: 500−490 = 10 and 1000−980 = 20 → 30 lifetime, 10 this month.
    // Processing fee: only the CENTRAL + COMPLETED order counts → 10.
    eq('order fees per store = platform fee + processing fee (CENTRAL, paid only)', active.orderFeesLifetime, 40);
    eq('  ...OWN-mode and unpaid processing fees are not ours', active.orderFeesInWindow, 40);
    eq('wallet top-ups count Paystack SUCCESS and manual, never pending or test', active.walletTopUpsLifetime, 300);
    eq('the wallet balance held is reported', active.walletBalance, 270);
    eq('a store\'s revenue is every stream summed', active.revenueLifetime, 900 + 40 + 300);

    const st = r.streams;
    eq('the streams total is the plain sum (platform-wide, so at least ours)',
      st.total.lifetime >= st.subscriptions.lifetime + st.orderFees.total.lifetime + st.wallets.topUps.lifetime - 0.01
      && st.total.lifetime <= st.subscriptions.lifetime + st.orderFees.total.lifetime + st.wallets.topUps.lifetime + 0.01, true);
    eq('platform fee this month includes the September credit', st.orderFees.platformFee.thisMonth >= 10, true);
    eq('processing fee lifetime includes the paid CENTRAL order', st.orderFees.processingFee.lifetime >= 10, true);
    eq('order gross records what was sold online', st.orderFees.orderGross.lifetime >= 1500, true);
    eq('wallet usage nets refunds off debits', st.wallets.usage.thisMonth >= 30, true);
    eq('wallet balance held sums every store', st.wallets.balance >= 270, true);

    const sep = r.monthly.find((m) => m.month === '2026-09')!;
    const aug = r.monthly.find((m) => m.month === '2026-08')!;
    eq('September: order fees = 10 platform + 10 processing', sep.orderFees >= 20, true);
    eq('September: wallet top-ups = the Paystack one', sep.walletTopUps >= 100, true);
    eq('September: the month total is subscriptions + order fees + top-ups',
      Math.abs(sep.total - (sep.collected + sep.orderFees + sep.walletTopUps)) < 0.01, true);
    eq('August: the manual top-up and the second credit\'s fee land there', [aug.walletTopUps >= 200, aug.orderPlatformFee >= 20], [true, true]);
  }

  await cleanup();
  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
