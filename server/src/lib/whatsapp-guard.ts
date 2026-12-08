/**
 * Anti-ban guardrails for the UNOFFICIAL WhatsApp (waapi) channel.
 *
 * waapi drives a real WhatsApp Web session, so an over-eager campaign can get the
 * shop's number PERMANENTLY banned by Meta (rarely reversible). These helpers make
 * the safe path the default: warm-up ramp on new numbers, human-like pacing,
 * quiet-hours, and a failure-ratio circuit-breaker. They apply to CAMPAIGNS
 * (proactive bulk = the real risk); 1:1 transactional messages are expected by the
 * recipient and skip these.
 *
 * Grounded in current guidance (WASenderApi anti-ban guide, zaple/greentick 2026
 * bulk guides, WhatsApp Help Center on unauthorized bulk messaging): opt-in only,
 * ramp slowly, randomize intervals, stop early on blocks/failures.
 *
 * The values here are risk REDUCTION, not a guarantee.
 */
import { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from './tenant-context.js';

export const WHATSAPP_GUARD_DEFAULTS = {
  // Warm-up ramp: max campaign sends/day by how long the number has been connected.
  // A brand-new number that blasts hundreds of messages on day one is the classic
  // ban trigger.
  warmup: [
    { minAgeDays: 0, cap: 20 }, // week 1
    { minAgeDays: 7, cap: 50 }, // week 2
    { minAgeDays: 14, cap: 100 }, // week 3
    { minAgeDays: 21, cap: 500 }, // warmed up (override-able per tenant)
  ],
  // Human-like pacing — WhatsApp flags clockwork intervals, so jitter every send.
  minDelayMs: 3000,
  maxDelayMs: 8000,
  // Local hours [start, end) in which campaigns may send.
  quietHours: { start: 8, end: 20 },
  // Auto-pause a campaign once the failure/rejection ratio crosses this, after a
  // minimum sample (a spike of failures/blocks is the fastest route to a ban).
  maxFailureRatePercent: 15,
  failureSampleMin: 10,
} as const;

/** Whole days elapsed since a number connected (0 if unknown/just now). */
export function connectedAgeDays(connectedAt: Date | null, now: Date): number {
  if (!connectedAt) return 0;
  const ms = now.getTime() - connectedAt.getTime();
  if (!Number.isFinite(ms) || ms < 0) return 0;
  return Math.floor(ms / 86_400_000);
}

/**
 * The warm-up daily cap for this number. `override` (platform-set) replaces the
 * warmed-up ceiling but never lifts the early-week ramp — a fresh number is capped
 * low no matter what the override says.
 */
export function warmupDailyCap(
  connectedAt: Date | null,
  override: number | null,
  now: Date,
): number {
  const age = connectedAgeDays(connectedAt, now);
  let cap: number = WHATSAPP_GUARD_DEFAULTS.warmup[0].cap;
  let isFinalTier = false;
  for (let i = 0; i < WHATSAPP_GUARD_DEFAULTS.warmup.length; i++) {
    const tier = WHATSAPP_GUARD_DEFAULTS.warmup[i];
    if (age >= tier.minAgeDays) {
      cap = tier.cap;
      isFinalTier = i === WHATSAPP_GUARD_DEFAULTS.warmup.length - 1;
    }
  }
  // The override only applies once fully warmed up.
  if (isFinalTier && override != null && Number.isFinite(override) && override >= 0) {
    return override;
  }
  return cap;
}

/**
 * WhatsApp messages already sent (SENT/DELIVERED/READ) TODAY for this tenant.
 *
 * Queried by `createdAt` alone (a single-field range — no composite index needed)
 * and filtered to WhatsApp + sent-ish in memory. A day's message volume is small,
 * so the in-memory filter is cheap and keeps the deploy index-free.
 */
export async function whatsappSentToday(now: Date): Promise<number> {
  const start = new Date(now);
  start.setHours(0, 0, 0, 0);
  const snap = await getTenantRoot()
    .collection('sms_messages')
    .where('createdAt', '>=', Timestamp.fromDate(start))
    .get();
  let count = 0;
  for (const d of snap.docs) {
    const m = d.data() as { provider?: string; status?: string };
    if (m.provider !== 'WHATSAPP') continue;
    if (m.status === 'SENT' || m.status === 'DELIVERED' || m.status === 'READ') count++;
  }
  return count;
}

/** Whether `now` (local server time) is inside the allowed sending window. */
export function isWithinQuietHours(
  quietHours: { start: number; end: number } | null,
  now: Date,
): boolean {
  const q = quietHours ?? WHATSAPP_GUARD_DEFAULTS.quietHours;
  const hour = now.getHours();
  if (q.start === q.end) return true; // 24h
  if (q.start < q.end) return hour >= q.start && hour < q.end;
  // Window wraps midnight (e.g. 20→6).
  return hour >= q.start || hour < q.end;
}

/** A jittered inter-message delay (ms). Never a fixed interval. */
export function pacingDelayMs(): number {
  const { minDelayMs, maxDelayMs } = WHATSAPP_GUARD_DEFAULTS;
  return Math.floor(minDelayMs + Math.random() * (maxDelayMs - minDelayMs));
}

/** Trip the circuit-breaker once enough messages have gone and too many failed. */
export function failureRatioExceeded(
  sent: number,
  failed: number,
  maxFailureRatePercent: number | null,
): boolean {
  const total = sent + failed;
  if (total < WHATSAPP_GUARD_DEFAULTS.failureSampleMin) return false;
  const maxPct = maxFailureRatePercent ?? WHATSAPP_GUARD_DEFAULTS.maxFailureRatePercent;
  return (failed / total) * 100 > maxPct;
}
