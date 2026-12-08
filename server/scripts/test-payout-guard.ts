#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the payout sweep's pre-flight balance guard.
 *
 * THE CONTRACT: **never capture money the gateway cannot send.**
 *
 * Every payout transfer spends the CENTRAL Paystack balance (`source: 'balance'`),
 * and Paystack debits its GH₵1 momo fee ON TOP of the amount — so a transfer needs
 * `balance >= amount + TRANSFER_FEE_CENTS` or it is rejected outright with
 * "Your balance is not enough to fulfil this request".
 *
 * Bug this pins (2026-07-13, live): the sweep called Paystack blind. It zeroed
 * pendingCents, stamped lastSweepAt, wrote a PENDING payout entry, got rejected,
 * then restored the money and marked the entry FAILED — a junk ledger row per
 * tenant per sweep, forever, that reads like a money bug. The underlying cause is
 * operational (Paystack Ghana auto-settles collections to the bank unless the
 * business is on "Manual payouts", so the Paystack balance sits at zero), but the
 * sweep must not churn while it is true.
 *
 * Covers: an unfunded gateway is a clean SKIP that writes nothing and leaves the
 * tenant DUE (A); the fee arithmetic is exact to the pesewa (B, C); the balance is
 * decremented within a run so a shared pot cannot be double-spent (D); an
 * unreadable balance FAILS OPEN rather than silently halting payouts (E); and a
 * missing central key skips instead of writing a FAILED entry (F).
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator (which sets that var):
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-payout-guard.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { payoutService, TRANSFER_FEE_CENTS } from '../src/services/payout.service.js';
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

// ── Stubs. Both are plain methods on the exported service consts, so they are
//    assignable. NOTHING in this file may reach the network.
const STUB = {
  /** What GET /balance reports. Set `throws` to simulate Paystack being down. */
  availableCents: 0,
  balanceThrows: false,
  /** Every initiateTransfer call, so we can assert it was NOT reached. */
  transferCalls: [] as Array<{ amountCents: number; reference: string }>,
  /** Central secret on file? */
  secretKey: 'sk_test_central' as string | null,
};

paystackService.getBalance = async () => {
  if (STUB.balanceThrows) {
    return { success: false, errorMessage: 'simulated Paystack outage' };
  }
  return { success: true, availableCents: STUB.availableCents, currency: 'GHS' };
};

paystackService.initiateTransfer = async (input: any) => {
  STUB.transferCalls.push({ amountCents: input.amountCents, reference: input.reference });
  return {
    success: true,
    transferCode: `TRF_${STUB.transferCalls.length}`,
    reference: input.reference,
    status: 'pending',
  };
};

smsConfigService.getCentralPaystackSecret = async () => STUB.secretKey as any;

const cfgDoc = (t: string) => appDb().doc(`tenants/${t}/settings/payout`);
const balDoc = (t: string) => appDb().doc(`tenants/${t}/payout_ledger/balance`);
const payoutsCol = (t: string) => appDb().collection(`tenants/${t}/payouts`);

/** A tenant with payouts on, a momo recipient, and `pendingCents` owed. */
async function seed(t: string, pendingCents: number) {
  await appDb().doc(`tenants/${t}`).set({ status: 'ACTIVE', name: t }, { merge: true });
  await cfgDoc(t).set({
    enabled: true,
    schedule: { cadence: 'EVERY_N_HOURS', everyHours: 6, hourOfDay: 0 },
    platformFeePercent: 0,
    minPayoutCents: 1000,
    momo: { network: 'MTN', phone: '0550000000', accountName: 'Test', recipientCode: 'RCP_test' },
    lastSweepAt: null,
    nextSweepAt: null,
  });
  await balDoc(t).set({ pendingCents, lifetimePaidCents: 0 });
}

async function cleanup(t: string) {
  const ps = await payoutsCol(t).get();
  await Promise.all(ps.docs.map((d) => d.ref.delete()));
  await cfgDoc(t).delete().catch(() => {});
  await balDoc(t).delete().catch(() => {});
  await appDb().doc(`tenants/${t}`).delete().catch(() => {});
}

async function state(t: string) {
  const [bal, cfg, ps] = await Promise.all([balDoc(t).get(), cfgDoc(t).get(), payoutsCol(t).get()]);
  return {
    pendingCents: (bal.data() as any)?.pendingCents ?? 0,
    lastSweepAt: (cfg.data() as any)?.lastSweepAt ?? null,
    payoutDocs: ps.size,
    statuses: ps.docs.map((d) => (d.data() as any).status),
  };
}

async function scenario(title: string, fn: () => Promise<void>) {
  console.log(`\n== ${title} ==`);
  STUB.transferCalls = [];
  STUB.balanceThrows = false;
  STUB.secretKey = 'sk_test_central';
  await fn();
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);
  console.log(`TRANSFER_FEE_CENTS = ${TRANSFER_FEE_CENTS}`);

  // ── A. THE LIVE BUG. GH₵14.70 owed, gateway empty. The sweep must write NOTHING
  //      and leave the tenant due, rather than capture-fail-restore and leave a
  //      FAILED row behind (which is what shipped, once per sweep, forever).
  await scenario('A: unfunded gateway → clean skip, nothing written', async () => {
    const T = 'test-payout-unfunded';
    await seed(T, 1470);
    STUB.availableCents = 0;

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);

    check('status is skipped/gateway_unfunded', r.status === 'skipped' && r.reason === 'gateway_unfunded', JSON.stringify(r));
    check('reports what it needed', r.requiredCents === 1470 + TRANSFER_FEE_CENTS, `required=${r.requiredCents}`);
    check('pendingCents untouched (still 1470)', s.pendingCents === 1470, `got ${s.pendingCents}`);
    check('NO payout doc written', s.payoutDocs === 0, `got ${s.payoutDocs}`);
    check('lastSweepAt NOT stamped → tenant stays due', s.lastSweepAt === null, `got ${s.lastSweepAt}`);
    check('Paystack never called', STUB.transferCalls.length === 0);
    await cleanup(T);
  });

  // ── B. Exactly enough: amount + fee, to the pesewa.
  await scenario('B: balance == amount + fee → sweeps', async () => {
    const T = 'test-payout-exact';
    await seed(T, 1470);
    STUB.availableCents = 1470 + TRANSFER_FEE_CENTS;

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);

    check('status is swept', r.status === 'swept', JSON.stringify(r));
    check('pendingCents zeroed', s.pendingCents === 0, `got ${s.pendingCents}`);
    check('one PENDING payout doc', s.payoutDocs === 1 && s.statuses[0] === 'PENDING', s.statuses.join(','));
    check('transfer sent for the full amount', STUB.transferCalls[0]?.amountCents === 1470);
    await cleanup(T);
  });

  // ── C. One pesewa short. This is the arithmetic the old code got wrong by not
  //      doing it at all: the FEE is charged ON TOP, so amount alone is not enough.
  await scenario('C: balance == amount + fee - 1 → blocked', async () => {
    const T = 'test-payout-shortfall';
    await seed(T, 1470);
    STUB.availableCents = 1470 + TRANSFER_FEE_CENTS - 1;

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);

    check('status is skipped/gateway_unfunded', r.status === 'skipped' && r.reason === 'gateway_unfunded', JSON.stringify(r));
    check('pendingCents untouched', s.pendingCents === 1470, `got ${s.pendingCents}`);
    check('Paystack never called', STUB.transferCalls.length === 0);
    await cleanup(T);
  });

  // ── D. The shared pot. Two tenants owed the same amount, but the balance covers
  //      only ONE. Without the in-run decrement, both would be measured against the
  //      opening balance and the second would be captured and rejected.
  await scenario('D: shared balance is decremented within a run', async () => {
    const T1 = 'test-payout-multi-1';
    const T2 = 'test-payout-multi-2';
    await seed(T1, 1470);
    await seed(T2, 1470);
    STUB.availableCents = 1470 + TRANSFER_FEE_CENTS; // enough for exactly one

    const summary = await payoutService.sweepAllDueTenants(new Date());
    const s1 = await state(T1);
    const s2 = await state(T2);

    check('exactly one tenant swept', summary.swept === 1, `swept=${summary.swept}`);
    check('exactly one tenant blocked', summary.blocked === 1, `blocked=${summary.blocked}`);
    check('only one transfer attempted', STUB.transferCalls.length === 1, `calls=${STUB.transferCalls.length}`);
    // The summary must report the OPENING balance, not the residue. Reading the
    // mutated figure made a run that successfully paid someone log "balance GHS 0.00",
    // which reads during triage as an account that started empty.
    check(
      'summary reports the opening balance, not the residue',
      summary.gateway?.availableCents === 1470 + TRANSFER_FEE_CENTS,
      `got ${summary.gateway?.availableCents}`,
    );
    check('summary also reports what is left', summary.gateway?.remainingCents === 0, `got ${summary.gateway?.remainingCents}`);
    check(
      'the blocked tenant keeps its money and writes no doc',
      (s1.pendingCents === 1470 && s1.payoutDocs === 0) || (s2.pendingCents === 1470 && s2.payoutDocs === 0),
      `t1=${JSON.stringify(s1)} t2=${JSON.stringify(s2)}`,
    );
    check('the paid tenant is zeroed', s1.pendingCents === 0 || s2.pendingCents === 0);
    await cleanup(T1);
    await cleanup(T2);
  });

  // ── E. FAIL OPEN. If Paystack's balance endpoint is down we must still attempt the
  //      transfer: the capture/_failPayout path is already money-safe on a rejection,
  //      and blocking here would silently stop paying every shop on a transient blip.
  await scenario('E: unreadable balance fails OPEN (still attempts)', async () => {
    const T = 'test-payout-blind';
    await seed(T, 1470);
    STUB.balanceThrows = true;

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);

    check('status is swept (attempted anyway)', r.status === 'swept', JSON.stringify(r));
    check('Paystack transfer WAS attempted', STUB.transferCalls.length === 1);
    check('pendingCents zeroed by the capture', s.pendingCents === 0, `got ${s.pendingCents}`);
    await cleanup(T);
  });

  // ── G. THE RACE. The pre-transaction check is read outside the capture, so an order
  //      paid in between would push the real captured amount above what was proven
  //      fundable. The authoritative check therefore lives INSIDE the capture
  //      transaction: here the gateway covers the balance we first read (1470) but a
  //      late credit lifts pending to 2000, and the sweep must refuse to capture it.
  await scenario('G: a credit landing mid-sweep cannot capture unfundable money', async () => {
    const T = 'test-payout-race';
    await seed(T, 1470);
    STUB.availableCents = 1470 + TRANSFER_FEE_CENTS; // funds 1470, but NOT 2000

    // Simulate the concurrent order payment: bump pendingCents after the guard's
    // pre-read but before the capture, by hooking the balance read.
    const realGetBalance = paystackService.getBalance;
    paystackService.getBalance = async (...args: any[]) => {
      const r = await (realGetBalance as any)(...args);
      await balDoc(T).set({ pendingCents: 2000, lifetimePaidCents: 0 }); // a payment lands
      return r;
    };

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);
    paystackService.getBalance = realGetBalance;

    check('refuses to capture the grown balance', r.status === 'skipped' && r.reason === 'gateway_unfunded', JSON.stringify(r));
    check('pendingCents intact at the grown figure (2000)', s.pendingCents === 2000, `got ${s.pendingCents}`);
    check('NO payout doc written', s.payoutDocs === 0, `got ${s.payoutDocs}`);
    check('lastSweepAt NOT stamped', s.lastSweepAt === null, `got ${s.lastSweepAt}`);
    check('Paystack transfer never attempted', STUB.transferCalls.length === 0);
    await cleanup(T);
  });

  // ── F. No central key: skip, do not write a FAILED entry. The old code captured
  //      the money and then failed it back, leaving a junk row for a config problem.
  await scenario('F: no central key → skip, no FAILED row', async () => {
    const T = 'test-payout-nokey';
    await seed(T, 1470);
    STUB.availableCents = 100000;
    STUB.secretKey = null;

    const r = await payoutService.runSweepForTenant(T, new Date());
    const s = await state(T);

    check('status is skipped/no_central_key', r.status === 'skipped' && r.reason === 'no_central_key', JSON.stringify(r));
    check('pendingCents untouched', s.pendingCents === 1470, `got ${s.pendingCents}`);
    check('NO payout doc written', s.payoutDocs === 0, `got ${s.payoutDocs}`);
    check('Paystack never called', STUB.transferCalls.length === 0);

    // ...and it must count as BLOCKED, not as a benign skip. `blocked`/`failed` are
    // what the payoutSweep Cloud Function escalates to ERROR on. Filed under
    // `skipped` (alongside the perfectly normal `not_due`/`below_min`), a run in
    // which NOBODY can be paid would log at INFO and page no one — which is the
    // exact silent failure this whole change exists to eliminate.
    const summary = await payoutService.sweepAllDueTenants(new Date());
    check('sweep counts it as blocked, not skipped', summary.blocked >= 1, `blocked=${summary.blocked}`);
    check(
      'the Cloud Function ERROR gate would fire',
      (summary.blocked ?? 0) > 0 || (summary.failed ?? 0) > 0,
      JSON.stringify({ blocked: summary.blocked, failed: summary.failed }),
    );
    await cleanup(T);
  });

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
