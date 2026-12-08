/**
 * Pure billing-window arithmetic for tenant subscriptions/trials. No Firestore,
 * no clock — callers pass `nowMs` — so the enforcement middleware, the summary
 * endpoint and the pinning script all derive warn/grace/blocked from the same
 * math and can never disagree.
 *
 * The inputs come from the denormalized `tenants/{id}.billing` map. A tenant
 * with no map (or no expiry) is UNCONFIGURED and everything is false: rollout
 * is fail-open until a SYSTEM_ADMIN saves the Subscription tab for that store.
 */

export const DEFAULT_WARN_DAYS = 7;
export const DEFAULT_GRACE_DAYS = 7;

const DAY_MS = 86_400_000;

/** Shape of the denormalized `tenants/{id}.billing` map (Timestamp-agnostic). */
export interface TenantBillingFields {
  mode?: 'TRIAL' | 'SUBSCRIPTION';
  expiresAt?: { toMillis(): number } | null;
  warnDays?: number;
  graceDays?: number;
  warnMessage?: string | null;
  monthlyPriceCents?: number | null;
  /** Smallest purchasable renewal, in months (default 1). */
  minMonths?: number;
  /**
   * An extension ON CREDIT: the store asked for more time to pay, and platform
   * staff agreed. It holds the block off until `until` WITHOUT pretending the
   * store paid — `expiresAt` stays the date they are actually paid up to, so
   * the banner and the SMS reminders keep asking for the money, and a payment
   * made while it runs covers the extension days first (see `applyRenewal`).
   * Absent = no extension (every line written before this existed).
   */
  extension?: BillingExtension | null;
  /**
   * Per-branch billing entries, used only when the store's billingMode is
   * PER_BRANCH. Each entry is the same shape as the tenant-level fields above.
   * Absent branch entry = unconfigured = fail-open (not blocked).
   */
  branches?: Record<string, TenantBillingFields>;
}

/** What staff agreed when they gave a store more time to pay. */
export interface BillingExtension {
  /** Access continues to the end of this instant (end of the agreed day). */
  until: { toMillis(): number };
  /**
   * When the unpaid time began — what a payment made during the extension
   * starts from. The line's `expiresAt` when the store still had access at the
   * moment it was granted; the grant itself when it was already paused (the
   * days it was locked out are not owed).
   */
  owedFrom: { toMillis(): number };
  /** Staff-only context ("promised to pay by the 15th, call Ama"). */
  note?: string | null;
  grantedAt?: { toMillis(): number } | null;
  grantedBy?: string | null;
}

export interface BillingState {
  configured: boolean;
  /** Inside the warn window — stays true through grace so banners never flicker off. */
  warningActive: boolean;
  /** Past expiry but still inside the grace window. */
  inGrace: boolean;
  /** Past expiry + grace: tenant API access is paused. */
  blocked: boolean;
  /** Whole days until expiry (ceil); negative once expired; null when unconfigured. */
  daysLeft: number | null;
  /**
   * When access pauses: the end of the grace window, or the end of an extension
   * if that is later. Every reader (the guard, the banner, the SMS reminders,
   * the renewal link) takes "when does this store lose access?" from here.
   */
  graceEndsAtMs: number | null;
  /** An extension on credit is holding the block off right now. */
  onExtension: boolean;
  extensionUntilMs: number | null;
  /** Start of the unpaid time while on an extension; null otherwise. */
  owedFromMs: number | null;
}

export function deriveBillingState(
  billing: TenantBillingFields | null | undefined,
  nowMs: number,
): BillingState {
  const expiresAtMs =
    billing && billing.expiresAt ? billing.expiresAt.toMillis() : null;
  if (expiresAtMs == null || !Number.isFinite(expiresAtMs)) {
    return {
      configured: false,
      warningActive: false,
      inGrace: false,
      blocked: false,
      daysLeft: null,
      graceEndsAtMs: null,
      onExtension: false,
      extensionUntilMs: null,
      owedFromMs: null,
    };
  }

  const warnDays = clampDays(billing?.warnDays, DEFAULT_WARN_DAYS);
  const graceDays = clampDays(billing?.graceDays, DEFAULT_GRACE_DAYS);
  const warnStartMs = expiresAtMs - warnDays * DAY_MS;
  const ext = readExtension(billing);
  // An extension can only ever ADD time: one that ends inside the ordinary
  // grace window changes nothing about when access pauses.
  const graceEndsAtMs = Math.max(expiresAtMs + graceDays * DAY_MS, ext?.untilMs ?? -Infinity);

  const blocked = nowMs >= graceEndsAtMs;
  const inGrace = !blocked && nowMs >= expiresAtMs;
  const warningActive = !blocked && nowMs >= warnStartMs;
  const onExtension = ext != null && !blocked && nowMs < ext.untilMs;

  return {
    configured: true,
    warningActive,
    inGrace,
    blocked,
    daysLeft: Math.ceil((expiresAtMs - nowMs) / DAY_MS),
    graceEndsAtMs,
    onExtension,
    extensionUntilMs: ext?.untilMs ?? null,
    owedFromMs: onExtension ? ext!.owedFromMs : null,
  };
}

/** The extension on a line, as plain millis — null when absent or malformed. */
export function readExtension(
  billing: TenantBillingFields | null | undefined,
): { untilMs: number; owedFromMs: number } | null {
  const e = billing?.extension;
  if (!e || !e.until || typeof e.until.toMillis !== 'function') return null;
  const untilMs = e.until.toMillis();
  if (!Number.isFinite(untilMs)) return null;
  const expiresAtMs = billing?.expiresAt ? billing.expiresAt.toMillis() : null;
  const raw = e.owedFrom && typeof e.owedFrom.toMillis === 'function' ? e.owedFrom.toMillis() : NaN;
  const owedFromMs = Number.isFinite(raw) ? raw : (expiresAtMs ?? untilMs);
  return { untilMs, owedFromMs };
}

/**
 * Whole months a payment must buy to cover the unpaid time from `owedFromMs`
 * and reach past `nowMs` — the smallest n >= 1 with owedFrom + n months > now.
 * Calendar months, clamped exactly as `addMonths` is, so the figure we quote is
 * the figure `applyRenewal` will produce.
 */
export function monthsToClear(owedFromMs: number, nowMs: number): number {
  const from = new Date(owedFromMs);
  let n = 1;
  while (addMonths(from, n).getTime() <= nowMs && n < 120) n++;
  return n;
}

/**
 * How many months a self-service renewal buys right now: the store's minimum
 * term, or — while it is on an extension and already owes — enough months to
 * clear what it owes, whichever is more. One answer for the in-app checkout,
 * the public renewal link, the SMS amount and the console's record form, so the
 * price quoted is the price charged.
 */
export function renewalTermMonths(
  billing: TenantBillingFields | null | undefined,
  nowMs: number,
): number {
  const v = billing?.minMonths;
  const minMonths =
    typeof v === 'number' && Number.isFinite(v) && v >= 1 ? Math.min(Math.floor(v), 60) : 1;
  const state = deriveBillingState(billing, nowMs);
  if (!state.onExtension || state.owedFromMs == null || nowMs < state.owedFromMs) return minMonths;
  return Math.max(minMonths, monthsToClear(state.owedFromMs, nowMs));
}

function clampDays(value: number | undefined, fallback: number): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return fallback;
  return Math.floor(value);
}

/**
 * The billing fields that actually apply to a request: the per-branch entry when
 * the store bills PER_BRANCH, otherwise the tenant-level fields (CENTRAL, exactly
 * as before). A single place so enforcement, the summary endpoint and the tests
 * resolve "which subscription governs this branch" identically.
 */
export function resolveBillingFields(
  billing: TenantBillingFields | null | undefined,
  billingMode: 'CENTRAL' | 'PER_BRANCH',
  branchId: string,
): TenantBillingFields | null {
  if (billingMode === 'PER_BRANCH') {
    return billing?.branches?.[branchId] ?? null;
  }
  return billing ?? null;
}

/**
 * Add whole calendar months with end-of-month clamping (Jan 31 + 1 month =
 * Feb 28/29, never Mar 2/3). All in UTC — Ghana is UTC+0, so "expires on the
 * 31st" means what the admin thinks it means.
 */
export function addMonths(from: Date, months: number): Date {
  const y = from.getUTCFullYear();
  const m = from.getUTCMonth();
  const d = from.getUTCDate();
  const targetMonthDays = daysInUtcMonth(y, m + months);
  const clampedDay = Math.min(d, targetMonthDays);
  return new Date(
    Date.UTC(
      y,
      m + months,
      clampedDay,
      from.getUTCHours(),
      from.getUTCMinutes(),
      from.getUTCSeconds(),
      from.getUTCMilliseconds(),
    ),
  );
}

function daysInUtcMonth(year: number, monthIndex: number): number {
  // Day 0 of the following month = last day of `monthIndex`.
  return new Date(Date.UTC(year, monthIndex + 1, 0)).getUTCDate();
}

/** 'YYYY-MM-DD' → that day's first instant UTC (period starts). */
export function startOfDayUtc(isoDate: string): Date {
  return new Date(`${isoDate}T00:00:00.000Z`);
}

/** 'YYYY-MM-DD' → that day's last instant UTC (trial/period ends cover the whole day). */
export function endOfDayUtc(isoDate: string): Date {
  return new Date(`${isoDate}T23:59:59.999Z`);
}
