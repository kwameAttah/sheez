import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { toCents, fromCents } from '../lib/money.js';
import { DEFAULT_BRANCH_ID } from '../lib/tenant-context.js';
import {
  deriveBillingState,
  renewalTermMonths,
  resolveBillingFields,
  type TenantBillingFields,
} from '../lib/billing-state.js';
import { isPlatformTenantData } from '../lib/platform-tenant.js';
import { AppError } from '../middleware/errorHandler.js';
import { paystackService } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';
import { subscriptionReceiptService, receiptNumberFrom } from './subscription-receipt.service.js';
import { uploadPublicObject, deleteObject } from './media.service.js';
import {
  tenantSubscriptionService,
  gatewaySnapshot,
  monthsOf,
  termLabel,
  type PaymentDoc,
  type PaymentEvidence,
} from './subscription.service.js';

/**
 * Console → Subscription → Payments: the PLATFORM-WIDE ledger of subscription
 * money — every `billing_payments` doc across every store, joined to the store
 * and to the subscription it extended, with proof-of-payment files and a staff
 * note on each row.
 *
 * Two kinds of row live here and they must stay distinguishable:
 *  - PAYSTACK: a checkout on the central gateway (the tenant's own Subscription
 *    page, or the public /renew link). Created PENDING by `initRenewal`,
 *    flipped by `verifyRenewal`. We never write these by hand.
 *  - MANUAL: an offline payment (momo sent direct, a bank transfer, cash) that
 *    platform staff RECORD from the console. It goes through the very same
 *    `applyRenewal` as a Paystack payment, so a recorded payment extends the
 *    store's period exactly as a card payment would — one code path for "the
 *    store paid", whichever way the money moved.
 *
 * Platform-wide by design: like the grace reminders, these calls take an
 * explicit tenantId rather than following the acting store, because the whole
 * point is seeing every store's payments in one place.
 */

export const MAX_PAYMENT_EVIDENCE = 8;
export const MANUAL_CHANNELS = ['MOBILE_MONEY', 'BANK_TRANSFER', 'CASH', 'CHEQUE', 'OTHER'] as const;
export type ManualChannel = (typeof MANUAL_CHANNELS)[number];

export interface ListPaymentsParams {
  tenantId?: string;
  status?: 'PENDING' | 'SUCCESS' | 'FAILED';
  provider?: 'PAYSTACK' | 'MANUAL';
  /** Inclusive YYYY-MM-DD bounds on the paid date (falls back to createdAt). */
  from?: string;
  to?: string;
  /** Matches store name/slug, reference, payer email/name, description, note. */
  search?: string;
  includeTest?: boolean;
  limit?: number;
}

export interface RecordManualPaymentInput {
  tenantId: string;
  /** Required when the store bills PER_BRANCH; ignored otherwise. */
  branchId?: string;
  amount: number; // GHS
  termMonths: number;
  channel: ManualChannel;
  /** When the money actually arrived (YYYY-MM-DD or ISO). Defaults to now. */
  paidAt?: string;
  /** The payer's own reference — momo transaction id, bank narration. */
  reference?: string;
  payerName?: string;
  payerEmail?: string;
  note?: string;
  /** Email the PDF receipt to payerEmail (needs the platform sender configured). */
  sendReceipt?: boolean;
}

interface Actor {
  id: string;
  email: string | null;
}

interface TenantSlice {
  name?: string;
  slug?: string;
  status?: string;
  isPlatform?: boolean;
  billing?: TenantBillingFields;
}

interface SubscriptionSlice {
  tenantId: string;
  branchId?: string;
  planId?: string | null;
  billingCycle?: 'MONTHLY' | 'ANNUAL';
  status?: string;
  currentPeriodStart?: Timestamp | null;
  currentPeriodEnd?: Timestamp | null;
}

function db() {
  return appDb();
}
function payments() {
  return db().collection('billing_payments');
}
function tenants() {
  return db().collection('tenants');
}
function subscriptions() {
  return db().collection('platform_subscriptions');
}
function plans() {
  return db().collection('platform_plans');
}

const iso = (ts: Timestamp | null | undefined): string | null => (ts ? ts.toDate().toISOString() : null);
const ms = (ts: Timestamp | null | undefined): number => (ts ? ts.toMillis() : 0);

/** YYYY-MM-DD → start (00:00:00.000Z) or end (23:59:59.999Z) of that UTC day. */
function dayBound(day: string, end: boolean): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(day);
  if (!m) return null;
  const t = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), end ? 23 : 0, end ? 59 : 0, end ? 59 : 0, end ? 999 : 0);
  return Number.isFinite(t) ? t : null;
}

function sanitizeName(name: string): string {
  return name.replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 120) || 'file';
}

// ─── Hydration ───────────────────────────────────────────────────────────────

interface RawRow {
  id: string;
  data: PaymentDoc;
}

/**
 * Join a set of payment docs to their stores, branches, subscriptions and
 * plans in as few reads as possible (unique ids only), then shape each row for
 * the console. The subscription block is what "connects the payment to the
 * subscription": the line it extended, where that line stands today, and the
 * billing state the store is in right now.
 */
async function hydrate(rows: RawRow[]) {
  const tenantIds = [...new Set(rows.map((r) => r.data.tenantId).filter(Boolean))];
  const subIds = [...new Set(rows.map((r) => r.data.subscriptionId).filter((s): s is string => !!s))];

  const [tenantDocs, subDocs] = await Promise.all([
    Promise.all(tenantIds.map((id) => tenants().doc(id).get())),
    Promise.all(subIds.map((id) => subscriptions().doc(id).get())),
  ]);
  const tenantMap = new Map<string, TenantSlice>();
  for (const d of tenantDocs) if (d.exists) tenantMap.set(d.id, d.data() as TenantSlice);
  const subMap = new Map<string, SubscriptionSlice>();
  for (const d of subDocs) if (d.exists) subMap.set(d.id, d.data() as SubscriptionSlice);

  const planIds = [...new Set([...subMap.values()].map((s) => s.planId).filter((p): p is string => !!p))];
  const planDocs = await Promise.all(planIds.map((id) => plans().doc(id).get()));
  const planMap = new Map<string, string>();
  for (const d of planDocs) if (d.exists) planMap.set(d.id, (d.data() as { name?: string }).name ?? d.id);

  // Branch names only for per-branch payments (a CENTRAL payment is the whole store).
  const branchKeys = [
    ...new Set(
      rows
        .filter((r) => r.data.billingMode === 'PER_BRANCH' && r.data.branchId && r.data.branchId !== DEFAULT_BRANCH_ID)
        .map((r) => `${r.data.tenantId}/${r.data.branchId}`),
    ),
  ];
  const branchDocs = await Promise.all(
    branchKeys.map((k) => {
      const [t, b] = k.split('/');
      return tenants().doc(t).collection('branches').doc(b).get();
    }),
  );
  const branchMap = new Map<string, string>();
  branchKeys.forEach((k, i) => {
    const d = branchDocs[i];
    if (d.exists) branchMap.set(k, (d.data() as { name?: string }).name ?? k.split('/')[1]);
  });

  const now = Date.now();
  return rows.map((r) => {
    const p = r.data;
    const tenant = tenantMap.get(p.tenantId);
    const sub = p.subscriptionId ? subMap.get(p.subscriptionId) : undefined;
    const billingMode = p.billingMode ?? 'CENTRAL';
    const branchId = p.branchId ?? DEFAULT_BRANCH_ID;
    const scoped = resolveBillingFields(tenant?.billing, billingMode, branchId);
    const state = deriveBillingState(scoped, now);
    const evidence = (p.evidence ?? []).map((e) => ({
      id: e.id,
      url: e.url,
      name: e.name,
      mimeType: e.mimeType,
      sizeBytes: e.sizeBytes,
      uploadedAt: iso(e.uploadedAt),
      uploadedBy: e.uploadedBy ?? null,
    }));

    return {
      id: r.id,
      tenantId: p.tenantId,
      tenantName: tenant?.name ?? p.tenantId,
      tenantSlug: tenant?.slug ?? null,
      tenantStatus: tenant?.status ?? null,
      billingMode,
      branchId,
      branchName:
        billingMode === 'PER_BRANCH' ? (branchMap.get(`${p.tenantId}/${branchId}`) ?? branchId) : null,
      provider: p.provider ?? 'PAYSTACK',
      channel: p.channel ?? p.gateway?.channel ?? null,
      reference: p.reference,
      receiptNumber: receiptNumberFrom(p.reference),
      amount: fromCents(p.amountCents ?? 0),
      currency: p.currency ?? 'GHS',
      status: p.status,
      termMonths: monthsOf(p),
      description: p.description ?? '',
      isTest: p.isTest === true,
      payerEmail: p.email ?? null,
      payerName: p.payerName ?? null,
      userId: p.userId ?? null,
      recordedBy: p.recordedBy ?? null,
      staffNote: p.staffNote ?? null,
      createdAt: iso(p.createdAt),
      paidAt: iso(p.paidAt),
      periodStart: iso(p.periodStart),
      periodEnd: iso(p.periodEnd),
      receiptSentAt: iso(p.receiptSentAt),
      evidence,
      evidenceCount: evidence.length,
      gateway: p.gateway
        ? {
            status: p.gateway.status ?? null,
            channel: p.gateway.channel ?? null,
            paidAt: iso(p.gateway.paidAt),
            amount: p.gateway.amountCents != null ? fromCents(p.gateway.amountCents) : null,
            checkedAt: iso(p.gateway.checkedAt),
          }
        : null,
      subscription: {
        id: p.subscriptionId ?? null,
        found: !!sub,
        status: sub?.status ?? null,
        planName: sub?.planId ? (planMap.get(sub.planId) ?? null) : null,
        billingCycle: sub?.billingCycle ?? null,
        currentPeriodStart: iso(sub?.currentPeriodStart),
        currentPeriodEnd: iso(sub?.currentPeriodEnd),
        // Where the STORE's entitlement stands today (not where this payment
        // left it) — derived by the same pure function the enforcement uses.
        mode: scoped?.mode ?? null,
        expiresAt: scoped?.expiresAt ? new Date(scoped.expiresAt.toMillis()).toISOString() : null,
        configured: state.configured,
        daysLeft: state.daysLeft,
        warningActive: state.warningActive,
        inGrace: state.inGrace,
        blocked: state.blocked,
        monthlyPrice: scoped?.monthlyPriceCents != null ? fromCents(scoped.monthlyPriceCents) : null,
        minMonths: scoped?.minMonths ?? 1,
      },
    };
  });
}

export type PaymentRow = Awaited<ReturnType<typeof hydrate>>[number];

/** Newest first, by the money date (paidAt, else createdAt). */
function sortNewest(rows: RawRow[]): RawRow[] {
  return [...rows].sort(
    (a, b) => (ms(b.data.paidAt) || ms(b.data.createdAt)) - (ms(a.data.paidAt) || ms(a.data.createdAt)),
  );
}

async function loadPayment(id: string): Promise<{ ref: FirebaseFirestore.DocumentReference; data: PaymentDoc }> {
  const ref = payments().doc(id);
  const snap = await ref.get();
  if (!snap.exists) throw new AppError(404, 'Payment not found');
  return { ref, data: snap.data() as PaymentDoc };
}

// ─── Service ─────────────────────────────────────────────────────────────────

export const subscriptionPaymentsAdminService = {
  /**
   * The ledger. Reads the whole collection once (it is small — one row per
   * renewal per store) and filters/sorts in memory, exactly as the tenant
   * summary and the revenue report already do, so it needs no composite index.
   */
  async list(params: ListPaymentsParams = {}) {
    const limit = Math.min(Math.max(Math.floor(params.limit ?? 200), 1), 500);
    const snap = params.tenantId
      ? await payments().where('tenantId', '==', params.tenantId).get()
      : await payments().get();
    const all: RawRow[] = snap.docs.map((d) => ({ id: d.id, data: d.data() as PaymentDoc }));

    // The store filter's options come from the UNFILTERED set, so narrowing to
    // one store never hides the others from the dropdown.
    const storeIds = [...new Set(all.map((r) => r.data.tenantId).filter(Boolean))];

    let rows = all;
    if (params.status) rows = rows.filter((r) => r.data.status === params.status);
    if (params.provider) rows = rows.filter((r) => (r.data.provider ?? 'PAYSTACK') === params.provider);
    if (!params.includeTest) rows = rows.filter((r) => r.data.isTest !== true);
    const fromMs = params.from ? dayBound(params.from, false) : null;
    const toMs = params.to ? dayBound(params.to, true) : null;
    if (fromMs != null || toMs != null) {
      rows = rows.filter((r) => {
        const t = ms(r.data.paidAt) || ms(r.data.createdAt);
        if (fromMs != null && t < fromMs) return false;
        if (toMs != null && t > toMs) return false;
        return true;
      });
    }

    const hydrated = await hydrate(sortNewest(rows));

    let visible = hydrated;
    const q = params.search?.trim().toLowerCase();
    if (q) {
      visible = hydrated.filter((r) =>
        [
          r.tenantName,
          r.tenantSlug,
          r.branchName,
          r.reference,
          r.payerEmail,
          r.payerName,
          r.description,
          r.staffNote,
          r.channel,
          r.provider,
        ]
          .filter((s): s is string => typeof s === 'string' && s.length > 0)
          .some((s) => s.toLowerCase().includes(q)),
      );
    }

    // Totals describe what the filters left (search included), so the cards
    // always agree with the list beneath them.
    const monthStart = (() => {
      const d = new Date();
      return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1);
    })();
    const success = visible.filter((r) => r.status === 'SUCCESS');
    const totals = {
      count: visible.length,
      successCount: success.length,
      pendingCount: visible.filter((r) => r.status === 'PENDING').length,
      failedCount: visible.filter((r) => r.status === 'FAILED').length,
      manualCount: visible.filter((r) => r.provider === 'MANUAL').length,
      withEvidence: visible.filter((r) => r.evidenceCount > 0).length,
      amountCollected: Math.round(success.reduce((s, r) => s + r.amount, 0) * 100) / 100,
      amountThisMonth:
        Math.round(
          success
            .filter((r) => (r.paidAt ? new Date(r.paidAt).getTime() : 0) >= monthStart)
            .reduce((s, r) => s + r.amount, 0) * 100,
        ) / 100,
    };

    // Store options — name them from the hydrated rows where we have them.
    const nameById = new Map<string, string>();
    for (const r of hydrated) nameById.set(r.tenantId, r.tenantName);
    const missing = storeIds.filter((id) => !nameById.has(id));
    if (missing.length) {
      const docs = await Promise.all(missing.map((id) => tenants().doc(id).get()));
      docs.forEach((d, i) => nameById.set(missing[i], d.exists ? ((d.data() as TenantSlice).name ?? d.id) : missing[i]));
    }
    const stores = storeIds
      .map((id) => ({ id, name: nameById.get(id) ?? id }))
      .sort((a, b) => a.name.localeCompare(b.name));

    return {
      rows: visible.slice(0, limit),
      truncated: visible.length > limit,
      totals,
      stores,
    };
  },

  /**
   * What the "Record offline payment" form needs to know about a store before
   * it can name the line being paid: whether it bills per branch, and if so
   * which branches exist. Read directly (no tenant context for the target).
   */
  async billingTargets(tenantId: string) {
    const tenantRef = tenants().doc(tenantId);
    const [tenantSnap, branchingSnap] = await Promise.all([
      tenantRef.get(),
      tenantRef.collection('settings').doc('branching').get(),
    ]);
    if (!tenantSnap.exists) throw new AppError(404, 'Store not found');
    const tenant = tenantSnap.data() as TenantSlice;
    const perBranch = branchingSnap.exists && (branchingSnap.data() as { billingMode?: string }).billingMode === 'PER_BRANCH';
    let branches: Array<{ id: string; name: string }> = [];
    if (perBranch) {
      const snap = await tenantRef.collection('branches').get();
      branches = snap.docs
        .map((d) => ({ id: d.id, name: (d.data() as { name?: string }).name ?? d.id, active: (d.data() as { isActive?: boolean }).isActive !== false }))
        .filter((b) => b.active)
        .map(({ id, name }) => ({ id, name }))
        .sort((a, b) => a.name.localeCompare(b.name));
    }
    const billing = resolveBillingFields(tenant.billing, 'CENTRAL', DEFAULT_BRANCH_ID);
    return {
      tenantId,
      tenantName: tenant.name ?? tenantId,
      perBranch,
      branches,
      // Defaults for the form: what the store would pay to renew itself.
      monthlyPrice: billing?.monthlyPriceCents != null ? fromCents(billing.monthlyPriceCents) : null,
      minMonths: typeof billing?.minMonths === 'number' && billing.minMonths >= 1 ? Math.floor(billing.minMonths) : 1,
      // On an extension: the months that clear what is owed (>= minMonths), so
      // recording the payment the store promised lifts the extension in one go.
      suggestedMonths: renewalTermMonths(billing, Date.now()),
    };
  },

  async get(id: string): Promise<PaymentRow> {
    const { data } = await loadPayment(id);
    const [row] = await hydrate([{ id, data }]);
    return row;
  },

  /**
   * Record an OFFLINE payment and apply it. The doc is created PENDING and then
   * pushed through `applyRenewal` — the same transaction a Paystack payment
   * uses — so the store's period, subscription doc and `billing` map move
   * exactly as they would for a card payment. No second implementation of
   * "extend the subscription" lives here.
   */
  async recordManual(input: RecordManualPaymentInput, actor: Actor) {
    const tenantSnap = await tenants().doc(input.tenantId).get();
    if (!tenantSnap.exists) throw new AppError(404, 'Store not found');
    const tenant = tenantSnap.data() as TenantSlice;
    if (isPlatformTenantData(tenant)) {
      throw new AppError(400, 'That is the platform tenant, not a store — it has no subscription to pay for.');
    }

    const amountCents = toCents(input.amount);
    if (!Number.isFinite(amountCents) || amountCents <= 0) throw new AppError(400, 'Enter an amount above zero');
    const termMonths = Math.floor(input.termMonths);
    if (!Number.isFinite(termMonths) || termMonths < 1 || termMonths > 60) {
      throw new AppError(400, 'Term must be between 1 and 60 months');
    }
    if (!MANUAL_CHANNELS.includes(input.channel)) throw new AppError(400, 'Pick how the money was paid');

    // Which line this pays for: read the store's branching config directly —
    // this runs platform-wide, with no tenant context for the target store.
    const branchingSnap = await tenants().doc(input.tenantId).collection('settings').doc('branching').get();
    const perBranch = branchingSnap.exists && (branchingSnap.data() as { billingMode?: string }).billingMode === 'PER_BRANCH';
    let branchId = DEFAULT_BRANCH_ID;
    if (perBranch) {
      if (!input.branchId) throw new AppError(400, 'This store bills per branch — say which branch this payment is for');
      const b = await tenants().doc(input.tenantId).collection('branches').doc(input.branchId).get();
      if (!b.exists) throw new AppError(404, 'Branch not found');
      branchId = input.branchId;
    }

    const paidAt = input.paidAt ? new Date(input.paidAt.length === 10 ? `${input.paidAt}T12:00:00.000Z` : input.paidAt) : new Date();
    if (Number.isNaN(paidAt.getTime())) throw new AppError(400, 'Invalid paid date');
    if (paidAt.getTime() > Date.now() + 5 * 60 * 1000) throw new AppError(400, 'The paid date cannot be in the future');

    const externalRef = input.reference?.trim() || null;
    if (externalRef) {
      const dup = await payments().where('reference', '==', externalRef).limit(1).get();
      if (!dup.empty) throw new AppError(409, `A payment with reference "${externalRef}" is already recorded`);
    }
    const reference = externalRef ?? `sub-manual-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;
    const email = input.payerEmail?.trim().toLowerCase() || null;

    const ref = payments().doc();
    await ref.set({
      tenantId: input.tenantId,
      branchId,
      billingMode: perBranch ? 'PER_BRANCH' : 'CENTRAL',
      subscriptionId: null,
      provider: 'MANUAL',
      channel: input.channel,
      reference,
      amountCents,
      currency: 'GHS',
      billingCycle: 'MONTHLY',
      termMonths,
      status: 'PENDING',
      description: `Subscription renewal — ${termLabel(termMonths)} (recorded offline)`,
      isTest: false,
      userId: actor.id,
      email,
      payerName: input.payerName?.trim() || null,
      staffNote: input.note?.trim() || null,
      recordedBy: { id: actor.id, email: actor.email },
      evidence: [],
      periodStart: null,
      periodEnd: null,
      createdAt: FieldValue.serverTimestamp(),
      paidAt: null,
      receiptSentAt: null,
    });

    const applied = await tenantSubscriptionService.applyRenewal(ref.id);
    if (!applied) {
      await ref.update({ status: 'FAILED' });
      throw new AppError(500, 'The payment was saved but could not be applied to the subscription');
    }
    // applyRenewal stamps paidAt = now; the money arrived when staff say it did.
    await ref.update({ paidAt: Timestamp.fromDate(paidAt) });

    let receipt: { sent: boolean; reason?: string } | null = null;
    if (input.sendReceipt && email) {
      try {
        receipt = await subscriptionReceiptService.sendReceipt(ref.id);
      } catch (err) {
        console.error(`Subscription receipt failed for manual payment ${ref.id}:`, err);
        receipt = { sent: false, reason: (err as Error).message };
      }
    }

    const row = await this.get(ref.id);
    return { payment: row, receipt };
  },

  /** Attach one proof-of-payment file. Images and PDFs; the route gates the type. */
  async addEvidence(
    paymentId: string,
    file: { buffer: Buffer; mimetype: string; originalname: string; size: number },
    actor: Actor,
  ) {
    const { ref, data } = await loadPayment(paymentId);
    const existing = data.evidence ?? [];
    if (existing.length >= MAX_PAYMENT_EVIDENCE) {
      throw new AppError(400, `A payment can carry at most ${MAX_PAYMENT_EVIDENCE} files`);
    }
    const id = crypto.randomBytes(8).toString('hex');
    const safeTenant = data.tenantId.replace(/[^a-zA-Z0-9._-]/g, '_');
    // Platform-owned path, NOT the store's media library: the store never sees
    // it and cannot delete the proof (same reasoning as device evidence).
    const objectPath = `platform/payment-evidence/${safeTenant}/${paymentId}/${id}-${sanitizeName(file.originalname)}`;
    const url = await uploadPublicObject(file, objectPath);
    const entry: PaymentEvidence = {
      id,
      url,
      objectPath,
      name: file.originalname.slice(0, 200),
      mimeType: file.mimetype,
      sizeBytes: file.size,
      uploadedAt: Timestamp.now(),
      uploadedBy: actor.email ?? actor.id,
    };
    await ref.update({ evidence: FieldValue.arrayUnion(entry) });
    return this.get(paymentId);
  },

  /** Remove one evidence file (and its object). Idempotent on a missing id. */
  async removeEvidence(paymentId: string, evidenceId: string) {
    const ref = payments().doc(paymentId);
    const removed = await db().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Payment not found');
      const list = ((snap.data() as PaymentDoc).evidence ?? []) as PaymentEvidence[];
      const target = list.find((e) => e.id === evidenceId) ?? null;
      if (target) t.update(ref, { evidence: list.filter((e) => e.id !== evidenceId) });
      return target;
    });
    if (removed?.objectPath) {
      try {
        await deleteObject(removed.objectPath);
      } catch (err) {
        console.warn(`Payment evidence object not deleted (${removed.objectPath}):`, (err as Error).message);
      }
    }
    return this.get(paymentId);
  },

  async setNote(paymentId: string, note: string | null) {
    const { ref } = await loadPayment(paymentId);
    await ref.update({ staffNote: note?.trim() ? note.trim().slice(0, 2000) : null });
    return this.get(paymentId);
  },

  /**
   * "Check with Paystack": ask the gateway what it knows about this payment
   * and keep the answer on the row. For a PENDING payment whose customer paid
   * but never came back (and whose webhook was missed), a successful answer
   * APPLIES the renewal through the ordinary `verifyRenewal` — this is the
   * manual retry for that race. A definite failure ("abandoned", "failed",
   * "reversed") marks the row FAILED; an unreachable gateway changes nothing.
   */
  async refreshFromGateway(paymentId: string) {
    const { ref, data } = await loadPayment(paymentId);
    if ((data.provider ?? 'PAYSTACK') !== 'PAYSTACK') {
      throw new AppError(400, 'This payment was recorded offline — there is nothing to check with Paystack');
    }
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) throw new AppError(400, 'The Sheez payment gateway is not configured');

    const result = await paystackService.verifyTransaction(data.reference, keys.secretKey);
    if (!result.status && !result.success) {
      // No verdict at all (network, bad key): report, do not record.
      throw new AppError(502, result.errorMessage || 'Paystack did not answer');
    }

    let applied = false;
    if (data.status === 'PENDING' && result.success) {
      const r = await tenantSubscriptionService.verifyRenewal(data.reference);
      applied = r.applied;
    } else {
      const patch: Record<string, unknown> = { gateway: gatewaySnapshot(result) };
      if (!data.channel && result.channel) patch.channel = result.channel;
      if (data.status === 'PENDING' && ['failed', 'abandoned', 'reversed'].includes(result.status ?? '')) {
        patch.status = 'FAILED';
      }
      await ref.update(patch);
    }
    const row = await this.get(paymentId);
    return { payment: row, applied, gatewayStatus: result.status ?? null };
  },
};
