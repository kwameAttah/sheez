import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { fromCents } from '../lib/money.js';
import { DEFAULT_BRANCH_ID } from '../lib/tenant-context.js';
import { deriveBillingState, type TenantBillingFields } from '../lib/billing-state.js';
import { isPlatformTenantData } from '../lib/platform-tenant.js';
import { monthsOf, type PaymentDoc } from './subscription.service.js';

/**
 * Console → Subscription → Reports: the numbers a platform operator asks for —
 * MRR, ARR, what is at risk, what was actually collected and when, and which
 * stores it came from.
 *
 * Two kinds of number live here and they answer different questions:
 *
 *  - CONTRACTED (MRR / ARR / pipeline / at-risk) comes from each store's
 *    billing LINE — the monthly price platform staff configured on the
 *    Subscription editor — and the state of that line right now, derived by
 *    the same `deriveBillingState` the enforcement guard uses. A store bills
 *    one line (CENTRAL) or one per branch (PER_BRANCH). Nothing here reads
 *    a payment: MRR is what the book of business is WORTH per month, whether
 *    or not this month's money has arrived yet.
 *
 *  - REALIZED (collected / recognized / by store / by method) comes from
 *    `billing_payments` rows with status SUCCESS, test-mode rows excluded.
 *    "Collected" is cash by the month it was paid. "Recognized" spreads each
 *    payment evenly across the months its term covers (a 6-month renewal paid
 *    in March is 1/6 in each of March..August) — the deferred-revenue view,
 *    so a big annual payment does not make one month look like a windfall and
 *    the next five look dead.
 *
 * Definitions (keep the UI's wording matching these):
 *  - MRR: Σ monthly price over SUBSCRIPTION lines that are configured and not
 *    blocked — i.e. current, in the warning window, or in grace. A line that
 *    has passed grace is blocked: its price is "lost" MRR until it pays.
 *  - MRR at risk: the part of MRR that is past expiry (in grace).
 *  - Lost MRR: blocked SUBSCRIPTION lines' price. Not in MRR.
 *  - Trial pipeline: TRIAL lines with a price configured — what MRR grows by
 *    if every trial converts.
 *  - Due in 30 days: MRR (×term) whose expiry falls within the next 30 days.
 *  - ARPA: MRR ÷ number of stores contributing to MRR.
 *
 * Every figure is computed on read from small collections (one doc per store,
 * one per renewal) — no rollup, no index.
 */

const DAY = 86_400_000;

interface TenantSlice {
  name?: string;
  slug?: string;
  status?: string;
  createdAt?: Timestamp;
  billing?: TenantBillingFields & { updatedAt?: unknown };
}

interface Line {
  tenantId: string;
  branchId: string;
  mode: 'TRIAL' | 'SUBSCRIPTION' | null;
  monthlyPriceCents: number;
  minMonths: number;
  expiresAtMs: number | null;
  state: ReturnType<typeof deriveBillingState>;
}

/** "2026-09" for a UTC instant. */
function monthKey(ms: number): string {
  const d = new Date(ms);
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
}

/** The N month keys ending with the current month, oldest first. */
function monthWindow(nowMs: number, months: number): string[] {
  const d = new Date(nowMs);
  const out: string[] = [];
  for (let i = months - 1; i >= 0; i--) {
    const y = d.getUTCFullYear();
    const m = d.getUTCMonth() - i;
    out.push(monthKey(Date.UTC(y, m, 1)));
  }
  return out;
}

function addMonthsKey(key: string, n: number): string {
  const [y, m] = key.split('-').map(Number);
  return monthKey(Date.UTC(y, m - 1 + n, 1));
}

const round2 = (n: number) => Math.round(n * 100) / 100;

/**
 * One revenue stream's cash, bucketed the same five ways every stream is
 * reported (lifetime / window / YTD / this month / last 30 days) plus a
 * per-month series over the window. Every stream feeds one of these so the
 * totals card is a plain sum of like with like.
 */
class Bucket {
  lifetimeCents = 0;
  windowCents = 0;
  ytdCents = 0;
  thisMonthCents = 0;
  last30Cents = 0;
  count = 0;
  readonly monthly = new Map<string, number>();

  constructor(
    private readonly bounds: { nowMs: number; firstWindowMs: number; yearStartMs: number; thisMonth: string; windowSet: Set<string> },
  ) {
    for (const k of bounds.windowSet) this.monthly.set(k, 0);
  }

  add(ms: number, cents: number) {
    if (!cents) return;
    const b = this.bounds;
    this.lifetimeCents += cents;
    this.count++;
    if (ms >= b.yearStartMs) this.ytdCents += cents;
    if (ms >= b.nowMs - 30 * DAY) this.last30Cents += cents;
    const key = monthKey(ms);
    if (key === b.thisMonth) this.thisMonthCents += cents;
    if (b.windowSet.has(key)) {
      this.windowCents += cents;
      this.monthly.set(key, (this.monthly.get(key) ?? 0) + cents);
    }
  }

  merge(other: Bucket) {
    this.lifetimeCents += other.lifetimeCents;
    this.windowCents += other.windowCents;
    this.ytdCents += other.ytdCents;
    this.thisMonthCents += other.thisMonthCents;
    this.last30Cents += other.last30Cents;
    this.count += other.count;
    for (const [k, v] of other.monthly) this.monthly.set(k, (this.monthly.get(k) ?? 0) + v);
  }

  toJSON() {
    return {
      lifetime: fromCents(this.lifetimeCents),
      inWindow: fromCents(this.windowCents),
      ytd: fromCents(this.ytdCents),
      thisMonth: fromCents(this.thisMonthCents),
      last30Days: fromCents(this.last30Cents),
      count: this.count,
    };
  }
}

/** A tenant's non-subscription revenue, read from its own ledgers. */
interface TenantStreams {
  /** Platform's cut of online orders (payout_credits: gross − net). */
  platformFee: Bucket;
  /** Online processing fee the customer paid on top, collected CENTRALLY (delivery_orders). */
  processingFee: Bucket;
  /** Goods value of the orders the platform fee was taken from. */
  orderGross: Bucket;
  /** Wallet top-ups actually collected (Paystack SUCCESS or staff-recorded, not test). */
  walletTopUps: Bucket;
  /** Wallet spend on messages/email/AI (debits net of refunds). */
  walletUsage: Bucket;
  /** Prepaid and unspent right now — money held, not yet earned. */
  walletBalanceCents: number;
}

const ms = (ts: { toMillis(): number } | null | undefined): number => (ts ? ts.toMillis() : 0);

async function readTenantStreams(
  tenantRef: FirebaseFirestore.DocumentReference,
  bounds: ConstructorParameters<typeof Bucket>[0],
): Promise<TenantStreams> {
  const out: TenantStreams = {
    platformFee: new Bucket(bounds),
    processingFee: new Bucket(bounds),
    orderGross: new Bucket(bounds),
    walletTopUps: new Bucket(bounds),
    walletUsage: new Bucket(bounds),
    walletBalanceCents: 0,
  };
  const [credits, feeOrders, walletTxns, wallets] = await Promise.all([
    tenantRef.collection('payout_credits').get(),
    // Single-field equality — Firestore's automatic index, no deploy. OWN-mode
    // fees land in the store's own Paystack account and are NOT our revenue.
    tenantRef.collection('delivery_orders').where('processingFeeMode', '==', 'CENTRAL').get(),
    tenantRef.collection('sms_wallet_transactions').get(),
    tenantRef.collection('sms_wallet').get(),
  ]);

  for (const d of credits.docs) {
    const c = d.data() as { grossCents?: number; netCents?: number; createdAt?: Timestamp };
    const at = ms(c.createdAt);
    if (!at) continue;
    const gross = c.grossCents ?? 0;
    out.orderGross.add(at, gross);
    out.platformFee.add(at, Math.max(0, gross - (c.netCents ?? gross)));
  }
  for (const d of feeOrders.docs) {
    const o = d.data() as { processingFeeCents?: number; paymentStatus?: string; createdAt?: Timestamp };
    if (o.paymentStatus !== 'COMPLETED') continue; // never charged
    const at = ms(o.createdAt);
    if (!at) continue;
    out.processingFee.add(at, o.processingFeeCents ?? 0);
  }
  for (const d of walletTxns.docs) {
    const t = d.data() as {
      type?: string; amountCents?: number; source?: string | null;
      paystackStatus?: string | null; isTest?: boolean; createdAt?: Timestamp;
    };
    const at = ms(t.createdAt);
    if (!at) continue;
    if (t.type === 'TOP_UP') {
      const collected = t.source === 'MANUAL' || t.paystackStatus === 'SUCCESS';
      if (collected && t.isTest !== true) out.walletTopUps.add(at, t.amountCents ?? 0);
    } else if (t.type === 'DEBIT') {
      out.walletUsage.add(at, t.amountCents ?? 0);
    } else if (t.type === 'REFUND') {
      out.walletUsage.add(at, -(t.amountCents ?? 0));
    }
  }
  for (const d of wallets.docs) {
    out.walletBalanceCents += (d.data() as { balanceCents?: number }).balanceCents ?? 0;
  }
  return out;
}

export const subscriptionReportsService = {
  async build(opts: { months?: number; nowMs?: number } = {}) {
    const nowMs = opts.nowMs ?? Date.now();
    const months = Math.min(Math.max(Math.floor(opts.months ?? 12), 3), 36);
    const db = appDb();

    const [tenantsSnap, paymentsSnap] = await Promise.all([
      db.collection('tenants').get(),
      db.collection('billing_payments').get(),
    ]);
    const storeDocs = tenantsSnap.docs.filter((d) => !isPlatformTenantData(d.data()));

    // ── Contracted: one line per store (or per branch) ─────────────────────
    const branchingDocs = await Promise.all(
      storeDocs.map((d) => d.ref.collection('settings').doc('branching').get()),
    );
    const lines: Line[] = [];
    const storeById = new Map<string, { name: string; slug: string | null; status: string | null; createdAtMs: number | null }>();
    storeDocs.forEach((d, i) => {
      const t = d.data() as TenantSlice;
      storeById.set(d.id, {
        name: t.name ?? d.id,
        slug: t.slug ?? null,
        status: t.status ?? null,
        createdAtMs: t.createdAt?.toMillis?.() ?? null,
      });
      const perBranch =
        branchingDocs[i].exists &&
        (branchingDocs[i].data() as { billingMode?: string }).billingMode === 'PER_BRANCH';
      const entries: Array<[string, TenantBillingFields | null | undefined]> = perBranch
        ? Object.entries(t.billing?.branches ?? {})
        : [[DEFAULT_BRANCH_ID, t.billing]];
      for (const [branchId, b] of entries) {
        const state = deriveBillingState(b, nowMs);
        lines.push({
          tenantId: d.id,
          branchId,
          mode: b?.mode ?? null,
          monthlyPriceCents: typeof b?.monthlyPriceCents === 'number' && b.monthlyPriceCents > 0 ? b.monthlyPriceCents : 0,
          minMonths: typeof b?.minMonths === 'number' && b.minMonths >= 1 ? Math.floor(b.minMonths) : 1,
          expiresAtMs: b?.expiresAt ? b.expiresAt.toMillis() : null,
          state,
        });
      }
    });

    let mrrCents = 0;
    let mrrAtRiskCents = 0;
    let lostMrrCents = 0;
    let trialPipelineCents = 0;
    let dueIn30Cents = 0;
    let dueIn30Lines = 0;
    const dueIn30Stores = new Set<string>();
    const mrrStores = new Set<string>();
    const counts = { subscribed: 0, trial: 0, inGrace: 0, blocked: 0, unconfigured: 0, unpriced: 0 };
    for (const l of lines) {
      if (!l.state.configured) {
        counts.unconfigured++;
        continue;
      }
      if (l.monthlyPriceCents === 0) counts.unpriced++;
      if (l.mode === 'TRIAL') {
        counts.trial++;
        if (!l.state.blocked) trialPipelineCents += l.monthlyPriceCents;
        continue;
      }
      counts.subscribed++;
      if (l.state.blocked) {
        counts.blocked++;
        lostMrrCents += l.monthlyPriceCents;
        continue;
      }
      mrrCents += l.monthlyPriceCents;
      if (l.monthlyPriceCents > 0) mrrStores.add(l.tenantId);
      if (l.state.inGrace) {
        counts.inGrace++;
        mrrAtRiskCents += l.monthlyPriceCents;
      }
      if (l.expiresAtMs != null && l.expiresAtMs <= nowMs + 30 * DAY) {
        dueIn30Cents += l.monthlyPriceCents * l.minMonths;
        dueIn30Lines++;
        dueIn30Stores.add(l.tenantId);
      }
    }

    // ── Realized: successful, real payments ────────────────────────────────
    const paid = paymentsSnap.docs
      .map((d) => ({ id: d.id, p: d.data() as PaymentDoc }))
      .filter(({ p }) => p.status === 'SUCCESS' && p.isTest !== true && (p.paidAt || p.createdAt));

    const window = monthWindow(nowMs, months);
    const windowSet = new Set(window);
    const firstWindowMs = Date.UTC(Number(window[0].slice(0, 4)), Number(window[0].slice(5, 7)) - 1, 1);
    const thisMonth = monthKey(nowMs);
    const yearStartMs = Date.UTC(new Date(nowMs).getUTCFullYear(), 0, 1);
    const bounds = { nowMs, firstWindowMs, yearStartMs, thisMonth, windowSet };

    // ── The other streams: order fees and wallet top-ups, per store ────────
    const streamsByStore = new Map<string, TenantStreams>();
    await Promise.all(
      storeDocs.map(async (d) => streamsByStore.set(d.id, await readTenantStreams(d.ref, bounds))),
    );
    const platformFee = new Bucket(bounds);
    const processingFee = new Bucket(bounds);
    const orderGross = new Bucket(bounds);
    const walletTopUps = new Bucket(bounds);
    const walletUsage = new Bucket(bounds);
    let walletBalanceCents = 0;
    let storesWithOrderFees = 0;
    let storesWithTopUps = 0;
    for (const s of streamsByStore.values()) {
      platformFee.merge(s.platformFee);
      processingFee.merge(s.processingFee);
      orderGross.merge(s.orderGross);
      walletTopUps.merge(s.walletTopUps);
      walletUsage.merge(s.walletUsage);
      walletBalanceCents += s.walletBalanceCents;
      if (s.platformFee.lifetimeCents + s.processingFee.lifetimeCents > 0) storesWithOrderFees++;
      if (s.walletTopUps.lifetimeCents > 0) storesWithTopUps++;
    }
    const subscriptionsBucket = new Bucket(bounds);

    const byMonth = new Map<string, { collectedCents: number; recognizedCents: number; payments: number; paystackCents: number; manualCents: number }>();
    for (const k of window) byMonth.set(k, { collectedCents: 0, recognizedCents: 0, payments: 0, paystackCents: 0, manualCents: 0 });

    const byStore = new Map<string, { paidCents: number; payments: number; lastPaidMs: number | null; windowCents: number }>();
    const byMethod = new Map<string, { amountCents: number; payments: number }>();
    const bySource = { PAYSTACK: { amountCents: 0, payments: 0 }, MANUAL: { amountCents: 0, payments: 0 } };
    let lifetimeCents = 0;
    let windowCents = 0;
    let ytdCents = 0;
    let thisMonthCents = 0;
    let last30Cents = 0;
    let termMonthsTotal = 0;

    for (const { p } of paid) {
      const paidMs = (p.paidAt ?? p.createdAt).toMillis();
      const cents = p.amountCents ?? 0;
      const term = monthsOf(p);
      subscriptionsBucket.add(paidMs, cents);
      lifetimeCents += cents;
      termMonthsTotal += term;
      if (paidMs >= yearStartMs) ytdCents += cents;
      if (paidMs >= nowMs - 30 * DAY) last30Cents += cents;
      const key = monthKey(paidMs);
      if (key === thisMonth) thisMonthCents += cents;

      const provider = p.provider === 'MANUAL' ? 'MANUAL' : 'PAYSTACK';
      bySource[provider].amountCents += cents;
      bySource[provider].payments++;
      const method = (p.channel ?? p.gateway?.channel ?? (provider === 'MANUAL' ? 'OTHER' : 'unknown')).toString().toLowerCase();
      const m = byMethod.get(method) ?? { amountCents: 0, payments: 0 };
      m.amountCents += cents;
      m.payments++;
      byMethod.set(method, m);

      const s = byStore.get(p.tenantId) ?? { paidCents: 0, payments: 0, lastPaidMs: null, windowCents: 0 };
      s.paidCents += cents;
      s.payments++;
      s.lastPaidMs = Math.max(s.lastPaidMs ?? 0, paidMs);
      if (paidMs >= firstWindowMs) s.windowCents += cents;
      byStore.set(p.tenantId, s);

      if (windowSet.has(key)) {
        windowCents += cents;
        const row = byMonth.get(key)!;
        row.collectedCents += cents;
        row.payments++;
        if (provider === 'MANUAL') row.manualCents += cents;
        else row.paystackCents += cents;
      }

      // Recognize evenly across the covered months, from the month the term
      // starts (periodStart when applied, else the paid month).
      const startKey = monthKey((p.periodStart ?? p.paidAt ?? p.createdAt).toMillis());
      const share = cents / term;
      for (let i = 0; i < term; i++) {
        const k = addMonthsKey(startKey, i);
        const row = byMonth.get(k);
        if (row) row.recognizedCents += share;
      }
    }

    const stores = [...storeById.entries()]
      .map(([id, s]) => {
        const own = lines.filter((l) => l.tenantId === id);
        // A store's headline state is its worst line.
        const worst = own.reduce<Line | null>((acc, l) => {
          if (!acc) return l;
          const rank = (x: Line) => (!x.state.configured ? 0 : x.state.blocked ? 4 : x.state.inGrace ? 3 : x.state.warningActive ? 2 : 1);
          return rank(l) > rank(acc) ? l : acc;
        }, null);
        const mrr = own
          .filter((l) => l.state.configured && l.mode === 'SUBSCRIPTION' && !l.state.blocked)
          .reduce((sum, l) => sum + l.monthlyPriceCents, 0);
        const pay = byStore.get(id);
        const st = streamsByStore.get(id);
        const orderFeesWindow = (st?.platformFee.windowCents ?? 0) + (st?.processingFee.windowCents ?? 0);
        const orderFeesLifetime = (st?.platformFee.lifetimeCents ?? 0) + (st?.processingFee.lifetimeCents ?? 0);
        const soonest = own
          .map((l) => l.expiresAtMs)
          .filter((x): x is number => x != null)
          .sort((a, b) => a - b)[0];
        return {
          tenantId: id,
          name: s.name,
          slug: s.slug,
          status: s.status,
          createdAt: s.createdAtMs ? new Date(s.createdAtMs).toISOString() : null,
          lines: own.length,
          mode: worst?.mode ?? null,
          state: !worst || !worst.state.configured
            ? 'Unconfigured'
            : worst.state.blocked
              ? 'Blocked'
              : worst.state.inGrace
                ? 'In grace'
                : worst.state.warningActive
                  ? 'Renewal due'
                  : 'Active',
          daysLeft: worst?.state.daysLeft ?? null,
          expiresAt: soonest != null ? new Date(soonest).toISOString() : null,
          mrr: fromCents(mrr),
          monthlyPrice: fromCents(own.reduce((sum, l) => sum + l.monthlyPriceCents, 0)),
          lifetimePaid: fromCents(pay?.paidCents ?? 0),
          paidInWindow: fromCents(pay?.windowCents ?? 0),
          payments: pay?.payments ?? 0,
          lastPaidAt: pay?.lastPaidMs ? new Date(pay.lastPaidMs).toISOString() : null,
          // The other streams, in the window and lifetime.
          orderFeesInWindow: fromCents(orderFeesWindow),
          orderFeesLifetime: fromCents(orderFeesLifetime),
          walletTopUpsInWindow: fromCents(st?.walletTopUps.windowCents ?? 0),
          walletTopUpsLifetime: fromCents(st?.walletTopUps.lifetimeCents ?? 0),
          walletBalance: fromCents(st?.walletBalanceCents ?? 0),
          revenueInWindow: fromCents((pay?.windowCents ?? 0) + orderFeesWindow + (st?.walletTopUps.windowCents ?? 0)),
          revenueLifetime: fromCents((pay?.paidCents ?? 0) + orderFeesLifetime + (st?.walletTopUps.lifetimeCents ?? 0)),
        };
      })
      .sort((a, b) => b.mrr - a.mrr || b.revenueLifetime - a.revenueLifetime || a.name.localeCompare(b.name));

    const total = new Bucket(bounds);
    total.merge(subscriptionsBucket);
    total.merge(platformFee);
    total.merge(processingFee);
    total.merge(walletTopUps);

    return {
      generatedAt: new Date(nowMs).toISOString(),
      months,
      contracted: {
        mrr: fromCents(mrrCents),
        arr: fromCents(mrrCents * 12),
        mrrAtRisk: fromCents(mrrAtRiskCents),
        lostMrr: fromCents(lostMrrCents),
        trialPipeline: fromCents(trialPipelineCents),
        dueIn30Days: fromCents(dueIn30Cents),
        dueIn30DaysStores: dueIn30Stores.size,
        dueIn30DaysLines: dueIn30Lines,
        payingStores: mrrStores.size,
        arpa: mrrStores.size ? round2(fromCents(mrrCents) / mrrStores.size) : 0,
        storeCount: storeDocs.length,
        lineCount: lines.length,
        counts,
      },
      realized: {
        lifetime: fromCents(lifetimeCents),
        inWindow: fromCents(windowCents),
        ytd: fromCents(ytdCents),
        thisMonth: fromCents(thisMonthCents),
        last30Days: fromCents(last30Cents),
        paymentCount: paid.length,
        averagePayment: paid.length ? round2(fromCents(lifetimeCents) / paid.length) : 0,
        averageTermMonths: paid.length ? round2(termMonthsTotal / paid.length) : 0,
        bySource: {
          paystack: { amount: fromCents(bySource.PAYSTACK.amountCents), payments: bySource.PAYSTACK.payments },
          manual: { amount: fromCents(bySource.MANUAL.amountCents), payments: bySource.MANUAL.payments },
        },
        byMethod: [...byMethod.entries()]
          .map(([method, v]) => ({ method, amount: fromCents(v.amountCents), payments: v.payments }))
          .sort((a, b) => b.amount - a.amount),
      },
      /**
       * Every stream of platform revenue, bucketed alike so the total is a plain
       * sum. `total` = subscriptions + order platform fee + order processing fee
       * + wallet top-ups. Wallet USAGE is not revenue (the top-up already was);
       * it is shown so staff can see how fast prepaid money is being consumed,
       * and `walletBalance` is the prepaid-but-unspent liability.
       */
      streams: {
        subscriptions: subscriptionsBucket.toJSON(),
        orderFees: {
          platformFee: platformFee.toJSON(),
          processingFee: processingFee.toJSON(),
          total: {
            lifetime: fromCents(platformFee.lifetimeCents + processingFee.lifetimeCents),
            inWindow: fromCents(platformFee.windowCents + processingFee.windowCents),
            ytd: fromCents(platformFee.ytdCents + processingFee.ytdCents),
            thisMonth: fromCents(platformFee.thisMonthCents + processingFee.thisMonthCents),
            last30Days: fromCents(platformFee.last30Cents + processingFee.last30Cents),
          },
          /** Goods value the platform fee was taken from (what stores sold online through us). */
          orderGross: orderGross.toJSON(),
          storesWithFees: storesWithOrderFees,
        },
        wallets: {
          topUps: walletTopUps.toJSON(),
          usage: walletUsage.toJSON(),
          balance: fromCents(walletBalanceCents),
          storesWithTopUps,
        },
        total: total.toJSON(),
      },
      monthly: window.map((month) => {
        const r = byMonth.get(month)!;
        const pf = platformFee.monthly.get(month) ?? 0;
        const prf = processingFee.monthly.get(month) ?? 0;
        const wt = walletTopUps.monthly.get(month) ?? 0;
        return {
          month,
          collected: fromCents(r.collectedCents),
          recognized: round2(fromCents(Math.round(r.recognizedCents))),
          payments: r.payments,
          paystack: fromCents(r.paystackCents),
          manual: fromCents(r.manualCents),
          // The other streams, and the all-in total for the month.
          subscriptions: fromCents(r.collectedCents),
          orderPlatformFee: fromCents(pf),
          orderProcessingFee: fromCents(prf),
          orderFees: fromCents(pf + prf),
          walletTopUps: fromCents(wt),
          walletUsage: fromCents(walletUsage.monthly.get(month) ?? 0),
          total: fromCents(r.collectedCents + pf + prf + wt),
        };
      }),
      stores,
    };
  },
};
