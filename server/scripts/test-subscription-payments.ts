#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for the console's subscription-payments ledger
 * (Console → Subscription → Payments).
 *
 * THE CONTRACT:
 *  - An OFFLINE payment recorded from the console goes through the SAME
 *    `applyRenewal` a Paystack payment does: the store's period, its
 *    subscription doc and its `billing` map all move, and the payment row ends
 *    SUCCESS with the paid date staff gave — not "now".
 *  - The ledger joins each payment to its store and to the subscription it
 *    extended, and derives the store's billing state with the same pure
 *    function the enforcement guard uses.
 *  - Refusals: a duplicate external reference (409), the platform tenant (400),
 *    a per-branch store with no branch named (400).
 *  - The hirobase-branded PDF receipt downloads for a PAID row, is named by the
 *    receipt number the ledger shows, needs no email sender configured, and
 *    does NOT stamp `receiptSentAt` — downloading is not sending. An unpaid row
 *    is refused rather than rendered.
 *
 * Refuses to run unless FIRESTORE_EMULATOR_HOST is set. Run via:
 *   cd server && firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-subscription-payments.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { addMonths } from '../src/lib/billing-state.js';
import { subscriptionPaymentsAdminService } from '../src/services/subscription-payments-admin.service.js';
import { subscriptionReceiptService } from '../src/services/subscription-receipt.service.js';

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
function ok(name: string, cond: boolean, detail = '') {
  eq(`${name}${detail ? ` (${detail})` : ''}`, !!cond, true);
}

const DAY = 86_400_000;
const STORE = 'test-paylog-store';
const BRANCHY = 'test-paylog-branchy';
const PLATFORM = 'test-paylog-platform';
const PAYSTACK_ONLY = 'test-paylog-paystack';
const ALL = [STORE, BRANCHY, PLATFORM, PAYSTACK_ONLY];
const ACTOR = { id: 'staff-1', email: 'staff@sheez-app.web.app' };

async function cleanup() {
  const db = appDb();
  for (const t of ALL) {
    for (const col of ['billing_payments', 'platform_subscriptions']) {
      const snap = await db.collection(col).where('tenantId', '==', t).get();
      for (const d of snap.docs) await d.ref.delete();
    }
    const branches = await db.collection('tenants').doc(t).collection('branches').get();
    for (const d of branches.docs) await d.ref.delete();
    await db.collection('tenants').doc(t).collection('settings').doc('branching').delete();
    await db.collection('tenants').doc(t).delete();
  }
  await db.collection('platform_plans').doc('test-paylog-plan').delete();
}

async function seed(now: number) {
  const db = appDb();
  await db.collection('platform_plans').doc('test-paylog-plan').set({
    name: 'Standard (test)', tier: 'STANDARD', isActive: true,
  });

  // A store mid-subscription: 20 days left, GHS 150/month, min 1 month.
  const expires = new Date(now + 20 * DAY);
  await db.collection('tenants').doc(STORE).set({
    name: 'Paylog Test Store', slug: 'paylog-test', status: 'ACTIVE',
    billing: {
      mode: 'SUBSCRIPTION', expiresAt: Timestamp.fromDate(expires),
      warnDays: 7, graceDays: 7, warnMessage: null, monthlyPriceCents: 15000, minMonths: 1,
    },
  });
  await db.collection('platform_subscriptions').add({
    tenantId: STORE, branchId: 'main', planId: 'test-paylog-plan', billingCycle: 'MONTHLY',
    status: 'ACTIVE',
    currentPeriodStart: Timestamp.fromDate(new Date(now - 10 * DAY)),
    currentPeriodEnd: Timestamp.fromDate(expires),
    createdAt: Timestamp.fromMillis(now - 10 * DAY),
  });

  // A store that bills PER_BRANCH with two branches.
  await db.collection('tenants').doc(BRANCHY).set({ name: 'Branchy Store', slug: 'branchy', status: 'ACTIVE' });
  await db.collection('tenants').doc(BRANCHY).collection('settings').doc('branching')
    .set({ multiBranchEnabled: true, billingMode: 'PER_BRANCH', stockMode: 'SHARED', identityMode: 'CENTRAL' });
  await db.collection('tenants').doc(BRANCHY).collection('branches').doc('osu').set({ name: 'Osu', isActive: true });
  await db.collection('tenants').doc(BRANCHY).collection('branches').doc('tema').set({ name: 'Tema', isActive: true });

  // The platform's own tenant — never a store.
  await db.collection('tenants').doc(PLATFORM).set({ name: 'Platform', slug: 'platform', status: 'ACTIVE', isPlatform: true });

  // A store with an old Paystack payment already on file (no channel — verified
  // before we captured it), plus an abandoned PENDING one.
  await db.collection('tenants').doc(PAYSTACK_ONLY).set({ name: 'Card Store', slug: 'card-store', status: 'ACTIVE' });
  await db.collection('billing_payments').add({
    tenantId: PAYSTACK_ONLY, subscriptionId: null, provider: 'PAYSTACK', reference: 'sub-renew-old-1',
    amountCents: 30000, currency: 'GHS', billingCycle: 'MONTHLY', termMonths: 2, status: 'SUCCESS',
    description: 'Subscription renewal — 2 months', isTest: false, userId: 'u1', email: 'owner@card.store',
    periodStart: Timestamp.fromMillis(now - 40 * DAY), periodEnd: Timestamp.fromMillis(now + 20 * DAY),
    createdAt: Timestamp.fromMillis(now - 40 * DAY), paidAt: Timestamp.fromMillis(now - 40 * DAY), receiptSentAt: null,
  });
  await db.collection('billing_payments').add({
    tenantId: PAYSTACK_ONLY, subscriptionId: null, provider: 'PAYSTACK', reference: 'sub-renew-abandoned-1',
    amountCents: 30000, currency: 'GHS', billingCycle: 'MONTHLY', termMonths: 2, status: 'PENDING',
    description: 'Subscription renewal — 2 months', isTest: false, userId: 'u1', email: 'owner@card.store',
    periodStart: null, periodEnd: null, createdAt: Timestamp.fromMillis(now - 2 * DAY), paidAt: null, receiptSentAt: null,
  });
  // A TEST-mode payment, which the ledger hides by default.
  await db.collection('billing_payments').add({
    tenantId: PAYSTACK_ONLY, subscriptionId: null, provider: 'PAYSTACK', reference: 'sub-renew-test-1',
    amountCents: 100, currency: 'GHS', billingCycle: 'MONTHLY', termMonths: 1, status: 'SUCCESS',
    description: 'Subscription renewal — 1 month (TEST MODE, no real money)', isTest: true, userId: 'u1',
    periodStart: null, periodEnd: null, createdAt: Timestamp.fromMillis(now - DAY), paidAt: Timestamp.fromMillis(now - DAY), receiptSentAt: null,
  });
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  const db = appDb();
  const now = Date.now();
  await cleanup();
  await seed(now);

  console.log('\n▶ an offline payment extends the subscription the same way a card payment does');
  let recordedId = '';
  {
    const before = (await db.collection('tenants').doc(STORE).get()).data()!;
    const expiresBefore = (before.billing.expiresAt as Timestamp).toDate();
    const res = await subscriptionPaymentsAdminService.recordManual(
      {
        tenantId: STORE, amount: 450, termMonths: 3, channel: 'MOBILE_MONEY',
        paidAt: '2026-09-01', reference: 'MP260901.1234.A12345', payerName: 'Ama Owusu',
        payerEmail: 'ama@paylog.test', note: 'MTN momo from 024 000 0000',
      },
      ACTOR,
    );
    recordedId = res.payment.id;
    const p = res.payment;
    eq('the row is SUCCESS', p.status, 'SUCCESS');
    eq('it is a MANUAL payment', p.provider, 'MANUAL');
    eq('the method staff picked is kept', p.channel, 'MOBILE_MONEY');
    eq('the amount is what was typed', p.amount, 450);
    eq('the external reference is the reference', p.reference, 'MP260901.1234.A12345');
    eq('the paid date is the day staff gave, not now', p.paidAt?.slice(0, 10), '2026-09-01');
    eq('who recorded it is stamped', p.recordedBy, ACTOR);
    eq('the note is on the row', p.staffNote, 'MTN momo from 024 000 0000');
    eq('the payer is on the row', [p.payerName, p.payerEmail], ['Ama Owusu', 'ama@paylog.test']);

    const expectedEnd = addMonths(expiresBefore, 3);
    eq('the period extends from the running end, not from today', p.periodEnd?.slice(0, 10), expectedEnd.toISOString().slice(0, 10));

    const after = (await db.collection('tenants').doc(STORE).get()).data()!;
    eq("the store's billing.expiresAt moved with it",
      (after.billing.expiresAt as Timestamp).toDate().toISOString().slice(0, 10),
      expectedEnd.toISOString().slice(0, 10));
    const sub = (await db.collection('platform_subscriptions').where('tenantId', '==', STORE).get()).docs[0].data();
    eq('the subscription doc moved too', (sub.currentPeriodEnd as Timestamp).toDate().toISOString().slice(0, 10), expectedEnd.toISOString().slice(0, 10));
    eq('...and the payment is linked to it', p.subscription.found, true);
    eq('   with the plan name', p.subscription.planName, 'Standard (test)');
    eq('   and the store reads Active', [p.subscription.configured, p.subscription.blocked, p.subscription.inGrace], [true, false, false]);
    ok('   with the new days-left', (p.subscription.daysLeft ?? 0) > 100, `daysLeft=${p.subscription.daysLeft}`);
  }

  console.log('\n▶ refusals');
  {
    let code: number | null = null;
    try {
      await subscriptionPaymentsAdminService.recordManual(
        { tenantId: STORE, amount: 150, termMonths: 1, channel: 'CASH', reference: 'MP260901.1234.A12345' },
        ACTOR,
      );
    } catch (e: any) { code = e.statusCode ?? e.status ?? null; }
    eq('a duplicate external reference is 409', code, 409);

    code = null;
    try {
      await subscriptionPaymentsAdminService.recordManual(
        { tenantId: PLATFORM, amount: 150, termMonths: 1, channel: 'CASH' }, ACTOR);
    } catch (e: any) { code = e.statusCode ?? e.status ?? null; }
    eq('the platform tenant is refused', code, 400);

    code = null;
    try {
      await subscriptionPaymentsAdminService.recordManual(
        { tenantId: BRANCHY, amount: 150, termMonths: 1, channel: 'CASH' }, ACTOR);
    } catch (e: any) { code = e.statusCode ?? e.status ?? null; }
    eq('a per-branch store with no branch named is refused', code, 400);

    code = null;
    try {
      await subscriptionPaymentsAdminService.recordManual(
        { tenantId: STORE, amount: 150, termMonths: 1, channel: 'CASH', paidAt: '2099-01-01' }, ACTOR);
    } catch (e: any) { code = e.statusCode ?? e.status ?? null; }
    eq('a paid date in the future is refused', code, 400);

    const targets = await subscriptionPaymentsAdminService.billingTargets(BRANCHY);
    eq('the form learns the store bills per branch', targets.perBranch, true);
    eq('  ...and which branches exist', targets.branches.map((b) => b.name), ['Osu', 'Tema']);
    const central = await subscriptionPaymentsAdminService.billingTargets(STORE);
    eq('a central store offers its own renewal price as the default', [central.perBranch, central.monthlyPrice, central.minMonths], [false, 150, 1]);
  }

  console.log('\n▶ a per-branch payment lands on the branch it names');
  {
    const res = await subscriptionPaymentsAdminService.recordManual(
      { tenantId: BRANCHY, branchId: 'tema', amount: 200, termMonths: 1, channel: 'BANK_TRANSFER' }, ACTOR);
    eq('the row names the branch', [res.payment.billingMode, res.payment.branchId, res.payment.branchName], ['PER_BRANCH', 'tema', 'Tema']);
    const t = (await db.collection('tenants').doc(BRANCHY).get()).data()!;
    ok('only that branch\'s billing entry was written', !!t.billing?.branches?.tema?.expiresAt && !t.billing?.branches?.osu);
  }

  console.log('\n▶ the ledger');
  {
    const page = await subscriptionPaymentsAdminService.list();
    const mine = page.rows.filter((r) => ALL.includes(r.tenantId));
    eq('test-mode payments are hidden by default', mine.some((r) => r.isTest), false);
    eq('every real row is there', mine.length, 4);
    ok('newest money first', (mine[0].paidAt ?? mine[0].createdAt ?? '') >= (mine[mine.length - 1].paidAt ?? mine[mine.length - 1].createdAt ?? ''));
    const card = mine.find((r) => r.reference === 'sub-renew-old-1')!;
    eq('a Paystack row is joined to its store', card.tenantName, 'Card Store');
    eq('  ...with no method until Paystack is asked', card.channel, null);
    eq('  ...and no subscription record to point at', card.subscription.found, false);
    const pending = mine.find((r) => r.reference === 'sub-renew-abandoned-1')!;
    eq('an abandoned checkout shows as PENDING', pending.status, 'PENDING');
    ok('the store dropdown lists every payer, unfiltered', ALL.filter((t) => t !== PLATFORM).every((t) => page.stores.some((s) => s.id === t)));

    const withTest = await subscriptionPaymentsAdminService.list({ includeTest: true, tenantId: PAYSTACK_ONLY });
    eq('includeTest brings the test row back', withTest.rows.length, 3);

    const manualOnly = await subscriptionPaymentsAdminService.list({ provider: 'MANUAL' });
    eq('the source filter works', manualOnly.rows.filter((r) => ALL.includes(r.tenantId)).map((r) => r.provider), ['MANUAL', 'MANUAL']);

    const found = await subscriptionPaymentsAdminService.list({ search: 'ama owusu' });
    eq('search reaches the payer name', found.rows.map((r) => r.id), [recordedId]);
    const byNote = await subscriptionPaymentsAdminService.list({ search: '024 000' });
    eq('search reaches the staff note', byNote.rows.map((r) => r.id), [recordedId]);

    const one = await subscriptionPaymentsAdminService.list({ tenantId: STORE });
    eq('totals describe the filtered rows', [one.totals.count, one.totals.successCount, one.totals.amountCollected, one.totals.manualCount], [1, 1, 450, 1]);
    eq('  ...and count who has proof', one.totals.withEvidence, 0);
  }

  console.log('\n▶ edits on a row');
  {
    const noted = await subscriptionPaymentsAdminService.setNote(recordedId, '  confirmed by Kofi  ');
    eq('a note is trimmed and saved', noted.staffNote, 'confirmed by Kofi');
    const cleared = await subscriptionPaymentsAdminService.setNote(recordedId, '   ');
    eq('a blank note clears it', cleared.staffNote, null);
    const same = await subscriptionPaymentsAdminService.removeEvidence(recordedId, 'nope');
    eq('removing evidence that is not there changes nothing', same.evidence, []);
    let code: number | null = null;
    try { await subscriptionPaymentsAdminService.refreshFromGateway(recordedId); } catch (e: any) { code = e.statusCode ?? e.status ?? null; }
    eq('"Check with Paystack" refuses an offline payment', code, 400);
  }

  console.log('\n▶ the receipt download');
  {
    // The same document the customer is emailed on success — but built here
    // with NO email sender configured, which is the point: a download must not
    // depend on Resend, and must not claim a receipt was sent.
    const before = await subscriptionPaymentsAdminService.get(recordedId);
    const built = await subscriptionReceiptService.buildReceiptForPayment(recordedId);
    ok('a paid payment renders a PDF', built.pdf.length > 500, `${built.pdf.length} bytes`);
    eq('  ...and the bytes really are a PDF', built.pdf.subarray(0, 5).toString('latin1'), '%PDF-');
    eq('the file is named by the receipt number', built.filename, `${built.receiptNumber}.pdf`);
    ok('the receipt number is derived from the reference', built.receiptNumber.startsWith('RCPT-'), built.receiptNumber);
    eq('the ledger row prints the SAME number as the document', before.receiptNumber, built.receiptNumber);

    const after = await subscriptionPaymentsAdminService.get(recordedId);
    eq('downloading is not sending — receiptSentAt untouched', after.receiptSentAt, before.receiptSentAt);

    // A receipt is proof that money arrived, so an unpaid row is refused
    // rather than rendered: a PDF stamped PAID for a pending payment is a
    // document a store could later hold us to.
    const cardRows = await subscriptionPaymentsAdminService.list({ tenantId: PAYSTACK_ONLY });
    const pending = cardRows.rows.find((r) => r.reference === 'sub-renew-abandoned-1');
    ok('the abandoned PENDING row is on file to refuse', !!pending);
    let pendingCode: number | null = null;
    try {
      await subscriptionReceiptService.buildReceiptForPayment(pending!.id);
    } catch (e: any) {
      pendingCode = e.statusCode ?? e.status ?? null;
    }
    eq('a PENDING payment has no receipt', pendingCode, 400);

    let missingCode: number | null = null;
    try {
      await subscriptionReceiptService.buildReceiptForPayment('no-such-payment-id');
    } catch (e: any) {
      missingCode = e.statusCode ?? e.status ?? null;
    }
    eq('an unknown payment is a 404', missingCode, 404);
  }

  await cleanup();
  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
