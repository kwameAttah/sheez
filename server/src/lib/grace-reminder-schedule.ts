/**
 * Pure "is a grace reminder due?" arithmetic. No Firestore, no clock — callers
 * pass `nowMs` and the tenant's last-send state — so the sweep, the console's
 * "next reminder" preview and the pinning script all derive the same answer and
 * can never disagree. Same shape (and same reason) as `billing-state.ts`, which
 * this builds on rather than re-deriving warn/grace/blocked itself.
 *
 * The window is GRACE ONLY. Before expiry the store is merely warned (the app's
 * own banner does that, free); after grace it is already paused, and texting
 * "renew to keep access" to a store that has already lost it is a lie we would
 * be paying per message to tell. Both ends are deliberate.
 */
import { deriveBillingState, type TenantBillingFields } from './billing-state.js';

export const DEFAULT_CADENCE_DAYS = 3;
const DAY_MS = 86_400_000;

/** Why a reminder is going out — carried onto the log row and the message. */
export type GraceReminderKind = 'FIRST' | 'CADENCE' | 'FINAL';

export interface GraceReminderState {
  /**
   * Which grace window the last send belonged to: the lapsed line's `expiresAt`
   * in millis. A renewal moves `expiresAt`, so the counter resets by
   * construction — a store that renews and later lapses again starts at FIRST.
   */
  cycleKey: number | null;
  /** When we last SUCCEEDED in sending for that cycle. Failures don't count. */
  lastSentAtMs: number | null;
  /** UTC date (YYYY-MM-DD) of the last attempt, successful or not. */
  lastAttemptDay: string | null;
  /** Whether the once-only final-day message has already gone out this cycle. */
  finalSent: boolean;
  /**
   * This store is never chased by SMS, in any grace cycle — a shop we invoice by
   * hand, or one that asked not to be texted. Deliberately NOT cycle-scoped:
   * unlike a pause, this is a standing arrangement, and a renewal must not
   * quietly re-enrol them.
   */
  excluded: boolean;
  /**
   * Paused until this instant. Cycle-scoped via [muteCycleKey] so a pause can
   * never outlive the lapse it was granted for — a store paused in September
   * because "they are paying on Friday" still gets chased when it lapses again
   * in December, with nothing for anyone to remember to undo.
   */
  mutedUntilMs: number | null;
  muteCycleKey: number | null;
  muteReason: string | null;
  mutedBy: string | null;
}

export const EMPTY_REMINDER_STATE: GraceReminderState = {
  cycleKey: null,
  lastSentAtMs: null,
  lastAttemptDay: null,
  finalSent: false,
  excluded: false,
  mutedUntilMs: null,
  muteCycleKey: null,
  muteReason: null,
  mutedBy: null,
};

export interface GraceReminderDecision {
  /** Past expiry and not yet blocked. Everything else is false when this is. */
  inGrace: boolean;
  due: boolean;
  kind: GraceReminderKind | null;
  /** Machine-readable reason a reminder is NOT due (null when it is). */
  skipReason:
    | 'not_configured'
    | 'not_expired'
    | 'already_blocked'
    | 'sent_today'
    | 'not_due_yet'
    | 'excluded'
    | 'muted'
    | null;
  /** Whole days since the line lapsed; 0 on the first day of grace. */
  dayIndex: number | null;
  /** Whole days until access is paused; 0 on the final day ("today"). */
  daysUntilBlocked: number | null;
  /** The last calendar day of grace — access pauses at the end of it. */
  isFinalDay: boolean;
  expiresAtMs: number | null;
  graceEndsAtMs: number | null;
  /** When the next reminder would go out if nothing changes (for the console). */
  nextDueAtMs: number | null;
  /** Silenced right now — by a standing exclusion or a live pause. */
  muted: boolean;
  /** When the pause lifts (null for a standing exclusion, which never does). */
  mutedUntilMs: number | null;
}

/** UTC calendar day key — the unit "one message per day" is counted in. */
export function utcDayKey(ms: number): string {
  return new Date(ms).toISOString().slice(0, 10);
}

function clampCadence(days: number | undefined): number {
  if (typeof days !== 'number' || !Number.isFinite(days) || days < 1) return DEFAULT_CADENCE_DAYS;
  return Math.min(Math.floor(days), 30);
}

/**
 * Decide whether this tenant should be texted right now.
 *
 * The cadence is measured from the last SUCCESSFUL send, not from a day-number
 * grid, so a provider outage on day 3 doesn't swallow that reminder — the next
 * run sees "4 days since we last got through" and sends. A same-UTC-day guard
 * (`lastAttemptDay`) makes a double run — the scheduler racing a manual "Run
 * now" — a no-op regardless.
 *
 * The final day always sends (once), even if a cadence message went out
 * yesterday: "access pauses today" is the one message that cannot be late.
 */
export function decideGraceReminder(
  billing: TenantBillingFields | null | undefined,
  state: GraceReminderState,
  nowMs: number,
  cadenceDaysInput?: number,
): GraceReminderDecision {
  const cadenceDays = clampCadence(cadenceDaysInput);
  const billingState = deriveBillingState(billing, nowMs);
  const expiresAtMs =
    billing && billing.expiresAt ? billing.expiresAt.toMillis() : null;

  const base: GraceReminderDecision = {
    inGrace: false,
    due: false,
    kind: null,
    skipReason: 'not_configured',
    dayIndex: null,
    daysUntilBlocked: null,
    isFinalDay: false,
    expiresAtMs,
    graceEndsAtMs: billingState.graceEndsAtMs,
    nextDueAtMs: null,
    muted: false,
    mutedUntilMs: null,
  };

  if (!billingState.configured || expiresAtMs == null) return base;
  if (billingState.blocked) return { ...base, skipReason: 'already_blocked' };
  if (!billingState.inGrace) return { ...base, skipReason: 'not_expired' };

  const graceEndsAtMs = billingState.graceEndsAtMs!;
  const dayIndex = Math.floor((nowMs - expiresAtMs) / DAY_MS);
  const msUntilBlocked = graceEndsAtMs - nowMs;
  const daysUntilBlocked = Math.max(0, Math.floor(msUntilBlocked / DAY_MS));
  const isFinalDay = msUntilBlocked <= DAY_MS;

  // A state row from a PREVIOUS lapse tells us nothing about this one.
  const sameCycle = state.cycleKey === expiresAtMs;
  const lastSentAtMs = sameCycle ? state.lastSentAtMs : null;
  const finalSent = sameCycle ? state.finalSent : false;
  const lastAttemptDay = sameCycle ? state.lastAttemptDay : null;

  const partial = {
    ...base,
    inGrace: true,
    dayIndex,
    daysUntilBlocked,
    isFinalDay,
    graceEndsAtMs,
  };

  // The cadence clock, whatever else is true — used for nextDueAtMs below.
  const cadenceDueAtMs =
    lastSentAtMs == null ? nowMs : lastSentAtMs + cadenceDays * DAY_MS;
  // The final message is pinned to the start of the last day, not to the cadence.
  const finalDueAtMs = graceEndsAtMs - DAY_MS;
  const nextDueAtMs = finalSent
    ? cadenceDueAtMs
    : Math.min(cadenceDueAtMs, Math.max(finalDueAtMs, nowMs));

  // Silence wins over everything below, the final day included. A "stop
  // texting them" that quietly still sends the last one is a control that lies,
  // and the console says in as many words that the final warning goes too.
  if (state.excluded) {
    return { ...partial, skipReason: 'excluded', muted: true, nextDueAtMs: null };
  }
  const pauseAppliesToThisLapse = state.muteCycleKey === expiresAtMs;
  if (
    pauseAppliesToThisLapse &&
    state.mutedUntilMs != null &&
    nowMs < state.mutedUntilMs
  ) {
    return {
      ...partial,
      skipReason: 'muted',
      muted: true,
      mutedUntilMs: state.mutedUntilMs,
      // What the console shows as "resumes": the pause lifting is the next
      // thing that can happen, not a cadence date that would be wrong.
      nextDueAtMs: state.mutedUntilMs,
    };
  }

  if (lastAttemptDay === utcDayKey(nowMs)) {
    return { ...partial, skipReason: 'sent_today', nextDueAtMs };
  }

  if (isFinalDay && !finalSent) {
    return { ...partial, due: true, kind: 'FINAL', skipReason: null, nextDueAtMs };
  }
  if (lastSentAtMs == null) {
    return { ...partial, due: true, kind: 'FIRST', skipReason: null, nextDueAtMs };
  }
  if (nowMs - lastSentAtMs >= cadenceDays * DAY_MS) {
    return { ...partial, due: true, kind: 'CADENCE', skipReason: null, nextDueAtMs };
  }
  return { ...partial, skipReason: 'not_due_yet', nextDueAtMs };
}
