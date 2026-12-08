#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the payout RECONCILIATION backstop.
 *
 * THE CONTRACT: **a payout must never be stranded at PENDING because its
 * transfer webhook was missed.**
 *
 * Bug this pins (2026-07-17, live): a GH₵77.75 transfer left Paystack and the
 * shop received the money, but the ledger entry sat at PENDING forever — the
 * System console read "PENDING" and the shop's page read "SENDING". The ONLY
 * thing that finalised a payout was the `transfer.success` webhook, and there was
 * no fallback: a webhook that Paystack never emits (transfer events not
 * subscribed), drops, or that hits a transient error on our side leaves the money
 * moved but the ledger stuck. `reconcilePendingPayouts` closes that by asking
 * Paystack for the real status and applying it through the SAME settlement path as
 * the webhook (`_applyTransferOutcome`).
 *
 * Covers: a stranded PENDING settles to SUCCESS from Paystack and is idempotent
 * (A); a failed/reversed transfer restores the balance for retry (B, C); an
 * in-flight transfer is left alone (D); the grace window does not race a
 * just-created entry (E); a never-sent transfer (no code, Paystack 404) has its
 * captured money restored (F) while a coded transfer Paystack 404s on is left
 * PENDING rather than wrongly restored (G); the webhook still finalises through
 * the shared path including a success→reversed clawback (H); and the hourly sweep
 * reconciles stranded pendings for active tenants (I).
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator (which sets that var):
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-payout-reconcile.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { payoutService } from '../src/services/payout.service.js';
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

// ── Stubs. NOTHING in this file may reach the network. ──────────────────────
const STUB = {
  /** What fetchTransferStatus returns, per call. */
  transferStatus: {} as Awaited<ReturnType<typeof paystackService.fetchTransferStatus>>,
  /** Records every lookup so we can assert whether Paystack was consulted at all. */
  fetchCalls: [] as Array<{ transferCode?: string | null; reference?: string | null }>,
  secretKey: 'sk_test_central' as string | null,
};

paystackService.fetchTransferStatus = async (input: any) => {
  STUB.fetchCalls.push({ transferCode: input.transferCode, reference: input.reference });
  return STUB.transferStatus as any;
};
smsConfigService.getCentralPaystackSecret = async () => STUB.secretKey as any;
// The sweep reads the central balance; keep it out of the network too.
paystackService.getBalance = async () => ({ success: true, availableCents: 0, currency: 'GHS' });

const balDoc = (t: string) => appDb().doc(`tenants/${t}/payout_ledger/balance`);
const cfgDoc = (t: string) => appDb().doc(`tenants/${t}/settings/payout`);
const payoutsCol = (t: string) => appDb().collection(`tenants/${t}/payouts`);

/** Seed one PENDING payout entry. `ageMs` back-dates createdAt past the grace window. */
async function seedPending(
  t: string,
  opts: {
    amountCents: number;
    pendingBalance: number;
    lifetimePaid?: number;
    transferCode?: string | null;
    ageMs?: number;
  },
) {
  await appDb().doc(`tenants/${t}`).set({ status: 'ACTIVE', name: t }, { merge: true });
  await balDoc(t).set({
    pendingCents: opts.pendingBalance,
    lifetimePaidCents: opts.lifetimePaid ?? 0,
  });
  const ref = payoutsCol(t).doc();
  await ref.set({
    amountCents: opts.amountCents,
    netCents: opts.amountCents,
    feeCents: 0,
    recipientCode: 'RCP_test',
    network: 'MTN',
    phone: '0550000000',
    reference: `PO-${t}-${ref.id}`,
    paystackTransferCode: opts.transferCode === undefined ? `TRF_${ref.id}` : opts.transferCode,
    paystackReference: `PO-${t}-${ref.id}`,
    status: 'PENDING',
    createdAt: Timestamp.fromMillis(Date.now() - (opts.ageMs ?? 10 * 60_000)),
    settledAt: null,
  });
  return ref.id;
}

async function entry(t: string, id: string) {
  const d = await payoutsCol(t).doc(id).get();
  return d.data() as any;
}
async function balance(t: string) {
  const d = await balDoc(t).get();
  return d.data() as any;
}

async function cleanup(t: string) {
  const ps = await payoutsCol(t).get();
  await Promise.all(ps.docs.map((d) => d.ref.delete()));
  await balDoc(t).delete().catch(() => {});
  await cfgDoc(t).delete().catch(() => {});
  await appDb().doc(`tenants/${t}`).delete().catch(() => {});
  const idx = await appDb().collection('payout_index').get();
  await Promise.all(idx.docs.map((d) => d.ref.delete()));
}

async function scenario(title: string, fn: () => Promise<void>) {
  console.log(`\n== ${title} ==`);
  STUB.fetchCalls = [];
  STUB.secretKey = 'sk_test_central';
  await fn();
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  // ── A. THE LIVE BUG. A PENDING transfer that actually succeeded settles to
  //      SUCCESS from Paystack, credits lifetimePaid, and does NOT touch the
  //      (already-swept-to-zero) pending balance. Re-running is a no-op.
  await scenario('A: stranded PENDING → SUCCESS from Paystack, idempotent', async () => {
    const T = 'test-recon-success';
    const id = await seedPending(T, { amountCents: 7775, pendingBalance: 0 });
    STUB.transferStatus = { success: true, status: 'success' };

    const r1 = await payoutService.reconcilePendingPayouts(T);
    const e1 = await entry(T, id);
    const b1 = await balance(T);

    check('reported one settled', r1.settled === 1, JSON.stringify(r1));
    check('entry is SUCCESS', e1.status === 'SUCCESS', e1.status);
    check('settledAt stamped', e1.settledAt != null);
    check('lifetimePaid credited by the amount', b1.lifetimePaidCents === 7775, `got ${b1.lifetimePaidCents}`);
    check('pendingCents untouched (still 0)', b1.pendingCents === 0, `got ${b1.pendingCents}`);

    // Idempotent: a second reconcile (or a late webhook) must not re-credit.
    const r2 = await payoutService.reconcilePendingPayouts(T);
    const b2 = await balance(T);
    check('second reconcile settles nothing', r2.settled === 0 && r2.checked === 0, JSON.stringify(r2));
    check('lifetimePaid not double-credited', b2.lifetimePaidCents === 7775, `got ${b2.lifetimePaidCents}`);
    await cleanup(T);
  });

  // ── B. A genuinely failed transfer restores the money to pendingCents so the
  //      next sweep retries it, and records the reason.
  await scenario('B: PENDING → FAILED restores the balance', async () => {
    const T = 'test-recon-failed';
    const id = await seedPending(T, { amountCents: 1470, pendingBalance: 0 });
    STUB.transferStatus = { success: true, status: 'failed' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);
    const b = await balance(T);

    check('reported one failed', r.failed === 1, JSON.stringify(r));
    check('entry is FAILED', e.status === 'FAILED', e.status);
    check('balance restored (+1470) for retry', b.pendingCents === 1470, `got ${b.pendingCents}`);
    check('failure reason recorded', typeof e.failureReason === 'string' && e.failureReason.length > 0);
    await cleanup(T);
  });

  // ── C. A reversal is terminal and also restores the balance.
  await scenario('C: PENDING → REVERSED restores the balance', async () => {
    const T = 'test-recon-reversed';
    const id = await seedPending(T, { amountCents: 2000, pendingBalance: 0 });
    STUB.transferStatus = { success: true, status: 'reversed' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);
    const b = await balance(T);

    check('reported one failed (reversed counts here)', r.failed === 1, JSON.stringify(r));
    check('entry is REVERSED', e.status === 'REVERSED', e.status);
    check('balance restored (+2000)', b.pendingCents === 2000, `got ${b.pendingCents}`);
    await cleanup(T);
  });

  // ── D. Still in flight: Paystack says 'pending'. Leave it exactly as it is.
  await scenario('D: Paystack still pending → left PENDING, nothing written', async () => {
    const T = 'test-recon-inflight';
    const id = await seedPending(T, { amountCents: 1470, pendingBalance: 0 });
    STUB.transferStatus = { success: true, status: 'pending' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);
    const b = await balance(T);

    check('reported still pending', r.stillPending === 1 && r.settled === 0 && r.failed === 0, JSON.stringify(r));
    check('entry stays PENDING', e.status === 'PENDING', e.status);
    check('balance untouched', b.pendingCents === 0, `got ${b.pendingCents}`);
    await cleanup(T);
  });

  // ── E. THE GRACE WINDOW. A brand-new PENDING entry must not be reconciled — the
  //      webhook is very likely seconds away, and we must not race it.
  await scenario('E: within grace window → not checked at all', async () => {
    const T = 'test-recon-grace';
    const id = await seedPending(T, { amountCents: 1470, pendingBalance: 0, ageMs: 5_000 });
    STUB.transferStatus = { success: true, status: 'success' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);

    check('nothing checked (too fresh)', r.checked === 0, JSON.stringify(r));
    check('Paystack never consulted', STUB.fetchCalls.length === 0, `calls=${STUB.fetchCalls.length}`);
    check('entry still PENDING', e.status === 'PENDING', e.status);
    await cleanup(T);
  });

  // ── F. NEVER SENT. No transfer code was ever stored AND Paystack 404s on our
  //      reference → the request never landed; restore the captured money.
  await scenario('F: no code + Paystack 404 → FAILED, money restored', async () => {
    const T = 'test-recon-neversent';
    const id = await seedPending(T, { amountCents: 1470, pendingBalance: 0, transferCode: null });
    STUB.transferStatus = { success: false, notFound: true, errorMessage: 'Transfer not found' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);
    const b = await balance(T);

    check('reported one failed', r.failed === 1, JSON.stringify(r));
    check('looked up by reference (no code to use)', STUB.fetchCalls[0]?.transferCode == null && !!STUB.fetchCalls[0]?.reference);
    check('entry FAILED', e.status === 'FAILED', e.status);
    check('captured money restored (+1470)', b.pendingCents === 1470, `got ${b.pendingCents}`);
    await cleanup(T);
  });

  // ── G. CODED but Paystack 404s (should never happen). We must NOT restore money
  //      that Paystack may actually have moved — leave it PENDING for a human.
  await scenario('G: coded + Paystack 404 → left PENDING, not restored', async () => {
    const T = 'test-recon-code404';
    const id = await seedPending(T, { amountCents: 1470, pendingBalance: 0, transferCode: 'TRF_real' });
    STUB.transferStatus = { success: false, notFound: true, errorMessage: 'Transfer not found' };

    const r = await payoutService.reconcilePendingPayouts(T);
    const e = await entry(T, id);
    const b = await balance(T);

    check('nothing failed/settled', r.failed === 0 && r.settled === 0 && r.stillPending === 1, JSON.stringify(r));
    check('entry stays PENDING', e.status === 'PENDING', e.status);
    check('balance NOT restored', b.pendingCents === 0, `got ${b.pendingCents}`);
    await cleanup(T);
  });

  // ── H. The webhook still works through the shared path — including a success
  //      followed by a reversal (Paystack claws a landed transfer back), which must
  //      move the SUCCESS entry to REVERSED and restore the balance.
  await scenario('H: webhook success then reversed clawback', async () => {
    const T = 'test-recon-webhook';
    const id = await seedPending(T, { amountCents: 5000, pendingBalance: 0, transferCode: 'TRF_wh' });
    await appDb().collection('payout_index').doc('TRF_wh').set({ tenantId: T, payoutId: id });

    await payoutService.handleTransferWebhook({
      event: 'transfer.success',
      data: { transfer_code: 'TRF_wh' },
    });
    const eOk = await entry(T, id);
    const bOk = await balance(T);
    check('success webhook → SUCCESS', eOk.status === 'SUCCESS', eOk.status);
    check('lifetimePaid credited', bOk.lifetimePaidCents === 5000, `got ${bOk.lifetimePaidCents}`);

    await payoutService.handleTransferWebhook({
      event: 'transfer.reversed',
      data: { transfer_code: 'TRF_wh', reason: 'Recipient bounced' },
    });
    const eRev = await entry(T, id);
    const bRev = await balance(T);
    check('reversal webhook → REVERSED', eRev.status === 'REVERSED', eRev.status);
    check('balance restored on reversal (+5000)', bRev.pendingCents === 5000, `got ${bRev.pendingCents}`);
    await cleanup(T);
  });

  // ── I. THE HANDS-OFF PATH. The hourly sweep reconciles a stranded PENDING for an
  //      active tenant with no manual step — this is what heals the fleet.
  await scenario('I: sweepAllDueTenants reconciles stranded pendings', async () => {
    const T = 'test-recon-sweep';
    const id = await seedPending(T, { amountCents: 7775, pendingBalance: 0 });
    // Payouts OFF so the sweep itself does nothing — proving the settlement came
    // from reconciliation, not a fresh transfer.
    await cfgDoc(T).set({
      enabled: false,
      schedule: { cadence: 'EVERY_N_HOURS', everyHours: 6, hourOfDay: 0 },
      platformFeePercent: 0,
      minPayoutCents: 1000,
      momo: { network: 'MTN', phone: '0550000000', accountName: 'Test', recipientCode: 'RCP_test' },
    });
    STUB.transferStatus = { success: true, status: 'success' };

    const summary = await payoutService.sweepAllDueTenants(new Date());
    const e = await entry(T, id);

    check('summary counts the reconciled settle', summary.reconciledSettled >= 1, JSON.stringify({ reconciledSettled: summary.reconciledSettled }));
    check('entry settled to SUCCESS by the sweep', e.status === 'SUCCESS', e.status);
    await cleanup(T);
  });

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
