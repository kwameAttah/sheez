#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the payout BREAKDOWN / transparency feature.
 *
 * THE CONTRACT: a payout must be able to explain itself — which orders composed it,
 * and what deduction produced the net amount the shop received — and that itemisation
 * must FOLLOW THE MONEY across a failure (a failed payout's orders reappear on the
 * retry, not stranded under the failed attempt).
 *
 * The money path is untouched: `pendingCents` and `payout.amountCents` remain the
 * authority. Attribution is a best-effort denormalisation layer on top — so these
 * tests assert the itemisation is correct AND that it never contradicts the money.
 *
 * Covers: creditForOrder itemises + marks a credit unswept (A); a capture attributes
 * exactly its constituent credits and stores the deduction summary, and getPayoutBreakdown
 * returns the orders (B); a credit landing AFTER the capture is NOT mis-attributed (C);
 * a failed payout RELEASES its credits back to pending and the retry re-claims them (D).
 *
 * Refuses to run unless FIRESTORE_EMULATOR_HOST is set. Run through the emulator:
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-payout-breakdown.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { payoutService } from '../src/services/payout.service.js';
import { paystackService } from '../src/services/paystack.service.js';
import { smsConfigService } from '../src/services/sms-config.service.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); }
  else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}

// Stubs — nothing reaches the network.
const STUB = { transferCode: 1 };
paystackService.getBalance = async () => ({ success: true, availableCents: 10_000_000, currency: 'GHS' });
smsConfigService.getCentralPaystackSecret = async () => 'sk_test_central' as any;
paystackService.initiateTransfer = async (input: any) => ({
  success: true, transferCode: `TRF_${STUB.transferCode++}`, reference: input.reference, status: 'pending',
});

const cfgDoc = (t: string) => appDb().doc(`tenants/${t}/settings/payout`);
const balDoc = (t: string) => appDb().doc(`tenants/${t}/payout_ledger/balance`);
const payoutsCol = (t: string) => appDb().collection(`tenants/${t}/payouts`);
const creditsCol = (t: string) => appDb().collection(`tenants/${t}/payout_credits`);

/** A tenant with payouts on and a 10% platform fee. */
async function seed(t: string, platformFeePercent = 10) {
  await appDb().doc(`tenants/${t}`).set({ status: 'ACTIVE', name: t }, { merge: true });
  await cfgDoc(t).set({
    enabled: true,
    schedule: { cadence: 'EVERY_N_HOURS', everyHours: 6, hourOfDay: 0 },
    platformFeePercent,
    minPayoutCents: 100,
    momo: { network: 'MTN', phone: '0550000000', accountName: 'Test', recipientCode: 'RCP_test' },
    lastSweepAt: null,
    nextSweepAt: null,
  });
  await balDoc(t).set({ pendingCents: 0, lifetimePaidCents: 0 });
}
async function cleanup(t: string) {
  for (const col of [payoutsCol(t), creditsCol(t)]) {
    const s = await col.get();
    await Promise.all(s.docs.map((d) => d.ref.delete()));
  }
  await cfgDoc(t).delete().catch(() => {});
  await balDoc(t).delete().catch(() => {});
  await appDb().doc(`tenants/${t}`).delete().catch(() => {});
}
const credit = (t: string, ref: string, ghs: number, orders: any[]) =>
  tenantStorage.run({ tenantId: t, tenantSlug: '' }, () =>
    payoutService.creditForOrder({ reference: ref, amountGhs: ghs, orders }));
const sweep = (t: string) => payoutService.runSweepForTenant(t, new Date(), { force: true });
const breakdown = (t: string, id: string) =>
  tenantStorage.run({ tenantId: t, tenantSlug: '' }, () => payoutService.getPayoutBreakdown(id));
const balance = async (t: string) => (await balDoc(t).get()).data() as any;

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  // ── A. creditForOrder itemises the credit and leaves it unswept, and the money
  //      (net after the 10% fee) is what accrues to pending.
  console.log('\n== A: creditForOrder itemises + marks unswept ==');
  {
    const T = 'test-bd-credit';
    await seed(T, 10);
    await credit(T, 'ORD-1001-x', 20, [{ orderId: 'o1', orderNumber: '#1001', goodsCents: 2000 }]);
    const cs = await creditsCol(T).get();
    const c = cs.docs[0].data() as any;
    const b = await balance(T);
    check('one credit written', cs.size === 1);
    check('gross = 2000, net = 1800 (10% kept)', c.grossCents === 2000 && c.netCents === 1800, `${c.grossCents}/${c.netCents}`);
    check('order itemised on the credit', c.orders?.[0]?.orderNumber === '#1001' && c.orders?.[0]?.goodsCents === 2000);
    check('platform fee snapshotted', c.platformFeePercent === 10);
    check('credit is unswept (payoutId null)', c.payoutId === null);
    check('pending accrued the NET only', b.pendingCents === 1800, `got ${b.pendingCents}`);
    await cleanup(T);
  }

  // ── B. THE FEATURE. Two orders → one payout. The capture attributes both credits,
  //      stores the deduction summary, and getPayoutBreakdown returns the orders.
  console.log('\n== B: capture attributes credits; breakdown itemises orders + deductions ==');
  {
    const T = 'test-bd-capture';
    await seed(T, 10);
    // Each order also carries a customer-side 2.5% processing fee (on top, kept by the platform).
    await credit(T, 'ORD-2001-x', 20, [{ orderId: 'o1', orderNumber: '#2001', goodsCents: 2000, processingFeeCents: 50 }]);
    await credit(T, 'ORD-2002-x', 30, [{ orderId: 'o2', orderNumber: '#2002', goodsCents: 3000, processingFeeCents: 75 }]);

    // Before the sweep, these unswept credits ARE the pending balance (wallet view).
    const pend = await tenantStorage.run({ tenantId: T, tenantSlug: '' }, () =>
      payoutService.getPendingBreakdown());
    check('pending breakdown lists both unswept orders', pend.orders.length === 2, `got ${pend.orders.length}`);
    check('pending net = 4500, processing fee = 125, charged = 5125',
      pend.netCents === 4500 && pend.processingFeeCents === 125 && pend.chargedCents === 5125,
      JSON.stringify({ net: pend.netCents, pf: pend.processingFeeCents, charged: pend.chargedCents }));

    const r = await sweep(T);
    check('swept', r.status === 'swept', JSON.stringify(r));

    // After the sweep the credits are attributed to the payout, so pending is empty.
    const pendAfter = await tenantStorage.run({ tenantId: T, tenantSlug: '' }, () =>
      payoutService.getPendingBreakdown());
    check('pending is empty after sweep', pendAfter.orders.length === 0 && pendAfter.netCents === 0, JSON.stringify(pendAfter));

    const payout = (await payoutsCol(T).get()).docs[0];
    const pid = payout.id;
    const pdata = payout.data() as any;
    // gross 5000, fee 10% → net 4500; the payout pays the net.
    check('payout amount = net (4500)', pdata.amountCents === 4500, `got ${pdata.amountCents}`);
    check('stored breakdown: gross 5000', pdata.breakdown?.grossCents === 5000, JSON.stringify(pdata.breakdown));
    check('stored breakdown: platform fee 500', pdata.breakdown?.platformFeeCents === 500);
    check('stored breakdown: net 4500', pdata.breakdown?.netCents === 4500);
    check('stored breakdown: 2 orders', pdata.breakdown?.orderCount === 2);

    const bd = await breakdown(T, pid);
    check('getPayoutBreakdown itemized', bd?.itemized === true);
    check('breakdown gross/fee/net', bd?.grossCents === 5000 && bd?.platformFeeCents === 500 && bd?.netCents === 4500,
      JSON.stringify({ g: bd?.grossCents, f: bd?.platformFeeCents, n: bd?.netCents }));
    check('breakdown lists both orders', bd?.orders.length === 2 &&
      bd!.orders.map((o) => o.orderNumber).sort().join(',') === '#2001,#2002',
      JSON.stringify(bd?.orders.map((o) => o.orderNumber)));
    check('sum of order goods == gross', (bd?.orders.reduce((s, o) => s + (o.goodsCents ?? 0), 0)) === 5000);
    // The customer-side processing fee is surfaced (kept by the platform, on top of goods).
    check('breakdown processing fee (125)', bd?.processingFeeCents === 125, `got ${bd?.processingFeeCents}`);
    check('breakdown charged = gross + processing (5125)', bd?.chargedCents === 5125, `got ${bd?.chargedCents}`);
    // The itemisation must not contradict the money.
    check('breakdown net == payout amount', bd?.netCents === pdata.amountCents);
    await cleanup(T);
  }

  // ── C. A credit that lands AFTER the capture belongs to the NEXT payout — the
  //      capture must not sweep it into THIS payout's breakdown.
  console.log('\n== C: a post-capture credit is not mis-attributed ==');
  {
    const T = 'test-bd-boundary';
    await seed(T, 0);
    await credit(T, 'ORD-3001-x', 10, [{ orderNumber: '#3001', goodsCents: 1000 }]);
    const r1 = await sweep(T);
    const p1 = (await payoutsCol(T).orderBy('createdAt').get()).docs[0].id;

    // A new order is paid AFTER the first capture.
    await credit(T, 'ORD-3002-x', 25, [{ orderNumber: '#3002', goodsCents: 2500 }]);
    const bd1 = await breakdown(T, p1);
    check('first swept', r1.status === 'swept');
    check('payout #1 has only order #3001', bd1?.orders.length === 1 && bd1?.orders[0].orderNumber === '#3001',
      JSON.stringify(bd1?.orders.map((o) => o.orderNumber)));
    check('the later order is still pending, unswept', (await balance(T)).pendingCents === 2500,
      `got ${(await balance(T)).pendingCents}`);

    // Second sweep claims exactly the later order.
    const r2 = await sweep(T);
    const p2 = (await payoutsCol(T).orderBy('createdAt').get()).docs[1].id;
    const bd2 = await breakdown(T, p2);
    check('second swept', r2.status === 'swept');
    check('payout #2 has only order #3002', bd2?.orders.length === 1 && bd2?.orders[0].orderNumber === '#3002',
      JSON.stringify(bd2?.orders.map((o) => o.orderNumber)));
    await cleanup(T);
  }

  // ── D. FOLLOW THE MONEY. A failed payout releases its credits back to pending; the
  //      retry re-claims them so the orders appear on the payout that actually paid.
  console.log('\n== D: a failed payout releases its orders; the retry re-claims them ==');
  {
    const T = 'test-bd-failretry';
    await seed(T, 10);
    await credit(T, 'ORD-4001-x', 50, [{ orderNumber: '#4001', goodsCents: 5000 }]);
    const r = await sweep(T);
    const p1 = (await payoutsCol(T).get()).docs[0].id;
    check('swept into payout #1', r.status === 'swept');
    check('order attributed to #1', (await breakdown(T, p1))?.orders.length === 1);

    // The transfer fails (webhook / reconcile path) → balance restored, credits released.
    await payoutService._applyTransferOutcome(T, p1, 'FAILED', 'Recipient rejected');
    const bFail = await balance(T);
    const bdFail = await breakdown(T, p1);
    check('balance restored (net 4500 back to pending)', bFail.pendingCents === 4500, `got ${bFail.pendingCents}`);
    check('failed payout no longer itemises (orders released)', bdFail?.itemized === false && bdFail?.orders.length === 0);
    check('failed payout keeps its stored summary as a record', bdFail?.grossCents === 5000);

    // Retry sweep re-claims the released order.
    const r2 = await sweep(T);
    const payouts = (await payoutsCol(T).orderBy('createdAt').get()).docs;
    const p2 = payouts[payouts.length - 1].id;
    const bd2 = await breakdown(T, p2);
    check('retry swept', r2.status === 'swept');
    check('the order now appears on the RETRY payout', bd2?.orders.length === 1 && bd2?.orders[0].orderNumber === '#4001',
      JSON.stringify(bd2?.orders.map((o) => o.orderNumber)));
    check('retry breakdown net == its amount', bd2?.netCents === (payouts[payouts.length - 1].data() as any).amountCents);
    await cleanup(T);
  }

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => { console.error(err); process.exit(1); });
