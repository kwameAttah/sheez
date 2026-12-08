import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantId, getTenantSlug, getBranchId, DEFAULT_BRANCH_ID } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import {
  addMonths,
  deriveBillingState,
  monthsToClear,
  readExtension,
  renewalTermMonths,
  resolveBillingFields,
  endOfDayUtc,
  startOfDayUtc,
  DEFAULT_GRACE_DAYS,
  DEFAULT_WARN_DAYS,
  type TenantBillingFields,
} from '../lib/billing-state.js';
import { AppError } from '../middleware/errorHandler.js';
import { paystackService } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';
import { branchService, type BillingMode } from './branch.service.js';
import { subscriptionReceiptService } from './subscription-receipt.service.js';

/**
 * Tenant-facing subscription management, in-app — replaces the external
 * hirobase portal the Flutter Subscription page used to call.
 *
 * Data model:
 *  - Canonical entitlement dates live where they always have: `tenants/{id}`
 *    (`status`, `trialEndsAt`) and top-level `platform_subscriptions`
 *    (`currentPeriodStart/End`) — so the separate hirobase super-admin console
 *    keeps reading/writing the same truth.
 *  - `tenants/{id}.billing` is a denormalized map { mode, expiresAt, warnDays,
 *    graceDays, warnMessage, monthlyPriceCents, minMonths } written
 *    WHOLESALE by this service whenever anything billing-related changes.
 *    resolveTenant already loads the tenant doc on every request, so the
 *    enforcement middleware derives warn/grace/blocked from it with zero extra
 *    reads. No map = enforcement off (fail-open rollout).
 *  - Renewal payments are `billing_payments` docs (PENDING → SUCCESS/FAILED),
 *    collected on the CENTRAL Paystack gateway (subscription money is platform
 *    revenue — same account the SMS wallet tops up into, never tenant keys).
 */

// ─── Firestore shapes ────────────────────────────────────────────────────────

interface SubscriptionDoc {
  tenantId: string;
  /** Which branch this subscription bills. 'main' for CENTRAL / legacy docs. */
  branchId?: string;
  planId: string | null;
  billingCycle: 'MONTHLY' | 'ANNUAL';
  status: 'ACTIVE' | 'PAST_DUE' | 'CANCELLED' | 'EXPIRED';
  currentPeriodStart: Timestamp | null;
  currentPeriodEnd: Timestamp | null;
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

/** A proof-of-payment file platform staff attached to a payment (console). */
export interface PaymentEvidence {
  id: string;
  url: string;
  /** GCS object path, so removing the evidence also removes the object. */
  objectPath: string;
  name: string;
  mimeType: string;
  sizeBytes: number;
  uploadedAt: Timestamp;
  uploadedBy: string | null;
}

/** What Paystack itself said about a transaction, the last time we asked. */
export interface PaymentGatewaySnapshot {
  status: string | null;
  channel: string | null;
  paidAt: Timestamp | null;
  amountCents: number | null;
  checkedAt: Timestamp;
}

export interface PaymentDoc {
  tenantId: string;
  /** Which branch this payment renews. 'main' for CENTRAL / legacy docs. */
  branchId?: string;
  /** How this payment applies: CENTRAL → tenant billing, PER_BRANCH → that branch. */
  billingMode?: BillingMode;
  subscriptionId: string | null;
  /**
   * PAYSTACK = collected on the central gateway via checkout. MANUAL = an
   * offline payment (momo direct, bank transfer, cash) recorded by platform
   * staff from the console, with evidence attached.
   */
  provider: 'PAYSTACK' | 'MANUAL';
  /**
   * How the money moved. Paystack's own `channel` (`mobile_money`, `card`, …)
   * once verified; for MANUAL the staff-picked method (`MOBILE_MONEY`,
   * `BANK_TRANSFER`, `CASH`, `CHEQUE`, `OTHER`). Absent on payments verified
   * before this was captured — "Check with Paystack" fills it in.
   */
  channel?: string | null;
  gateway?: PaymentGatewaySnapshot | null;
  /** Proof-of-payment files (console-only; max MAX_PAYMENT_EVIDENCE). */
  evidence?: PaymentEvidence[];
  /** Free-text platform-staff note ("paid via MTN 024…, confirmed by Ama"). */
  staffNote?: string | null;
  /** Who recorded a MANUAL payment. */
  recordedBy?: { id: string; email: string | null } | null;
  /** Payer name as typed for a MANUAL payment (there is no checkout to capture it). */
  payerName?: string | null;
  reference: string;
  amountCents: number;
  currency: 'GHS';
  billingCycle: 'MONTHLY' | 'ANNUAL';
  /** Months this payment buys (= minMonths at checkout). Applied on success. */
  termMonths: number;
  status: 'PENDING' | 'SUCCESS' | 'FAILED';
  description: string;
  isTest: boolean;
  userId: string;
  /** Payer email captured at checkout, so the webhook path can send the receipt. */
  email?: string | null;
  periodStart: Timestamp | null;
  periodEnd: Timestamp | null;
  createdAt: Timestamp;
  paidAt: Timestamp | null;
  /** Stamped once the PDF receipt has been emailed (idempotency guard). */
  receiptSentAt?: Timestamp | null;
}

/** Which subscription "line" a request/write concerns. */
interface BillingScope {
  mode: BillingMode;
  branchId: string; // 'main' when CENTRAL
}

interface TenantDocSlice {
  status: string;
  trialEndsAt?: Timestamp | null;
  billing?: TenantBillingFields & { updatedAt?: Timestamp };
}

function tenants() {
  return appDb().collection('tenants');
}
function subscriptions() {
  return appDb().collection('platform_subscriptions');
}
function plans() {
  return appDb().collection('platform_plans');
}
function payments() {
  return appDb().collection('billing_payments');
}

// ─── Helpers ─────────────────────────────────────────────────────────────────

/**
 * The tenant's subscription doc: newest by createdAt, preferring ACTIVE — the
 * same selection billing-context.service uses, so every reader agrees on which
 * doc is "the" subscription when strays exist.
 */
function pickSubscription(
  docs: FirebaseFirestore.QueryDocumentSnapshot[],
): FirebaseFirestore.QueryDocumentSnapshot | null {
  if (docs.length === 0) return null;
  const sorted = [...docs].sort(
    (a, b) =>
      ((b.data() as SubscriptionDoc).createdAt?.toMillis() ?? 0) -
      ((a.data() as SubscriptionDoc).createdAt?.toMillis() ?? 0),
  );
  return sorted.find((d) => (d.data() as SubscriptionDoc).status === 'ACTIVE') ?? sorted[0];
}

const tsToIso = (ts: Timestamp | null | undefined): string | null =>
  ts ? ts.toDate().toISOString() : null;

/**
 * A usable planId for a subscription doc this service has to create: the
 * tenant's newest prior sub's plan, else any active plan, else the same
 * `standard` plan provision-smoovie seeds (prod's platform_plans started empty).
 */
async function ensureDefaultPlanId(priorPlanId?: string | null): Promise<string> {
  if (priorPlanId) return priorPlanId;
  const active = await plans().where('isActive', '==', true).limit(1).get();
  if (!active.empty) return active.docs[0].id;
  const ref = plans().doc('standard');
  const snap = await ref.get();
  if (!snap.exists) {
    await ref.set({
      tier: 'STANDARD',
      name: 'Standard',
      description: 'Standard plan',
      trialDays: 14,
      maxUsers: 10,
      maxProducts: 500,
      isActive: true,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
  }
  return ref.id;
}

/** An extension as stored on a billing line (Firestore Timestamps). */
interface StoredExtension {
  until: Timestamp;
  owedFrom: Timestamp;
  note: string | null;
  grantedAt: Timestamp;
  grantedBy: string | null;
}

/** The full `billing` map for a tenant write — always written wholesale. */
function billingMap(input: {
  mode: 'TRIAL' | 'SUBSCRIPTION';
  expiresAt: Date | null;
  warnDays: number;
  graceDays: number;
  warnMessage: string | null;
  monthlyPriceCents: number | null;
  minMonths: number;
  /** Written only when present: a line without one stays byte-identical. */
  extension?: StoredExtension | null;
}) {
  return {
    mode: input.mode,
    expiresAt: input.expiresAt ? Timestamp.fromDate(input.expiresAt) : null,
    warnDays: input.warnDays,
    graceDays: input.graceDays,
    warnMessage: input.warnMessage,
    monthlyPriceCents: input.monthlyPriceCents,
    minMonths: input.minMonths,
    ...(input.extension ? { extension: input.extension } : {}),
    updatedAt: Timestamp.now(),
  };
}

/** Existing config (warn/grace/message/price/term) carried through entitlement changes. */
function carriedConfig(billing: TenantBillingFields | undefined | null) {
  return {
    warnDays: clampInt(billing?.warnDays, DEFAULT_WARN_DAYS),
    graceDays: clampInt(billing?.graceDays, DEFAULT_GRACE_DAYS),
    warnMessage: billing?.warnMessage ?? null,
    monthlyPriceCents: billing?.monthlyPriceCents ?? null,
    minMonths: minMonthsOf(billing),
  };
}

/**
 * A manual edit in the console keeps the line's extension only while the date
 * it was granted against stands. Changing the paid-up date changes what is
 * owed and from when, so the extension ends and staff give it again if it still
 * applies — predictable, and never a debt silently re-dated.
 */
function extensionSurvivingEdit(
  current: TenantBillingFields | null,
  newExpiresAt: Date,
): StoredExtension | null {
  const ext = current?.extension as StoredExtension | null | undefined;
  if (!ext || !readExtension(current)) return null;
  // By UTC day, not millisecond: the editor sends date-only values, and a line
  // a payment wrote ends at the payment's time of day, not 23:59:59.
  const oldMs = current?.expiresAt ? current.expiresAt.toMillis() : null;
  const day = (ms: number) => new Date(ms).toISOString().slice(0, 10);
  return oldMs != null && day(oldMs) === day(newExpiresAt.getTime()) ? ext : null;
}

function clampInt(v: number | undefined, fallback: number): number {
  return typeof v === 'number' && Number.isFinite(v) && v >= 0 ? Math.floor(v) : fallback;
}

/** The store's minimum purchasable term in months (default 1, clamped 1..60). */
function minMonthsOf(billing: TenantBillingFields | undefined | null): number {
  const v = billing?.minMonths;
  if (typeof v !== 'number' || !Number.isFinite(v) || v < 1) return 1;
  return Math.min(Math.floor(v), 60);
}

export const termLabel = (months: number) => `${months} month${months === 1 ? '' : 's'}`;

/** Months a payment buys — `termMonths` when stamped, else the legacy cycle. */
export function monthsOf(payment: { termMonths?: number; billingCycle: 'MONTHLY' | 'ANNUAL' }): number {
  if (typeof payment.termMonths === 'number' && payment.termMonths >= 1) {
    return Math.floor(payment.termMonths);
  }
  return payment.billingCycle === 'ANNUAL' ? 12 : 1;
}

/** A verify result as stored on the payment doc (`gateway`). */
export function gatewaySnapshot(result: {
  status?: string;
  channel?: string;
  paidAt?: string;
  amount?: number;
}): PaymentGatewaySnapshot {
  const paidAt = result.paidAt ? new Date(result.paidAt) : null;
  return {
    status: result.status ?? null,
    channel: result.channel ?? null,
    paidAt: paidAt && !Number.isNaN(paidAt.getTime()) ? Timestamp.fromDate(paidAt) : null,
    amountCents: typeof result.amount === 'number' ? toCents(result.amount) : null,
    checkedAt: Timestamp.now(),
  };
}

// ─── Branch scoping ──────────────────────────────────────────────────────────

/**
 * The billing "line" a request concerns: the whole tenant (CENTRAL, exactly as
 * before) or one branch (PER_BRANCH). `explicitBranchId` lets the System console
 * target a specific branch regardless of the active header; the tenant-facing
 * flows use the active branch (`getBranchId()`).
 */
async function resolveScope(explicitBranchId?: string): Promise<BillingScope> {
  const cfg = await branchService.getConfig();
  if (cfg.billingMode === 'PER_BRANCH') {
    return { mode: 'PER_BRANCH', branchId: explicitBranchId || getBranchId() };
  }
  return { mode: 'CENTRAL', branchId: DEFAULT_BRANCH_ID };
}

/** In PER_BRANCH mode, a doc belongs to the scope only if its branchId matches
 *  exactly (legacy/central docs have no branchId and are excluded). CENTRAL mode
 *  is tenant-wide, so every doc matches (byte-identical to before). */
function inScope(docBranchId: string | undefined, scope: BillingScope): boolean {
  if (scope.mode === 'CENTRAL') return true;
  return docBranchId === scope.branchId;
}

/** The effective billing fields for a scope (branch entry or tenant-level). */
function scopedFields(
  billing: TenantBillingFields | null | undefined,
  scope: BillingScope,
): TenantBillingFields | null {
  return resolveBillingFields(billing, scope.mode, scope.branchId);
}

function branchesCol(tenantId: string) {
  return tenants().doc(tenantId).collection('branches');
}

async function branchNameOf(tenantId: string, branchId: string): Promise<string | null> {
  if (!branchId) return null;
  const doc = await branchesCol(tenantId).doc(branchId).get();
  return doc.exists ? ((doc.data() as { name?: string }).name ?? null) : null;
}

/**
 * Build the FULL `billing` map to write, preserving everything not in this
 * scope. CENTRAL writes the tenant-level fields and keeps any per-branch
 * sub-map; PER_BRANCH writes only `branches[branchId]` and keeps the central
 * fields + sibling branches. The map is always written wholesale (Firestore
 * would otherwise deep-merge and never delete cleared fields).
 */
function buildBillingWrite(
  currentBilling: (TenantBillingFields & { updatedAt?: Timestamp }) | null | undefined,
  scope: BillingScope,
  entry: ReturnType<typeof billingMap>,
): Record<string, unknown> {
  if (scope.mode === 'CENTRAL') {
    const branches = currentBilling?.branches;
    return { ...entry, ...(branches ? { branches } : {}) };
  }
  // PER_BRANCH: keep central fields + sibling branches, replace this branch.
  const { branches: _drop, ...central } = currentBilling ?? {};
  return {
    ...central,
    branches: { ...(currentBilling?.branches ?? {}), [scope.branchId]: entry },
    updatedAt: Timestamp.now(),
  };
}

export interface RenewalCheckoutInput {
  email: string;
  callbackUrl: string;
  userId: string;
}

export interface SetSubscriptionInput {
  mode: 'TRIAL' | 'SUBSCRIPTION';
  /** Required (and only allowed) when the store bills PER_BRANCH. */
  branchId?: string;
  trialEndsAt?: string;
  periodStart?: string;
  periodEnd?: string;
  billingCycle: 'MONTHLY' | 'ANNUAL';
  monthlyPrice?: number | null;
  minMonths?: number;
  warnDays: number;
  graceDays: number;
  warnMessage?: string | null;
}

// ─── Service ─────────────────────────────────────────────────────────────────

export const tenantSubscriptionService = {
  /**
   * Everything the Subscription page, the app-wide banner and the System
   * console editor need. Derived flags come STRICTLY from the denormalized
   * `billing` map (deriveBillingState) — the same input the enforcement
   * middleware uses — so what the banner threatens and what the server blocks
   * can never disagree.
   */
  async getSummary(
    tenantId: string,
    explicitBranchId?: string,
    opts: { staff?: boolean } = {},
  ) {
    const scope = await resolveScope(explicitBranchId);
    const [tenantSnap, subsSnap, paymentsSnap, keys, branchName] = await Promise.all([
      tenants().doc(tenantId).get(),
      subscriptions().where('tenantId', '==', tenantId).get(),
      payments().where('tenantId', '==', tenantId).get(),
      smsConfigService.getWalletPaystackKeys(),
      scope.mode === 'PER_BRANCH' ? branchNameOf(tenantId, scope.branchId) : Promise.resolve(null),
    ]);
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
    const tenant = tenantSnap.data() as TenantDocSlice;
    // The billing fields that govern THIS scope (a branch entry, or tenant-level).
    const billing = scopedFields(tenant.billing, scope);

    const scopedSubs = subsSnap.docs.filter((d) =>
      inScope((d.data() as SubscriptionDoc).branchId, scope),
    );
    const subDoc = pickSubscription(scopedSubs);
    const sub = subDoc ? (subDoc.data() as SubscriptionDoc) : null;

    let planName: string | null = null;
    if (sub?.planId) {
      const planSnap = await plans().doc(sub.planId).get();
      planName = planSnap.exists ? ((planSnap.data() as { name?: string }).name ?? null) : null;
    }

    const state = deriveBillingState(billing, Date.now());

    // Display dates: the scoped billing map when configured, else the raw legacy
    // fields (CENTRAL only) so an unconfigured tenant still sees its trial dates.
    const mode =
      billing?.mode ??
      (scope.mode === 'CENTRAL' && tenant.status === 'TRIAL' ? 'TRIAL' : 'SUBSCRIPTION');
    const expiresAt = billing?.expiresAt
      ? (billing.expiresAt as Timestamp)
      : mode === 'TRIAL'
        ? (scope.mode === 'CENTRAL' ? (tenant.trialEndsAt ?? null) : null)
        : (sub?.currentPeriodEnd ?? null);

    const monthlyPriceCents = billing?.monthlyPriceCents ?? null;
    const minMonths = minMonthsOf(billing);
    // What is actually paid to renew: the per-month rate × the minimum term.
    const minTermCents = monthlyPriceCents != null ? monthlyPriceCents * minMonths : null;
    // …unless the store is on an extension and already owes more than that: the
    // checkout then charges enough to clear it (`renewalTermMonths`).
    const nowMs = Date.now();
    const renewMonths = renewalTermMonths(billing, nowMs);
    const renewCents = monthlyPriceCents != null ? monthlyPriceCents * renewMonths : null;
    const ext = billing?.extension ?? null;
    const extParsed = readExtension(billing);
    const owing =
      state.onExtension && state.owedFromMs != null && state.owedFromMs <= nowMs
        ? (() => {
            const months = monthsToClear(state.owedFromMs!, nowMs);
            return {
              since: new Date(state.owedFromMs!).toISOString(),
              months,
              amount: monthlyPriceCents != null ? fromCents(monthlyPriceCents * months) : null,
            };
          })()
        : null;

    const history = paymentsSnap.docs
      .map((d) => ({ id: d.id, data: d.data() as PaymentDoc }))
      .filter((p) => p.data.status === 'SUCCESS' && inScope(p.data.branchId, scope))
      .sort((a, b) => (b.data.paidAt?.toMillis() ?? 0) - (a.data.paidAt?.toMillis() ?? 0))
      .slice(0, 12)
      .map((p) => ({
        id: p.id,
        amount: fromCents(p.data.amountCents),
        currency: p.data.currency,
        billingCycle: p.data.billingCycle,
        status: p.data.status,
        reference: p.data.reference,
        provider: p.data.provider ?? 'PAYSTACK',
        channel: p.data.channel ?? null,
        paidAt: tsToIso(p.data.paidAt),
        periodEnd: tsToIso(p.data.periodEnd),
        description: p.data.description,
        isTest: p.data.isTest === true,
      }));

    return {
      // For CENTRAL, tenant.status is meaningful; for PER_BRANCH the branch's
      // mode drives display.
      status: scope.mode === 'CENTRAL' ? tenant.status : (state.configured ? 'ACTIVE' : 'TRIAL'),
      mode,
      configured: state.configured,
      billingMode: scope.mode,
      branchId: scope.mode === 'PER_BRANCH' ? scope.branchId : null,
      branchName,
      planName,
      billingCycle: sub?.billingCycle ?? 'MONTHLY',
      trialEndsAt: scope.mode === 'CENTRAL' ? tsToIso(tenant.trialEndsAt) : tsToIso(expiresAt),
      currentPeriodStart: tsToIso(sub?.currentPeriodStart),
      currentPeriodEnd: tsToIso(sub?.currentPeriodEnd),
      expiresAt: tsToIso(expiresAt),
      graceEndsAt: state.graceEndsAtMs ? new Date(state.graceEndsAtMs).toISOString() : null,
      daysLeft: state.daysLeft,
      warnDays: clampInt(billing?.warnDays, DEFAULT_WARN_DAYS),
      graceDays: clampInt(billing?.graceDays, DEFAULT_GRACE_DAYS),
      warnMessage: billing?.warnMessage ?? null,
      warningActive: state.warningActive,
      inGrace: state.inGrace,
      blocked: state.blocked,
      minMonths,
      /** Months the store's own checkout buys right now (>= minMonths). */
      renewMonths,
      prices: {
        monthly: monthlyPriceCents != null ? fromCents(monthlyPriceCents) : null,
        minTerm: minTermCents != null ? fromCents(minTermCents) : null,
        renew: renewCents != null ? fromCents(renewCents) : null,
      },
      /**
       * More time to pay, agreed by platform staff. The note and who gave it are
       * internal, so the store's own page never receives them.
       */
      extension:
        ext && extParsed
          ? {
              until: new Date(extParsed.untilMs).toISOString(),
              owedFrom: new Date(extParsed.owedFromMs).toISOString(),
              active: state.onExtension,
              ...(opts.staff
                ? {
                    note: ext.note ?? null,
                    grantedAt: ext.grantedAt ? new Date(ext.grantedAt.toMillis()).toISOString() : null,
                    grantedBy: ext.grantedBy ?? null,
                  }
                : {}),
            }
          : null,
      /** What the store owes while on an extension; null when nothing is owed yet. */
      owing,
      canPay: keys.ready && monthlyPriceCents != null && monthlyPriceCents > 0,
      testMode: keys.testMode,
      payments: history,
    };
  },

  /**
   * Start a Paystack checkout for one billing cycle at the price the
   * SYSTEM_ADMIN configured for this store. Mirrors smsWalletService.initTopUp:
   * ALWAYS the central gateway (subscription money is platform revenue), a
   * PENDING billing_payments doc first, metadata stamped with tenant context so
   * the webhook — which runs before resolveTenant — can finish the job when the
   * customer never comes back to tap "I've paid".
   */
  async initRenewal(input: RenewalCheckoutInput) {
    const tenantId = getTenantId();
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Payments are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }

    const scope = await resolveScope();
    const tenantSnap = await tenants().doc(tenantId).get();
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
    const tenant = tenantSnap.data() as TenantDocSlice;
    // Price from the fields governing THIS scope (branch entry, or tenant-level).
    const scopeBilling = scopedFields(tenant.billing, scope);
    const monthlyPriceCents = scopeBilling?.monthlyPriceCents ?? null;
    if (monthlyPriceCents == null || monthlyPriceCents <= 0) {
      throw new AppError(
        400,
        'No renewal price has been configured for this store yet — contact support.',
      );
    }
    // The minimum term — or, on an extension, enough months to clear what is
    // owed (the same figure the page quoted).
    const termMonths = renewalTermMonths(scopeBilling, Date.now());
    const priceCents = monthlyPriceCents * termMonths;

    const branchLabel =
      scope.mode === 'PER_BRANCH' ? await branchNameOf(tenantId, scope.branchId) : null;
    const subDoc = pickSubscription(
      (await subscriptions().where('tenantId', '==', tenantId).get()).docs.filter((d) =>
        inScope((d.data() as SubscriptionDoc).branchId, scope),
      ),
    );

    const amount = fromCents(priceCents);
    const reference = `sub-renew-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;
    const descBase = `Subscription renewal — ${termLabel(termMonths)}${branchLabel ? ` (${branchLabel})` : ''}`;
    const paymentRef = payments().doc();
    await paymentRef.set({
      tenantId,
      branchId: scope.branchId,
      billingMode: scope.mode,
      subscriptionId: subDoc?.id ?? null,
      provider: 'PAYSTACK',
      reference,
      amountCents: priceCents,
      currency: 'GHS',
      billingCycle: 'MONTHLY',
      termMonths,
      status: 'PENDING',
      description: keys.testMode ? `${descBase} (TEST MODE, no real money)` : descBase,
      isTest: keys.testMode,
      userId: input.userId,
      email: input.email,
      periodStart: null,
      periodEnd: null,
      createdAt: FieldValue.serverTimestamp(),
      paidAt: null,
      receiptSentAt: null,
    });

    const result = await paystackService.initializeTransaction({
      email: input.email,
      amount,
      reference,
      callbackUrl: input.callbackUrl,
      secretKey: keys.secretKey,
      metadata: {
        type: 'subscription_renewal',
        userId: input.userId,
        // The webhook route runs BEFORE resolveTenant — without these it cannot
        // locate the payment's tenant to apply the renewal.
        tenantId,
        tenantSlug: getTenantSlug(),
        branchId: scope.branchId,
        termMonths,
      },
    });

    if (!result.success) {
      await paymentRef.update({ status: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Failed to initialize payment');
    }

    return {
      authorizationUrl: result.authorizationUrl,
      reference,
      accessCode: result.accessCode,
      testMode: keys.testMode,
    };
  },

  /**
   * Confirm a renewal with Paystack, then apply it exactly once. Callable from
   * the tenant chain (pass expectedTenantId — a foreign reference 404s rather
   * than leaking or crediting cross-tenant) and from the webhook (no
   * expectation; the payment doc itself names the tenant and the event
   * signature was already verified against the central key).
   */
  async verifyRenewal(
    reference: string,
    opts: { expectedTenantId?: string } = {},
  ): Promise<{ applied: boolean; message: string }> {
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Payments are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }

    const paymentSnap = await payments().where('reference', '==', reference).limit(1).get();
    if (paymentSnap.empty) throw new AppError(404, 'Payment not found');
    const paymentDoc = paymentSnap.docs[0];
    const payment = paymentDoc.data() as PaymentDoc;
    if (opts.expectedTenantId && payment.tenantId !== opts.expectedTenantId) {
      throw new AppError(404, 'Payment not found');
    }

    if (payment.status === 'SUCCESS') {
      return { applied: false, message: 'Payment already applied' };
    }

    const result = await paystackService.verifyTransaction(reference, keys.secretKey);
    if (!result.success) {
      await paymentDoc.ref.update({ status: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Payment verification failed');
    }

    // Keep what Paystack told us — the channel (momo vs card) is the "payment
    // method" the console's payment ledger shows, and nothing else records it.
    await paymentDoc.ref.update({
      channel: result.channel ?? null,
      gateway: gatewaySnapshot(result),
    });

    const applied = await this.applyRenewal(paymentDoc.id);

    // Email the PDF receipt exactly once — only the caller that actually applied
    // the renewal (client-verify OR webhook, whoever wins the race) reaches here
    // with applied === true. Best-effort: a receipt failure must never break the
    // payment confirmation, so it's caught and logged.
    if (applied) {
      try {
        await subscriptionReceiptService.sendReceipt(paymentDoc.id);
      } catch (err) {
        console.error(`Subscription receipt failed for ${reference}:`, err);
      }
    }

    return {
      applied,
      message: applied
        ? `Subscription extended by ${termLabel(monthsOf(payment))} — thank you!`
        : 'Payment already applied',
    };
  },

  /**
   * Apply a verified renewal in ONE transaction spanning the payment, the
   * subscription and the tenant doc. The PENDING→SUCCESS flip is re-checked
   * inside the transaction, so when the webhook and the client's verify race
   * (they routinely do — Paystack fires the webhook during the redirect), the
   * loser no-ops and the period is extended exactly once.
   *
   * Extension base: a still-running subscription extends from its
   * currentPeriodEnd (paying early loses nothing); a TRIAL, expired or fresh
   * tenant starts the paid period now. Paying on TRIAL is the conversion:
   * status → ACTIVE, trialEndsAt cleared.
   */
  async applyRenewal(paymentId: string): Promise<boolean> {
    const paymentRef = payments().doc(paymentId);
    const pre = await paymentRef.get();
    if (!pre.exists) return false;
    const prePayment = pre.data() as PaymentDoc;
    if (prePayment.status === 'SUCCESS') return false;

    // Resolve a planId for a to-be-created subscription BEFORE the transaction
    // (may itself create the default plan doc — not allowed mid-transaction).
    const preSubs = await subscriptions().where('tenantId', '==', prePayment.tenantId).get();
    const preSub = pickSubscription(preSubs.docs);
    const fallbackPlanId = await ensureDefaultPlanId(
      preSub ? ((preSub.data() as SubscriptionDoc).planId ?? null) : null,
    );

    return appDb().runTransaction(async (t) => {
      // All reads before any write.
      const paySnap = await t.get(paymentRef);
      if (!paySnap.exists) return false;
      const payment = paySnap.data() as PaymentDoc;
      if (payment.status === 'SUCCESS') return false;

      // Which line this payment applies to — from what it was stamped with at
      // checkout (config may have changed since; the payment is authoritative).
      const scope: BillingScope = {
        mode: payment.billingMode ?? 'CENTRAL',
        branchId: payment.branchId ?? DEFAULT_BRANCH_ID,
      };

      const tenantRef = tenants().doc(payment.tenantId);
      const [tenantSnap, subsSnap] = await Promise.all([
        t.get(tenantRef),
        t.get(subscriptions().where('tenantId', '==', payment.tenantId)),
      ]);
      if (!tenantSnap.exists) return false;
      const tenant = tenantSnap.data() as TenantDocSlice;
      const subDoc = pickSubscription(
        subsSnap.docs.filter((d) => inScope((d.data() as SubscriptionDoc).branchId, scope)),
      );
      const sub = subDoc ? (subDoc.data() as SubscriptionDoc) : null;

      // Extension base. CENTRAL uses tenant.status to detect trial; PER_BRANCH
      // reads the branch entry's mode from the scoped billing fields.
      const scopeBilling = scopedFields(tenant.billing, scope);
      const onTrial = scope.mode === 'CENTRAL' ? tenant.status === 'TRIAL' : scopeBilling?.mode === 'TRIAL';
      const now = new Date();
      const runningEnd = !onTrial && sub?.currentPeriodEnd ? sub.currentPeriodEnd.toDate() : null;
      const extending = runningEnd != null && runningEnd.getTime() > now.getTime();

      // An extension ON CREDIT that is still running: the store has been using
      // the app unpaid since `owedFrom`, so this payment covers that time first
      // instead of starting today (which would make the extension free). If it
      // does not reach today, the extension stays and keeps asking for the rest.
      // Once the store has been paused, the ordinary rule applies again: it
      // starts today, because the days it was locked out are not owed.
      const credit = deriveBillingState(scopeBilling, now.getTime());
      const owedFrom = credit.onExtension && credit.owedFromMs != null
        ? new Date(credit.owedFromMs)
        : null;
      const base = owedFrom ?? (extending ? runningEnd! : now);
      const newEnd = addMonths(base, monthsOf(payment));
      const continuous =
        runningEnd != null && Math.abs(base.getTime() - runningEnd.getTime()) < 86_400_000;
      const periodStart = owedFrom
        ? (continuous && sub?.currentPeriodStart ? sub.currentPeriodStart : Timestamp.fromDate(base))
        : extending && sub?.currentPeriodStart
          ? sub.currentPeriodStart
          : Timestamp.fromDate(now);
      const newEndTs = Timestamp.fromDate(newEnd);
      const stillOwing = owedFrom != null && newEnd.getTime() <= now.getTime();
      const keptExtension: StoredExtension | null =
        stillOwing && scopeBilling?.extension
          ? { ...(scopeBilling.extension as StoredExtension), owedFrom: newEndTs }
          : null;

      const subPatch = {
        tenantId: payment.tenantId,
        branchId: scope.branchId,
        planId: sub?.planId ?? fallbackPlanId,
        billingCycle: payment.billingCycle,
        status: 'ACTIVE',
        currentPeriodStart: periodStart,
        currentPeriodEnd: newEndTs,
        cancelledAt: null,
        cancelReason: null,
        updatedAt: FieldValue.serverTimestamp(),
      };
      let subId: string;
      if (subDoc) {
        subId = subDoc.id;
        t.update(subDoc.ref, subPatch);
      } else {
        const newSubRef = subscriptions().doc();
        subId = newSubRef.id;
        t.set(newSubRef, { ...subPatch, createdAt: FieldValue.serverTimestamp() });
      }

      t.update(paymentRef, {
        status: 'SUCCESS',
        paidAt: FieldValue.serverTimestamp(),
        subscriptionId: subId,
        periodStart: Timestamp.fromDate(base),
        periodEnd: newEndTs,
      });

      // The entitlement entry for this scope, carrying its existing warn/grace/
      // price/term config forward.
      const entry = billingMap({
        mode: 'SUBSCRIPTION',
        expiresAt: newEnd,
        ...carriedConfig(scopeBilling),
        // Paid past today → the extension has done its job and goes. Still
        // short → it stays, now owed from where this payment left off.
        extension: keptExtension,
      });
      const tenantPatch: Record<string, unknown> = {
        billing: buildBillingWrite(tenant.billing, scope, entry),
        updatedAt: FieldValue.serverTimestamp(),
      };
      // CENTRAL converts the tenant to ACTIVE (a trial payment); PER_BRANCH never
      // touches the tenant-level status (it isn't a per-branch concept).
      if (scope.mode === 'CENTRAL') {
        tenantPatch.status = 'ACTIVE';
        tenantPatch.trialEndsAt = null;
      }
      t.update(tenantRef, tenantPatch);

      return true;
    });
  },

  /**
   * The System console PUT: SYSTEM_ADMIN sets the store's entitlement by hand.
   * TRIAL keeps `platform_subscriptions` coherent for the hirobase console by
   * expiring any stray ACTIVE sub; SUBSCRIPTION upserts the sub doc with the
   * given period. Both write the denormalized `billing` map wholesale — this is
   * also what turns enforcement ON for a store the first time it is saved.
   */
  async setSubscription(input: SetSubscriptionInput) {
    const tenantId = getTenantId();
    const tenantRef = tenants().doc(tenantId);
    const tenantSnap = await tenantRef.get();
    if (!tenantSnap.exists) throw new AppError(404, 'Tenant not found');
    const currentBilling = (tenantSnap.data() as TenantDocSlice).billing ?? null;

    // Resolve which line this edit targets from the store's billing mode.
    const cfg = await branchService.getConfig();
    if (input.branchId && cfg.billingMode !== 'PER_BRANCH') {
      throw new AppError(400, 'Per-branch billing is not enabled for this store.');
    }
    if (cfg.billingMode === 'PER_BRANCH' && !input.branchId) {
      throw new AppError(400, 'Select a branch — this store bills per branch.');
    }
    const scope: BillingScope =
      cfg.billingMode === 'PER_BRANCH'
        ? { mode: 'PER_BRANCH', branchId: input.branchId! }
        : { mode: 'CENTRAL', branchId: DEFAULT_BRANCH_ID };

    const config = {
      warnDays: clampInt(input.warnDays, DEFAULT_WARN_DAYS),
      graceDays: clampInt(input.graceDays, DEFAULT_GRACE_DAYS),
      warnMessage: input.warnMessage?.trim() ? input.warnMessage.trim() : null,
      monthlyPriceCents: input.monthlyPrice != null ? toCents(input.monthlyPrice) : null,
      minMonths: minMonthsOf({ minMonths: input.minMonths }),
    };

    const subsSnap = await subscriptions().where('tenantId', '==', tenantId).get();
    const scopedSubs = subsSnap.docs.filter((d) =>
      inScope((d.data() as SubscriptionDoc).branchId, scope),
    );
    const subDoc = pickSubscription(scopedSubs);

    if (input.mode === 'TRIAL') {
      if (!input.trialEndsAt) throw new AppError(400, 'Trial end date is required');
      const trialEnd = endOfDayUtc(input.trialEndsAt);

      // Put this line back on trial → expire any ACTIVE sub in THIS scope only.
      for (const d of scopedSubs) {
        if ((d.data() as SubscriptionDoc).status === 'ACTIVE') {
          await d.ref.update({ status: 'EXPIRED', updatedAt: FieldValue.serverTimestamp() });
        }
      }

      const entry = billingMap({
        mode: 'TRIAL',
        expiresAt: trialEnd,
        ...config,
        extension: extensionSurvivingEdit(scopedFields(currentBilling, scope), trialEnd),
      });
      const tenantPatch: Record<string, unknown> = {
        billing: buildBillingWrite(currentBilling, scope, entry),
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (scope.mode === 'CENTRAL') {
        tenantPatch.status = 'TRIAL';
        tenantPatch.trialEndsAt = Timestamp.fromDate(trialEnd);
      }
      await tenantRef.update(tenantPatch);
    } else {
      if (!input.periodStart || !input.periodEnd) {
        throw new AppError(400, 'Subscription start and end dates are required');
      }
      const periodStart = startOfDayUtc(input.periodStart);
      const periodEnd = endOfDayUtc(input.periodEnd);
      if (periodEnd.getTime() <= periodStart.getTime()) {
        throw new AppError(400, 'Subscription end date must be after the start date');
      }

      const subPatch = {
        tenantId,
        branchId: scope.branchId,
        billingCycle: input.billingCycle,
        status: 'ACTIVE',
        currentPeriodStart: Timestamp.fromDate(periodStart),
        currentPeriodEnd: Timestamp.fromDate(periodEnd),
        cancelledAt: null,
        cancelReason: null,
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (subDoc) {
        await subDoc.ref.update(subPatch);
      } else {
        const planId = await ensureDefaultPlanId(null);
        await subscriptions().doc().set({
          ...subPatch,
          planId,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      const entry = billingMap({
        mode: 'SUBSCRIPTION',
        expiresAt: periodEnd,
        ...config,
        extension: extensionSurvivingEdit(scopedFields(currentBilling, scope), periodEnd),
      });
      const tenantPatch: Record<string, unknown> = {
        billing: buildBillingWrite(currentBilling, scope, entry),
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (scope.mode === 'CENTRAL') {
        tenantPatch.status = 'ACTIVE';
        tenantPatch.trialEndsAt = null;
      }
      await tenantRef.update(tenantPatch);
    }

    return this.getSummary(tenantId, input.branchId, { staff: true });
  },

  /**
   * Give the current store more time to pay — an extension ON CREDIT. Access
   * continues to the end of `until`, but the paid-up date does not move: the
   * store keeps seeing the red banner and getting reminders, and a payment
   * made in the meantime covers the extension days first. Granting again while
   * one is running changes its end date and keeps the debt's start.
   */
  async grantExtension(
    input: { branchId?: string; until: string; note?: string | null },
    actor: string | null,
  ) {
    const tenantId = getTenantId();
    const scope = await editScope(input.branchId);
    const tenantRef = tenants().doc(tenantId);
    const untilDate = endOfDayUtc(input.until);
    const note = input.note?.trim() ? input.note.trim().slice(0, 300) : null;

    await appDb().runTransaction(async (t) => {
      const snap = await t.get(tenantRef);
      if (!snap.exists) throw new AppError(404, 'Tenant not found');
      const currentBilling = (snap.data() as TenantDocSlice).billing ?? null;
      const current = scopedFields(currentBilling, scope);
      if (!current?.expiresAt) {
        throw new AppError(
          400,
          'Set this store\'s subscription first — there is no end date to extend.',
        );
      }
      const now = Date.now();
      const expiresAtMs = current.expiresAt.toMillis();
      const untilMs = untilDate.getTime();
      if (untilMs <= now) throw new AppError(400, 'Pick a day after today.');
      if (untilMs <= expiresAtMs) {
        throw new AppError(
          400,
          `This store is paid up to ${new Date(expiresAtMs).toISOString().slice(0, 10)} already — the extension has to end after that.`,
        );
      }
      if (untilMs > now + 366 * 86_400_000) {
        throw new AppError(400, 'An extension can run for a year at most.');
      }

      const state = deriveBillingState(current, now);
      const prev = readExtension(current);
      // Changing a running extension keeps when the debt started. A new one
      // starts from the paid-up date — unless the store is already paused, in
      // which case the locked-out days are not owed and it starts now.
      const owedFromMs = prev && state.onExtension
        ? prev.owedFromMs
        : state.blocked
          ? now
          : expiresAtMs;

      const extension: StoredExtension = {
        until: Timestamp.fromDate(untilDate),
        owedFrom: Timestamp.fromMillis(owedFromMs),
        note,
        grantedAt: Timestamp.fromMillis(now),
        grantedBy: actor,
      };
      const entry = billingMap({
        mode: current.mode ?? 'SUBSCRIPTION',
        expiresAt: new Date(expiresAtMs),
        ...carriedConfig(current),
        extension,
      });
      t.update(tenantRef, {
        billing: buildBillingWrite(currentBilling, scope, entry),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });

    return this.getSummary(tenantId, input.branchId, { staff: true });
  },

  /**
   * End an extension now. Nothing else about the line changes — so a store
   * past its grace window is paused immediately, which is what ending it means.
   */
  async endExtension(input: { branchId?: string }) {
    const tenantId = getTenantId();
    const scope = await editScope(input.branchId);
    const tenantRef = tenants().doc(tenantId);

    await appDb().runTransaction(async (t) => {
      const snap = await t.get(tenantRef);
      if (!snap.exists) throw new AppError(404, 'Tenant not found');
      const currentBilling = (snap.data() as TenantDocSlice).billing ?? null;
      const current = scopedFields(currentBilling, scope);
      if (!current?.extension) throw new AppError(404, 'This store has no extension to end.');
      const entry = billingMap({
        mode: current.mode ?? 'SUBSCRIPTION',
        expiresAt: current.expiresAt ? new Date(current.expiresAt.toMillis()) : null,
        ...carriedConfig(current),
        extension: null,
      });
      t.update(tenantRef, {
        billing: buildBillingWrite(currentBilling, scope, entry),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });

    return this.getSummary(tenantId, input.branchId, { staff: true });
  },
};

/**
 * Which line a console write targets — the same rules the editor's PUT
 * enforces: a branch only when the store bills per branch, and then always one.
 */
async function editScope(branchId?: string): Promise<BillingScope> {
  const cfg = await branchService.getConfig();
  if (branchId && cfg.billingMode !== 'PER_BRANCH') {
    throw new AppError(400, 'Per-branch billing is not enabled for this store.');
  }
  if (cfg.billingMode === 'PER_BRANCH' && !branchId) {
    throw new AppError(400, 'Select a branch — this store bills per branch.');
  }
  return cfg.billingMode === 'PER_BRANCH'
    ? { mode: 'PER_BRANCH', branchId: branchId! }
    : { mode: 'CENTRAL', branchId: DEFAULT_BRANCH_ID };
}
