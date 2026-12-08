import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantRoot, tenantStorage } from '../lib/tenant-context.js';
import {
  payoutConfigService,
  balanceRef,
  configRef,
  type PayoutConfig,
} from './payout-config.service.js';
import { paystackService } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';

/**
 * The money engine for automatic payouts.
 *
 * Flow:
 *   1. Online orders collected on the CENTRAL account credit the tenant's
 *      pending balance (`creditForOrder`, idempotent per Paystack reference).
 *   2. A scheduled sweep transfers each due tenant's whole pending balance to
 *      the owner's momo recipient (`runSweepForTenant` / `sweepAllDueTenants`).
 *   3. Paystack confirms each transfer asynchronously via the transfer webhook
 *      (`handleTransferWebhook`): success finalises the payout; failure/reversal
 *      restores the pending balance so the next sweep retries it.
 *
 * All amounts are pesewas (integer). The balance/ledger live natively under
 * `tenants/{id}/...` in the Foodbase Firestore.
 */

export type PayoutStatus = 'PENDING' | 'SUCCESS' | 'FAILED' | 'REVERSED';

/**
 * Paystack's flat fee for a GHS mobile-money transfer, in pesewas. It is debited
 * from the Paystack balance ON TOP of the amount sent, so the balance must cover
 * `amount + TRANSFER_FEE_CENTS` or Paystack rejects the transfer outright.
 * https://support.paystack.com/en/articles/2130370
 */
export const TRANSFER_FEE_CENTS = 100;

/**
 * The CENTRAL account's spendable Paystack balance for the duration of one sweep
 * run. Read ONCE per run and threaded through every tenant, because the whole
 * platform spends the same pot: `availableCents` is DECREMENTED in place as each
 * tenant is paid, so tenant N+1 is measured against what is actually left rather
 * than against a stale figure from the top of the run.
 */
export interface GatewayFunds {
  secretKey: string;
  availableCents: number;
  currency: string;
}

export interface PayoutEntry {
  id: string;
  amountCents: number;
  netCents: number;
  feeCents: number;
  recipientCode: string;
  network: string;
  phone: string;
  reference: string;
  paystackTransferCode: string | null;
  paystackReference: string | null;
  status: PayoutStatus;
  failureReason?: string;
  createdAt: Date | null;
  settledAt: Date | null;
  /** Denormalised deduction summary (populated at capture; see getPayoutBreakdown). */
  breakdown?: {
    grossCents: number;
    platformFeeCents: number;
    netCents: number;
    orderCount: number;
  } | null;
}

/** One order's contribution to a payout, for the transparency breakdown. */
export interface PayoutBreakdownOrder {
  orderId: string | null;
  orderNumber: string | null;
  goodsCents: number | null;
  reference: string;
  paidAt: Date | null;
}

export interface PayoutBreakdown {
  payout: PayoutEntry;
  /** Goods subtotal — the order cost the shop is owed. */
  grossCents: number;
  /** Platform's cut deducted from the shop (0 when the shop keeps the full order cost). */
  platformFeeCents: number;
  /** The customer-side online processing fee, charged ON TOP and kept by the platform (NOT in the payout). */
  processingFeeCents: number;
  /** What the customer actually paid: goods + processing fee. */
  chargedCents: number;
  /** What the shop received (== the payout amount): goods − platform fee. */
  netCents: number;
  /** Whether an itemised order list is available (false for pre-feature or released payouts). */
  itemized: boolean;
  orders: PayoutBreakdownOrder[];
}

/** Firestore doc ids can't contain '/'. Paystack refs are otherwise safe. */
function safeId(reference: string): string {
  return reference.replace(/[^A-Za-z0-9_.-]/g, '_').slice(0, 300);
}

function payoutsCol() {
  return getTenantRoot().collection('payouts');
}

function creditsCol() {
  return getTenantRoot().collection('payout_credits');
}

/** Whether a sweep is due now given the schedule and last-sweep time. */
export function isSweepDue(config: PayoutConfig, now: Date): boolean {
  const last = config.lastSweepAt;
  if (config.schedule.cadence === 'EVERY_N_HOURS') {
    if (!last) return true;
    return now.getTime() - last.getTime() >= config.schedule.everyHours * 3_600_000;
  }
  // DAILY — due once we've passed today's scheduled hour and haven't swept since.
  const dueToday = new Date(
    Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate(), config.schedule.hourOfDay),
  );
  if (now < dueToday) return false;
  return !last || last < dueToday;
}

/** The next scheduled sweep instant (informational, stored on the config). */
export function computeNextSweep(config: PayoutConfig, now: Date): Date {
  if (config.schedule.cadence === 'EVERY_N_HOURS') {
    return new Date(now.getTime() + config.schedule.everyHours * 3_600_000);
  }
  const todayAtHour = new Date(
    Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate(), config.schedule.hourOfDay),
  );
  if (now < todayAtHour) return todayAtHour;
  return new Date(todayAtHour.getTime() + 86_400_000);
}

export const payoutService = {
  /**
   * Credit a centrally-collected order payment to the tenant's pending payout
   * balance. Idempotent per Paystack `reference` (a marker doc), so the webhook
   * and the client verify path can both call it safely. Callers MUST only pass
   * payments collected on the central account (`managedCentrally`).
   */
  async creditForOrder(input: {
    reference: string;
    amountGhs: number;
    /**
     * The order(s) this payment covers, for the payout breakdown shown to the shop
     * and platform staff. Optional and purely for transparency — the money math uses
     * `amountGhs` only. One entry for a storefront order; several for a multi-day
     * pre-order batch (one payment, many delivery days).
     */
    orders?: Array<{
      orderId?: string | null;
      orderNumber?: string | null;
      goodsCents?: number;
      /** The online processing fee the customer paid ON TOP for this order (platform revenue). */
      processingFeeCents?: number;
    }>;
  }): Promise<{ credited: boolean; netCents: number }> {
    const config = await payoutConfigService.get();
    if (!config.enabled) return { credited: false, netCents: 0 };

    const gross = Math.round(input.amountGhs * 100);
    if (gross <= 0) return { credited: false, netCents: 0 };
    const net = Math.round(gross * (1 - config.platformFeePercent / 100));
    if (net <= 0) return { credited: false, netCents: 0 };

    // Itemisation for the payout breakdown. Denormalised snapshot — `gross`/`net`
    // above stay the money authority; this only records WHICH orders and what
    // deduction produced this credit.
    const orders = (input.orders ?? []).map((o) => ({
      orderId: o.orderId ?? null,
      orderNumber: o.orderNumber ?? null,
      goodsCents: typeof o.goodsCents === 'number' ? o.goodsCents : null,
      processingFeeCents:
        typeof o.processingFeeCents === 'number' ? o.processingFeeCents : null,
    }));
    // The online processing fee the customer paid ON TOP of the goods total. It is
    // platform revenue, collected into the central account and NOT part of this credit
    // (the credit is the goods total) — recorded only so the breakdown can show the shop
    // what its customer actually paid and what Sheez kept.
    const processingFeeCents = orders.reduce((s, o) => s + (o.processingFeeCents ?? 0), 0);

    const creditRef = creditsCol().doc(safeId(input.reference));
    const balRef = balanceRef();
    let credited = false;
    await appDb().runTransaction(async (t) => {
      const marker = await t.get(creditRef);
      if (marker.exists) return;
      t.set(creditRef, {
        reference: input.reference,
        grossCents: gross,
        netCents: net,
        // The deduction rate that produced `net`, snapshotted so history stays truthful
        // if the platform fee later changes.
        platformFeePercent: config.platformFeePercent,
        // The customer-side online processing fee (charged ON TOP, kept by Sheez).
        processingFeeCents,
        orders,
        // Which payout swept this credit. null = still pending (mirrors pendingCents);
        // stamped at capture, reset to null if that payout later fails/reverses.
        payoutId: null,
        createdAt: FieldValue.serverTimestamp(),
      });
      t.set(
        balRef,
        {
          pendingCents: FieldValue.increment(net),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      credited = true;
    });
    return { credited, netCents: net };
  },

  /**
   * Record WHICH order credits composed a just-captured payout, for the transparency
   * breakdown. Best-effort and OUTSIDE the money path: `pendingCents` and the payout's
   * `amountCents` remain the money authority, so a failure here can never lose money —
   * only leave a breakdown temporarily unpopulated.
   *
   * Claims every still-pending credit (`payoutId == null`) created no later than this
   * payout's capture instant. The `createdAt <= capture` bound is what stops a credit
   * that landed AFTER the capture — whose money accrues into the NEXT payout — from
   * being mis-attributed here: Firestore serialises the two on the shared balance doc,
   * so any credit included in this payout's amount necessarily committed before it.
   */
  async _attributeCreditsToPayout(payoutId: string): Promise<void> {
    const payoutSnap = await payoutsCol().doc(payoutId).get();
    if (!payoutSnap.exists) return;
    const created = (payoutSnap.data() as any).createdAt;
    const boundaryMs = created instanceof Timestamp ? created.toMillis() : Date.now();

    const snap = await creditsCol().where('payoutId', '==', null).get();
    const mine = snap.docs.filter((d) => {
      const c = (d.data() as any).createdAt;
      const ms = c instanceof Timestamp ? c.toMillis() : 0;
      return ms > 0 && ms <= boundaryMs;
    });
    if (mine.length === 0) return;

    let grossCents = 0;
    let netCents = 0;
    let processingFeeCents = 0;
    let orderCount = 0;
    // Chunk under Firestore's 500-write batch limit.
    for (let i = 0; i < mine.length; i += 400) {
      const batch = appDb().batch();
      for (const d of mine.slice(i, i + 400)) {
        const data = d.data() as any;
        grossCents += data.grossCents ?? 0;
        netCents += data.netCents ?? 0;
        processingFeeCents += data.processingFeeCents ?? 0;
        orderCount += Array.isArray(data.orders) && data.orders.length ? data.orders.length : 1;
        batch.update(d.ref, { payoutId });
      }
      await batch.commit();
    }
    await payoutsCol()
      .doc(payoutId)
      .set(
        {
          breakdown: {
            grossCents,
            platformFeeCents: grossCents - netCents,
            netCents,
            // The customer-side online processing fee across these orders (platform
            // revenue, charged on top — NOT part of the payout amount).
            processingFeeCents,
            orderCount,
            creditCount: mine.length,
          },
        },
        { merge: true },
      );
  },

  /**
   * Release a failed/reversed payout's credits back to pending so the next sweep
   * re-claims them — the itemisation mirror of the `pendingCents` restore. Best-effort;
   * the stored `breakdown` summary on the failed payout is left as the record of what it
   * attempted.
   */
  async _unattributeCredits(payoutId: string): Promise<void> {
    const snap = await creditsCol().where('payoutId', '==', payoutId).get();
    if (snap.empty) return;
    for (let i = 0; i < snap.docs.length; i += 400) {
      const batch = appDb().batch();
      for (const d of snap.docs.slice(i, i + 400)) batch.update(d.ref, { payoutId: null });
      await batch.commit();
    }
  },

  /**
   * Read the CENTRAL account's key + spendable Paystack balance. Tenant-context
   * free (the secret lives in `platform_config`), so a sweep run can hoist this
   * out of the per-tenant loop and pay everyone from one reading.
   */
  async getGatewayFunds(): Promise<
    | { ok: true; funds: GatewayFunds }
    | { ok: false; reason: 'no_central_key' | 'unreadable'; message?: string }
  > {
    const secretKey = await smsConfigService.getCentralPaystackSecret();
    if (!secretKey) return { ok: false, reason: 'no_central_key' };

    const balance = await paystackService.getBalance(secretKey);
    if (!balance.success) {
      return { ok: false, reason: 'unreadable', message: balance.errorMessage };
    }
    return {
      ok: true,
      funds: {
        secretKey,
        availableCents: balance.availableCents ?? 0,
        currency: balance.currency ?? 'GHS',
      },
    };
  },

  /**
   * Sweep one tenant's pending balance to the owner's momo if a payout is due.
   * Establishes its own tenant context so it can be called from the scheduler
   * loop. Returns a small result describing what happened.
   *
   * `opts.gateway` is the balance reading shared across a whole sweep run; when
   * omitted (the `/run-now` path) it is read here for the single tenant.
   */
  async runSweepForTenant(
    tenantId: string,
    now: Date = new Date(),
    opts: { force?: boolean; gateway?: GatewayFunds } = {},
  ): Promise<{
    status: 'swept' | 'skipped' | 'failed';
    reason?: string;
    amountCents?: number;
    payoutId?: string;
    gatewayAvailableCents?: number;
    requiredCents?: number;
    currency?: string;
  }> {
    return tenantStorage.run({ tenantId, tenantSlug: '' }, async () => {
      const config = await payoutConfigService.get();
      if (!config.enabled || !config.momo?.recipientCode) {
        return { status: 'skipped', reason: 'disabled' } as const;
      }
      // `force` is the manual "Retry payout now" path.
      //
      // A failed transfer is not lost — _failPayout restores the money to
      // pendingCents and the next sweep picks it up. But lastSweepAt is stamped
      // BELOW, inside the capture transaction, BEFORE Paystack is called. So a
      // failure still advances the schedule, and the retry waits a full cadence
      // (an hour, for a tenant on EVERY_N_HOURS=1). With a rejecting account that
      // burns an hour per attempt, and after fixing the cause you would sit and
      // wait to find out whether it worked. Forcing skips only the due check —
      // every other guard (enabled, recipient, minimum, atomic capture) still
      // applies, so it cannot double-pay: the capture transaction zeroes the
      // balance, and a concurrent sweep finds nothing to send.
      if (!opts.force && !isSweepDue(config, now)) {
        return { status: 'skipped', reason: 'not_due' } as const;
      }

      // ── Pre-flight the funding source, BEFORE the capture transaction. ──────
      //
      // Every transfer spends the CENTRAL Paystack balance (`source: 'balance'`),
      // and Paystack debits its GH₵1 momo fee ON TOP of the amount. If the balance
      // cannot cover `amount + fee` it rejects with "Your balance is not enough to
      // fulfil this request" — deterministically, every time.
      //
      // Capturing first and discovering that afterwards is what the old code did:
      // it zeroed pendingCents, stamped lastSweepAt, wrote a PENDING entry, got
      // rejected, then restored the money and marked the entry FAILED — a junk
      // ledger row per tenant per sweep, forever, that reads like a money bug.
      //
      // Skipping here instead means NOTHING is written: the balance keeps accruing,
      // lastSweepAt is NOT stamped, so the tenant stays *due* and goes out on the
      // very next run once the gateway is funded — no cadence wait, no manual retry.
      const pendingBalance = await payoutConfigService.getBalance();
      if (pendingBalance.pendingCents < config.minPayoutCents) {
        return { status: 'skipped', reason: 'below_min' } as const;
      }

      let funds: GatewayFunds | undefined = opts.gateway;
      if (!funds) {
        const resolved = await this.getGatewayFunds();
        if (!resolved.ok && resolved.reason === 'no_central_key') {
          return { status: 'skipped', reason: 'no_central_key' } as const;
        }
        // An UNREADABLE balance fails OPEN. This guard is an observability
        // optimisation, not a money invariant — the capture/_failPayout path below
        // is already safe on a rejection. Blocking here would silently stop paying
        // every shop whenever Paystack's balance endpoint hiccups, which is a far
        // worse failure than the junk ledger row it exists to prevent.
        if (!resolved.ok) {
          console.warn(
            `[payout] could not read the central Paystack balance (${resolved.message}); ` +
              'attempting the transfer anyway',
          );
        } else {
          funds = resolved.funds;
        }
      }

      // Cheap early-out on the figure we just read, so the common blocked case does
      // not even open a transaction. The AUTHORITATIVE check is inside the capture
      // below — this one is racy by construction (an order could be paid between the
      // two reads) and must not be the only one.
      if (funds && funds.availableCents < pendingBalance.pendingCents + TRANSFER_FEE_CENTS) {
        return {
          status: 'skipped',
          reason: 'gateway_unfunded',
          amountCents: pendingBalance.pendingCents,
          gatewayAvailableCents: funds.availableCents,
          requiredCents: pendingBalance.pendingCents + TRANSFER_FEE_CENTS,
          currency: funds.currency,
        } as const;
      }

      const balRef = balanceRef();
      const cfgRef = configRef();
      const payoutRef = payoutsCol().doc();
      const reference = `PO-${tenantId}-${payoutRef.id}`;
      const nextSweep = computeNextSweep(config, now);

      // Atomically capture + zero the balance and advance the schedule, so a
      // duplicate/concurrent sweep sees an empty (or not-due) state and skips.
      let captured = 0;
      let blockedAt = 0; // pendingCents we refused to capture, when the gateway is short
      await appDb().runTransaction(async (t) => {
        // Re-initialised every attempt: Firestore re-runs this callback on contention.
        captured = 0;
        blockedAt = 0;

        const balSnap = await t.get(balRef);
        const pending = balSnap.exists ? (balSnap.data() as any).pendingCents ?? 0 : 0;
        if (pending < config.minPayoutCents) {
          return;
        }
        // The funding check that actually counts. `pending` here is the amount we are
        // about to capture and send — checking the figure read BEFORE the transaction
        // would let a payment that landed in between push the transfer above the
        // balance, and we would capture money Paystack then refuses to move.
        if (funds && funds.availableCents < pending + TRANSFER_FEE_CENTS) {
          blockedAt = pending;
          return; // writes nothing: balance intact, schedule not advanced, no payout doc
        }
        captured = pending;
        t.set(
          balRef,
          { pendingCents: 0, updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
        t.set(
          cfgRef,
          {
            lastSweepAt: Timestamp.fromDate(now),
            nextSweepAt: Timestamp.fromDate(nextSweep),
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true },
        );
        t.set(payoutRef, {
          amountCents: pending,
          netCents: pending,
          feeCents: 0,
          recipientCode: config.momo!.recipientCode,
          network: config.momo!.network,
          phone: config.momo!.phone,
          reference,
          paystackTransferCode: null,
          paystackReference: null,
          status: 'PENDING',
          createdAt: FieldValue.serverTimestamp(),
          settledAt: null,
        });
      });

      if (blockedAt > 0) {
        return {
          status: 'skipped',
          reason: 'gateway_unfunded',
          amountCents: blockedAt,
          gatewayAvailableCents: funds!.availableCents,
          requiredCents: blockedAt + TRANSFER_FEE_CENTS,
          currency: funds!.currency,
        } as const;
      }

      if (captured <= 0) {
        return { status: 'skipped', reason: 'below_min' } as const;
      }

      // Record which order credits composed this capture, for the payout breakdown.
      // Best-effort and off the money path — never blocks the transfer.
      await this._attributeCreditsToPayout(payoutRef.id).catch((e) =>
        console.error('[payout] attribute credits error', e?.message || e),
      );

      // Network call OUTSIDE the transaction. On any failure, restore the
      // captured balance so the next sweep retries it.
      const secretKey = funds?.secretKey ?? (await smsConfigService.getCentralPaystackSecret());
      if (!secretKey) {
        await this._failPayout(payoutRef, balRef, captured, 'Central gateway not configured');
        return { status: 'failed', reason: 'no_central_key' } as const;
      }

      const transfer = await paystackService.initiateTransfer({
        recipientCode: config.momo.recipientCode,
        amountCents: captured,
        reference,
        reason: 'Sheez automatic payout',
        secretKey,
      });

      if (!transfer.success || !transfer.transferCode) {
        await this._failPayout(
          payoutRef,
          balRef,
          captured,
          transfer.errorMessage || 'Transfer request rejected',
        );
        return { status: 'failed', reason: transfer.errorMessage } as const;
      }

      // Spend it from the running figure IMMEDIATELY — before any further await.
      // Paystack has accepted the transfer, so this money is gone whatever happens
      // next; if a later write throws, sweepAllDueTenants catches and moves on, and
      // the next tenant must not be measured against a balance we have already spent.
      // (Paystack answering `status: 'otp'` also lands here, so the money may not have
      // moved yet — the error is then conservative: later tenants may be told the
      // gateway is short, skip, stay due, and go out on the next sweep. Safe direction.)
      if (funds) funds.availableCents -= captured + TRANSFER_FEE_CENTS;

      await payoutRef.update({
        paystackTransferCode: transfer.transferCode,
        paystackReference: transfer.reference ?? reference,
        paystackStatus: transfer.status ?? 'pending',
      });
      // Global index so the (context-less) transfer webhook can find us.
      await appDb().collection('payout_index').doc(transfer.transferCode).set({
        tenantId,
        payoutId: payoutRef.id,
        createdAt: FieldValue.serverTimestamp(),
      });

      return { status: 'swept', amountCents: captured, payoutId: payoutRef.id } as const;
    });
  },

  /** Restore a captured balance and mark the entry FAILED (best-effort). */
  async _failPayout(
    payoutRef: FirebaseFirestore.DocumentReference,
    balRef: FirebaseFirestore.DocumentReference,
    amountCents: number,
    reason: string,
  ): Promise<void> {
    await appDb().runTransaction(async (t) => {
      t.set(
        balRef,
        {
          pendingCents: FieldValue.increment(amountCents),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      t.update(payoutRef, {
        status: 'FAILED',
        failureReason: reason.slice(0, 300),
        settledAt: FieldValue.serverTimestamp(),
      });
    });
    // The money went back to pending; release its credits so the next sweep re-claims
    // them into the retry payout's breakdown. Best-effort.
    await this._unattributeCredits(payoutRef.id).catch((e) =>
      console.error('[payout] unattribute credits error', e?.message || e),
    );
  },

  /**
   * Sweep every tenant whose payout is enabled + due. Called by the scheduler.
   * Iterates the tenants collection (fine at current scale); skips
   * suspended/archived tenants. Never throws — collects per-tenant errors.
   */
  async sweepAllDueTenants(now: Date = new Date()): Promise<{
    processed: number;
    swept: number;
    skipped: number;
    failed: number;
    blocked: number;
    /** PENDING payouts self-healed from Paystack this run (missed-webhook backstop). */
    reconciledSettled: number;
    reconciledFailed: number;
    /** `availableCents` is the OPENING balance; `remainingCents` is what is left after the run. */
    gateway: {
      availableCents: number;
      remainingCents: number;
      currency: string;
      readable: boolean;
    } | null;
    results: Array<{ tenantId: string; status: string; reason?: string; amountCents?: number }>;
  }> {
    const snap = await appDb().collection('tenants').get();
    const results: Array<{ tenantId: string; status: string; reason?: string; amountCents?: number }> = [];
    let swept = 0;
    let skipped = 0;
    let failed = 0;
    let blocked = 0;
    let blockedCents = 0;
    let reconciledSettled = 0;
    let reconciledFailed = 0;

    // ONE balance reading for the whole run — every tenant spends the same central
    // pot, and runSweepForTenant decrements it as it pays each one.
    const resolved = await this.getGatewayFunds();
    if (!resolved.ok && resolved.reason === 'no_central_key') {
      console.error('[payout] no central Paystack secret on file — no tenant can be paid');
    }
    const gateway = resolved.ok ? resolved.funds : undefined;
    // The OPENING balance. `gateway` is mutated as tenants are paid, so reading it
    // after the loop would report the residue and make a run that paid someone look
    // like an account that started empty.
    const openingCents = gateway?.availableCents ?? 0;

    for (const doc of snap.docs) {
      const status = (doc.data() as any).status;
      if (status === 'SUSPENDED' || status === 'ARCHIVED') {
        skipped++;
        results.push({ tenantId: doc.id, status: 'skipped', reason: 'tenant_inactive' });
        continue;
      }
      // Backstop for missed transfer webhooks: settle any PENDING payout against
      // Paystack's own record BEFORE considering a fresh sweep. Best-effort — a
      // Paystack hiccup here must not stop the sweep, and reconcile short-circuits
      // (no key fetch, no Paystack call) when the tenant has no stale pendings.
      // Runs FIRST so a reconcile that restores a failed transfer's money can go
      // back out on the same run, and a reconcile that settles a success does not
      // leave a stale PENDING row sitting next to the new sweep.
      try {
        const rec = await this.reconcilePendingPayouts(
          doc.id,
          gateway?.secretKey ? { secretKey: gateway.secretKey } : {},
        );
        reconciledSettled += rec.settled;
        reconciledFailed += rec.failed;
      } catch (err: any) {
        console.error('[payout] reconcile error for tenant', doc.id, err?.message || err);
      }

      try {
        const r = await this.runSweepForTenant(doc.id, now, { gateway });
        if (r.status === 'swept') swept++;
        else if (r.status === 'failed') failed++;
        // BLOCKED = owed money, due, and we could not send it. Both reasons belong
        // here: `no_central_key` is just as unpayable as an empty balance, and
        // filing it under `skipped` (with `disabled`, `not_due`, `below_min` — all
        // perfectly normal) is what would let a sweep where NOBODY can be paid log
        // at INFO and page no one. That is the exact failure this whole change
        // exists to make loud. Keep them together.
        else if (r.reason === 'gateway_unfunded' || r.reason === 'no_central_key') {
          blocked++;
          blockedCents += r.amountCents ?? 0;
        } else skipped++;
        results.push({ tenantId: doc.id, ...r });
      } catch (err: any) {
        failed++;
        results.push({ tenantId: doc.id, status: 'error', reason: err?.message });
        console.error('[payout] sweep error for tenant', doc.id, err?.message || err);
      }
    }

    // A missed-webhook self-heal is worth a line during triage — it explains a
    // pendingCents/lifetimePaid movement that no fresh transfer in this run caused.
    if (reconciledSettled > 0 || reconciledFailed > 0) {
      console.log(
        `[payout] reconciled stranded transfers via Paystack: ${reconciledSettled} settled to SUCCESS, ` +
          `${reconciledFailed} marked FAILED/REVERSED (money restored for retry). ` +
          'These had left Paystack but their transfer webhook never finalised the ledger.',
      );
    }

    // Shops that are owed money and cannot be paid is an ERROR, not an info line —
    // it is the state a log-based alert should fire on. The old code logged a
    // fully-failing sweep at INFO and paged nobody.
    if (blocked > 0) {
      const cur = gateway?.currency ?? 'GHS';
      console.error(
        `[payout] BLOCKED: the central Paystack gateway (opening balance ${cur} ${(openingCents / 100).toFixed(2)}` +
          `${resolved.ok ? '' : ', UNAVAILABLE'}) ` +
          `cannot fund ${blocked} due payout(s) totalling ${cur} ${(blockedCents / 100).toFixed(2)}. ` +
          'Paystack Ghana auto-settles collections to the bank by default, so the Paystack BALANCE stays empty. ' +
          'Ask support@paystack.com to switch the central business to "Manual payouts", or top the balance up.',
      );
    }

    return {
      processed: snap.size,
      swept,
      skipped,
      failed,
      blocked,
      reconciledSettled,
      reconciledFailed,
      gateway: gateway
        ? {
            availableCents: openingCents,
            remainingCents: gateway.availableCents,
            currency: gateway.currency,
            readable: true,
          }
        : { availableCents: 0, remainingCents: 0, currency: 'GHS', readable: false },
      results,
    };
  },

  /**
   * Apply a terminal Paystack transfer outcome to one payout entry, idempotently.
   * The SINGLE settlement path shared by the webhook (`handleTransferWebhook`) and
   * the reconciliation poller (`reconcilePendingPayouts`), so a payout finalises
   * identically no matter which one reaches it first (or that they both do).
   *
   *   SUCCESS  → mark SUCCESS + credit lifetimePaid, unless already SUCCESS.
   *   FAILED   → mark FAILED  + restore pendingCents for the next sweep, unless
   *              already FAILED/REVERSED.
   *   REVERSED → mark REVERSED + restore pendingCents, unless already FAILED/
   *              REVERSED. A reversal can arrive AFTER a success (Paystack claws a
   *              landed transfer back), so it is allowed to move a SUCCESS entry —
   *              that is why the terminal-status guards are per-outcome rather than
   *              a blanket "already terminal → skip".
   *
   * `changed` reports whether this call actually transitioned the entry (false on
   * the idempotent no-ops), so callers can count real settlements.
   */
  async _applyTransferOutcome(
    tenantId: string,
    payoutId: string,
    outcome: 'SUCCESS' | 'FAILED' | 'REVERSED',
    reason?: string,
  ): Promise<{ handled: boolean; changed: boolean }> {
    return tenantStorage.run({ tenantId, tenantSlug: '' }, async () => {
      const entryRef = payoutsCol().doc(payoutId);
      const balRef = balanceRef();
      let changed = false;
      await appDb().runTransaction(async (t) => {
        changed = false; // re-initialised: Firestore re-runs this callback on contention
        const entrySnap = await t.get(entryRef);
        if (!entrySnap.exists) return;
        const entry = entrySnap.data() as any;

        if (outcome === 'SUCCESS') {
          // Only a PENDING entry becomes SUCCESS. This is idempotent on a duplicate
          // success, and it also refuses to resurrect a terminal entry — a success
          // that somehow arrives after a FAILED/REVERSED must not un-reverse it or
          // double-credit lifetimePaid on money whose balance was already restored.
          if (entry.status !== 'PENDING') return;
          t.update(entryRef, {
            status: 'SUCCESS',
            settledAt: FieldValue.serverTimestamp(),
          });
          t.set(
            balRef,
            {
              lifetimePaidCents: FieldValue.increment(entry.netCents ?? entry.amountCents ?? 0),
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true },
          );
          changed = true;
        } else {
          if (entry.status === 'FAILED' || entry.status === 'REVERSED') return;
          t.update(entryRef, {
            status: outcome,
            failureReason: String(
              reason || (outcome === 'REVERSED' ? 'Transfer reversed' : 'Transfer failed'),
            ).slice(0, 300),
            settledAt: FieldValue.serverTimestamp(),
          });
          // Restore the balance so the next sweep retries this money.
          t.set(
            balRef,
            {
              pendingCents: FieldValue.increment(entry.amountCents ?? 0),
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true },
          );
          changed = true;
        }
      });
      // A restored (failed/reversed) payout releases its credits back to pending so the
      // next sweep re-claims them; a settled one keeps them. Best-effort, off the money path.
      if (changed && outcome !== 'SUCCESS') {
        await this._unattributeCredits(payoutId).catch((e) =>
          console.error('[payout] unattribute credits error', e?.message || e),
        );
      }
      return { handled: true, changed };
    });
  },

  /**
   * Reconcile a Paystack transfer webhook (`transfer.success|failed|reversed`).
   * Resolves the owning tenant/payout via the global `payout_index`, then
   * finalises the ledger entry through the shared settlement path. Idempotent.
   */
  async handleTransferWebhook(event: any): Promise<{ handled: boolean; payoutId?: string }> {
    const type = event?.event as string;
    const transferCode = event?.data?.transfer_code as string | undefined;
    if (!transferCode) return { handled: false };

    const idxSnap = await appDb().collection('payout_index').doc(transferCode).get();
    if (!idxSnap.exists) return { handled: false };
    const { tenantId, payoutId } = idxSnap.data() as { tenantId: string; payoutId: string };
    if (!tenantId || !payoutId) return { handled: false };

    const outcome =
      type === 'transfer.success'
        ? 'SUCCESS'
        : type === 'transfer.reversed'
          ? 'REVERSED'
          : 'FAILED';
    const reason = event?.data?.reason || event?.data?.failures?.[0]?.reason;
    await this._applyTransferOutcome(tenantId, payoutId, outcome, reason);
    return { handled: true, payoutId };
  },

  /**
   * Self-heal payouts stranded at PENDING because their transfer webhook never
   * arrived — the reconciliation backstop to `handleTransferWebhook`. Asks Paystack
   * for each stuck transfer's real status and applies it through the same shared
   * settlement path, so a missed webhook no longer strands a shop's money forever.
   *
   * Runs for ONE tenant and establishes its own context, so the hourly sweep can
   * call it in a loop and the payout routes can call it inline on a page load.
   *
   * Cheap in the common case: it first reads the tenant's PENDING entries (an
   * equality filter, served by the automatic single-field index — no composite
   * index to deploy), and only reaches for the central key + Paystack when at least
   * one entry is older than `graceMs` (so it never races a webhook that is seconds
   * away). Never throws: a Paystack outage just leaves the entries for the next run.
   */
  async reconcilePendingPayouts(
    tenantId: string,
    opts: { secretKey?: string; graceMs?: number; limit?: number } = {},
  ): Promise<{ checked: number; settled: number; failed: number; stillPending: number }> {
    const graceMs = opts.graceMs ?? 120_000;
    const limit = opts.limit ?? 25;
    return tenantStorage.run({ tenantId, tenantSlug: '' }, async () => {
      const snap = await payoutsCol().where('status', '==', 'PENDING').limit(limit).get();
      if (snap.empty) return { checked: 0, settled: 0, failed: 0, stillPending: 0 };

      const cutoff = Date.now() - graceMs;
      const eligible = snap.docs.filter((d) => {
        const created = (d.data() as any).createdAt;
        const ms = created instanceof Timestamp ? created.toMillis() : 0;
        // ms === 0 → a serverTimestamp not yet materialised (row mid-write): skip it.
        return ms > 0 && ms <= cutoff;
      });
      if (eligible.length === 0) {
        return { checked: 0, settled: 0, failed: 0, stillPending: snap.size };
      }

      const secretKey = opts.secretKey ?? (await smsConfigService.getCentralPaystackSecret());
      if (!secretKey) return { checked: 0, settled: 0, failed: 0, stillPending: eligible.length };

      let settled = 0;
      let failed = 0;
      let stillPending = 0;
      for (const d of eligible) {
        const entry = d.data() as any;
        const res = await paystackService.fetchTransferStatus({
          transferCode: entry.paystackTransferCode ?? null,
          reference: entry.reference ?? null,
          secretKey,
        });

        // Never saved a transfer code AND Paystack has no record of our reference →
        // the transfer request never landed (the process died between capturing the
        // balance and calling Paystack). The money was captured but never sent, so
        // restore it and let the next sweep resend. If a code WAS stored, Paystack
        // accepted the transfer and a 404 is treated as "couldn't check": leave it
        // PENDING rather than restore money that may well have moved.
        if (res.notFound && !entry.paystackTransferCode) {
          await this._applyTransferOutcome(
            tenantId,
            d.id,
            'FAILED',
            'Transfer was never received by Paystack',
          );
          failed++;
          continue;
        }
        if (!res.success || !res.status) {
          stillPending++;
          continue;
        }

        const status = res.status.toLowerCase();
        if (status === 'success') {
          const r = await this._applyTransferOutcome(tenantId, d.id, 'SUCCESS');
          if (r.changed) settled++;
        } else if (status === 'failed' || status === 'abandoned') {
          await this._applyTransferOutcome(tenantId, d.id, 'FAILED', `Paystack transfer ${status}`);
          failed++;
        } else if (status === 'reversed') {
          await this._applyTransferOutcome(tenantId, d.id, 'REVERSED', 'Transfer reversed');
          failed++;
        } else {
          // 'pending' | 'otp' | anything unknown → genuinely still in flight; leave it.
          stillPending++;
        }
      }
      return { checked: eligible.length, settled, failed, stillPending };
    });
  },

  /** Recent payout ledger entries for the current tenant (admin history). */
  async listPayouts(limit = 20): Promise<PayoutEntry[]> {
    const snap = await payoutsCol().orderBy('createdAt', 'desc').limit(limit).get();
    return snap.docs.map((d) => {
      const data = d.data() as any;
      return {
        id: d.id,
        amountCents: data.amountCents ?? 0,
        netCents: data.netCents ?? 0,
        feeCents: data.feeCents ?? 0,
        recipientCode: data.recipientCode ?? '',
        network: data.network ?? '',
        phone: data.phone ?? '',
        reference: data.reference ?? '',
        paystackTransferCode: data.paystackTransferCode ?? null,
        paystackReference: data.paystackReference ?? null,
        status: (data.status as PayoutStatus) ?? 'PENDING',
        failureReason: data.failureReason,
        createdAt: data.createdAt instanceof Timestamp ? data.createdAt.toDate() : null,
        settledAt: data.settledAt instanceof Timestamp ? data.settledAt.toDate() : null,
        breakdown: data.breakdown ?? null,
      };
    });
  },

  /**
   * The full transparency view of ONE payout: the orders that composed it and the
   * deduction that produced the net amount the shop received. Both the shop owner and
   * platform staff can open this — it is the "what was this payout, exactly?" answer.
   *
   * The orders come from the credits attributed to this payout (`_attributeCreditsToPayout`).
   * For a failed/reversed payout (credits released back to pending) or a payout that
   * predates itemisation, the live list is empty and the numbers fall back to the stored
   * `breakdown` summary; `itemized` says which case you are in.
   */
  async getPayoutBreakdown(payoutId: string): Promise<PayoutBreakdown | null> {
    const doc = await payoutsCol().doc(payoutId).get();
    if (!doc.exists) return null;
    const data = doc.data() as any;
    const payout: PayoutEntry = {
      id: doc.id,
      amountCents: data.amountCents ?? 0,
      netCents: data.netCents ?? 0,
      feeCents: data.feeCents ?? 0,
      recipientCode: data.recipientCode ?? '',
      network: data.network ?? '',
      phone: data.phone ?? '',
      reference: data.reference ?? '',
      paystackTransferCode: data.paystackTransferCode ?? null,
      paystackReference: data.paystackReference ?? null,
      status: (data.status as PayoutStatus) ?? 'PENDING',
      failureReason: data.failureReason,
      createdAt: data.createdAt instanceof Timestamp ? data.createdAt.toDate() : null,
      settledAt: data.settledAt instanceof Timestamp ? data.settledAt.toDate() : null,
      breakdown: data.breakdown ?? null,
    };

    const snap = await creditsCol().where('payoutId', '==', payoutId).get();
    const credits = snap.docs
      .map((d) => d.data() as any)
      .sort((a, b) => {
        const am = a.createdAt instanceof Timestamp ? a.createdAt.toMillis() : 0;
        const bm = b.createdAt instanceof Timestamp ? b.createdAt.toMillis() : 0;
        return am - bm;
      });

    const orders: PayoutBreakdownOrder[] = [];
    let grossCents = 0;
    let netCents = 0;
    let processingFeeCents = 0;
    for (const c of credits) {
      grossCents += c.grossCents ?? 0;
      netCents += c.netCents ?? 0;
      processingFeeCents += c.processingFeeCents ?? 0;
      const paidAt = c.createdAt instanceof Timestamp ? c.createdAt.toDate() : null;
      const list =
        Array.isArray(c.orders) && c.orders.length
          ? c.orders
          : [{ orderId: null, orderNumber: null, goodsCents: c.grossCents ?? null }];
      for (const o of list) {
        orders.push({
          orderId: o.orderId ?? null,
          orderNumber: o.orderNumber ?? null,
          goodsCents: typeof o.goodsCents === 'number' ? o.goodsCents : null,
          reference: c.reference ?? '',
          paidAt,
        });
      }
    }

    const itemized = credits.length > 0;
    const stored = data.breakdown ?? null;
    const gross = itemized ? grossCents : stored?.grossCents ?? payout.amountCents;
    const platformFee = itemized ? grossCents - netCents : stored?.platformFeeCents ?? 0;
    const net = itemized ? netCents : stored?.netCents ?? payout.amountCents;
    const processingFee = itemized ? processingFeeCents : stored?.processingFeeCents ?? 0;
    return {
      payout,
      grossCents: gross,
      platformFeeCents: platformFee,
      processingFeeCents: processingFee,
      // What the customer paid: goods + the on-top processing fee.
      chargedCents: gross + processingFee,
      netCents: net,
      itemized,
      orders,
    };
  },

  /**
   * The orders that make up the CURRENT pending balance — the "what's in my wallet
   * right now" view, before any of it has been swept. These are the credits not yet
   * attributed to a payout (`payoutId == null`); their net sums to the pending
   * balance. Same receipt shape as a settled payout's breakdown, minus the payout
   * entry (there is no payout yet).
   */
  async getPendingBreakdown(): Promise<{
    grossCents: number;
    platformFeeCents: number;
    processingFeeCents: number;
    chargedCents: number;
    netCents: number;
    orders: PayoutBreakdownOrder[];
  }> {
    const snap = await creditsCol().where('payoutId', '==', null).get();
    const credits = snap.docs
      .map((d) => d.data() as any)
      .sort((a, b) => {
        const am = a.createdAt instanceof Timestamp ? a.createdAt.toMillis() : 0;
        const bm = b.createdAt instanceof Timestamp ? b.createdAt.toMillis() : 0;
        return am - bm;
      });

    const orders: PayoutBreakdownOrder[] = [];
    let grossCents = 0;
    let netCents = 0;
    let processingFeeCents = 0;
    for (const c of credits) {
      grossCents += c.grossCents ?? 0;
      netCents += c.netCents ?? 0;
      processingFeeCents += c.processingFeeCents ?? 0;
      const paidAt = c.createdAt instanceof Timestamp ? c.createdAt.toDate() : null;
      const list =
        Array.isArray(c.orders) && c.orders.length
          ? c.orders
          : [{ orderId: null, orderNumber: null, goodsCents: c.grossCents ?? null }];
      for (const o of list) {
        orders.push({
          orderId: o.orderId ?? null,
          orderNumber: o.orderNumber ?? null,
          goodsCents: typeof o.goodsCents === 'number' ? o.goodsCents : null,
          reference: c.reference ?? '',
          paidAt,
        });
      }
    }
    return {
      grossCents,
      platformFeeCents: grossCents - netCents,
      processingFeeCents,
      chargedCents: grossCents + processingFeeCents,
      netCents,
      orders,
    };
  },
};
