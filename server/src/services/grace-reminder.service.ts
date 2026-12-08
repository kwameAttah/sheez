import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { normalizeGhanaPhoneToE164 } from '../lib/phone.js';
import { calculateSmsParts } from '../lib/sms-parts.js';
import {
  deriveBillingState,
  renewalTermMonths,
  type TenantBillingFields,
} from '../lib/billing-state.js';
import {
  DEFAULT_CADENCE_DAYS,
  EMPTY_REMINDER_STATE,
  decideGraceReminder,
  utcDayKey,
  type GraceReminderDecision,
  type GraceReminderKind,
  type GraceReminderState,
} from '../lib/grace-reminder-schedule.js';
import { platformConfigService } from './super-admin/platform-config.service.js';
import { smsSender, type SmsProviderBundle } from './sms-sender.service.js';
import { bmsService } from './bms.service.js';
import { platformAppUrl, renewalLinkService } from './renewal-link.service.js';

/**
 * Grace-period reminders — the platform texting a shop owner that their line has
 * lapsed, with a link that takes the payment.
 *
 * Four things make this different from every other SMS in the codebase and are
 * the reasons it does not reuse the tenant SMS stack:
 *
 *  1. **The platform pays.** These go out on the PLATFORM gateway
 *     (`platformConfigService.getSmsConfigRaw()`), never a tenant's SMS wallet —
 *     billing a shop for the message chasing its own unpaid bill is absurd, and
 *     a lapsed shop's wallet is exactly the one likely to be empty.
 *  2. **The sender is ours.** `hirobase`, not the tenant's sender id, because the
 *     message is from us about their account. It is CONFIGURABLE, because a
 *     sender id has to be registered with the provider and that is an
 *     operational fact no deploy can assert.
 *  3. **It must never double-send.** A retry, a manual "Run now" racing the
 *     scheduler, or two Cloud Run instances must cost one message, so the send
 *     is claimed per tenant per UTC day before the provider is called.
 *  4. **Silence must be explainable.** Every decision writes a row — SENT,
 *     FAILED *and* SKIPPED-with-a-reason — because "no phone number on file" is
 *     the most likely outcome for a real store and staff have to be able to SEE
 *     that rather than assume the job is broken.
 *
 * Grace only: see `lib/grace-reminder-schedule.ts` for why neither the warning
 * window nor the blocked state gets a message.
 */

// Platform data, Admin-SDK only — same shape of decision as `tenant_devices`.
const LOG = 'subscription_sms_log';
const STATE = 'subscription_sms_state';
const CONFIG_DOC = 'grace_sms';

export type GraceLogStatus = 'SENT' | 'FAILED' | 'SKIPPED';
export type GraceLogTrigger = 'SWEEP' | 'MANUAL' | 'TEST';

export interface GraceReminderConfig {
  /** OFF until a human turns it on: this spends money and texts real owners. */
  enabled: boolean;
  senderId: string;
  cadenceDays: number;
  /** The recurring message. Placeholders below. */
  template: string;
  /** The last-day message — the one that cannot be late. */
  finalTemplate: string;
  updatedAt: string | null;
  updatedBy: string | null;
}

/**
 * Placeholders, deliberately few and all safe to be missing. `{amount}` and
 * `{link}` are the two that make the message actionable; a template without
 * `{link}` is rejected on save.
 */
export const GRACE_PLACEHOLDERS = [
  '{store}',
  '{plan}',
  '{expiry}',
  '{graceEnds}',
  '{daysLeft}',
  '{amount}',
  '{link}',
] as const;

/**
 * Defaults are plain GSM-7: no "₵", no curly quotes, no emoji. One non-GSM-7
 * character re-encodes the WHOLE message as UCS-2 and drops the per-part budget
 * from 160 characters to 70 — i.e. it silently triples the cost of every
 * reminder we will ever send. "GHS" is the price of that discipline.
 */
export const DEFAULT_TEMPLATE =
  '{store}: your Sheez {plan} ended {expiry}. Access pauses {graceEnds} ({daysLeft} days left). Renew {amount} here: {link}';
export const DEFAULT_FINAL_TEMPLATE =
  '{store}: your Sheez {plan} ended {expiry}. Access is paused TODAY unless you renew {amount}: {link}';

const DEFAULT_CONFIG: Omit<GraceReminderConfig, 'updatedAt' | 'updatedBy'> = {
  enabled: false,
  senderId: 'hirobase',
  cadenceDays: DEFAULT_CADENCE_DAYS,
  template: DEFAULT_TEMPLATE,
  finalTemplate: DEFAULT_FINAL_TEMPLATE,
};

interface TenantSlice {
  name: string;
  slug: string;
  status: string;
  phone?: string | null;
  ownerEmail?: string | null;
  isPlatform?: boolean;
  billing?: TenantBillingFields | null;
}

function logs() {
  return appDb().collection(LOG);
}
function states() {
  return appDb().collection(STATE);
}
function tenants() {
  return appDb().collection('tenants');
}
function platformConfig() {
  return appDb().collection('platform_config');
}

const iso = (ms: number | null | undefined) => (ms == null ? null : new Date(ms).toISOString());

/** "01 Sep" — short on purpose; every character is paid for. */
function shortDate(ms: number | null): string {
  if (ms == null) return '';
  const d = new Date(ms);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return `${String(d.getUTCDate()).padStart(2, '0')} ${months[d.getUTCMonth()]}`;
}

function money(cents: number | null): string {
  if (cents == null) return '';
  return `GHS ${(cents / 100).toFixed(2)}`;
}

export function renderTemplate(
  template: string,
  vars: Record<string, string>,
): string {
  return template.replace(/\{(\w+)\}/g, (whole, key: string) =>
    Object.prototype.hasOwnProperty.call(vars, key) ? vars[key] : whole,
  );
}

// ---------------------------------------------------------------------------

export const graceReminderService = {
  // ---- config -------------------------------------------------------------

  async getConfig(): Promise<GraceReminderConfig> {
    const snap = await platformConfig().doc(CONFIG_DOC).get();
    const d = (snap.exists ? snap.data() : {}) as Partial<GraceReminderConfig> & {
      updatedAt?: Timestamp;
    };
    return {
      enabled: d.enabled === true,
      senderId: (d.senderId || DEFAULT_CONFIG.senderId).trim(),
      cadenceDays:
        typeof d.cadenceDays === 'number' && d.cadenceDays >= 1
          ? Math.min(Math.floor(d.cadenceDays), 30)
          : DEFAULT_CONFIG.cadenceDays,
      template: d.template || DEFAULT_CONFIG.template,
      finalTemplate: d.finalTemplate || DEFAULT_CONFIG.finalTemplate,
      updatedAt: d.updatedAt?.toDate?.().toISOString() ?? null,
      updatedBy: (d.updatedBy as string | undefined) ?? null,
    };
  },

  async updateConfig(
    input: Partial<Pick<GraceReminderConfig, 'enabled' | 'senderId' | 'cadenceDays' | 'template' | 'finalTemplate'>>,
    actorEmail: string | null,
  ): Promise<GraceReminderConfig> {
    const patch: Record<string, unknown> = {};
    if (input.enabled !== undefined) patch.enabled = input.enabled === true;
    if (input.cadenceDays !== undefined) {
      patch.cadenceDays = Math.min(Math.max(Math.floor(input.cadenceDays), 1), 30);
    }
    if (input.senderId !== undefined) {
      const s = input.senderId.trim();
      // Alphanumeric sender ids are capped at 11 characters by GSM — a longer
      // one is silently truncated or rejected by the carrier, which reads as
      // "the SMS just didn't arrive".
      if (!s || s.length > 11) {
        throw new AppError(400, 'Sender ID must be 1-11 characters.');
      }
      patch.senderId = s;
    }
    for (const key of ['template', 'finalTemplate'] as const) {
      const value = input[key];
      if (value === undefined) continue;
      const t = value.trim();
      if (!t) throw new AppError(400, 'The message cannot be empty.');
      if (t.length > 480) throw new AppError(400, 'The message is too long (max 480 characters).');
      // A reminder the owner cannot act on is just noise we paid for.
      if (!t.includes('{link}')) {
        throw new AppError(400, 'The message must include {link} so the owner can pay.');
      }
      patch[key] = t;
    }
    if (Object.keys(patch).length === 0) return this.getConfig();

    patch.updatedAt = FieldValue.serverTimestamp();
    patch.updatedBy = actorEmail;
    await platformConfig().doc(CONFIG_DOC).set(patch, { merge: true });
    return this.getConfig();
  },

  /** What a template renders to for a real store — the console's live preview. */
  async preview(tenantId: string, template?: string) {
    const snap = await tenants().doc(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Store not found');
    const tenant = snap.data() as TenantSlice;
    const cfg = await this.getConfig();
    const state = await this.readState(tenantId);
    const decision = decideGraceReminder(tenant.billing, state, Date.now(), cfg.cadenceDays);
    const { url } = await renewalLinkService.urlFor(tenantId);
    const body = renderTemplate(template ?? cfg.template, this.varsFor(tenant, decision, url));
    return { message: body, ...calculateSmsParts(body), decision };
  },

  // ---- message ------------------------------------------------------------

  varsFor(
    tenant: TenantSlice,
    decision: GraceReminderDecision,
    link: string,
  ): Record<string, string> {
    const billing = tenant.billing ?? null;
    // On an extension this is what clears the debt, not just the minimum term —
    // the same figure the link's checkout will charge.
    const termMonths = renewalTermMonths(billing, Date.now());
    const price = billing?.monthlyPriceCents ?? null;
    return {
      store: tenant.name,
      plan: billing?.mode === 'TRIAL' ? 'trial' : 'subscription',
      expiry: shortDate(decision.expiresAtMs),
      graceEnds: shortDate(decision.graceEndsAtMs),
      daysLeft: String(decision.daysUntilBlocked ?? 0),
      amount: price != null && price > 0 ? money(price * termMonths) : '',
      link,
    };
  },

  // ---- recipient ----------------------------------------------------------

  /**
   * Who gets the text — one recipient, not all of them, because every extra
   * number is another message billed for the same debt.
   *
   * FOUR places a store's number can live, and they are not interchangeable:
   *
   *  1. `tenants/{id}.phone` — the platform's own record of the store (System →
   *     Stores). Staff-entered and billing-specific, so it wins when set. In
   *     practice it is **empty on every live store**: nothing in the product
   *     ever prompts for it, which is exactly why it must not be the only place
   *     we look.
   *  2. `settings/store.phone` — the shop's own "Store information". This is the
   *     one shops actually fill in (all three stores in grace had it and only
   *     it), so leaving it out reported "no phone number on file" for stores
   *     whose number was on screen two clicks away.
   *  3/4. an active OWNER, then ADMIN/MANAGER user.
   *
   * Every candidate is normalised before it is accepted, so a malformed number
   * falls through to the next source rather than becoming the answer: Crispy
   * crust's OWNER user carries `05460448769` (one digit too many) while its
   * store settings carry a good one, and the good one must win.
   */
  async resolveRecipient(
    tenantId: string,
    tenant: TenantSlice,
  ): Promise<{ phone: string; source: string } | null> {
    const direct = tenant.phone ? normalizeGhanaPhoneToE164(tenant.phone) : null;
    if (direct) return { phone: direct, source: 'store record' };

    const settings = await tenants()
      .doc(tenantId)
      .collection('settings')
      .doc('store')
      .get()
      .catch(() => null);
    const storePhone = settings?.exists
      ? ((settings.data() as { phone?: string | null } | undefined)?.phone ?? null)
      : null;
    const fromSettings = storePhone ? normalizeGhanaPhoneToE164(storePhone) : null;
    if (fromSettings) return { phone: fromSettings, source: 'store information' };

    const users = await tenants().doc(tenantId).collection('users').get();
    const rows = users.docs
      .map((d) => d.data() as { role?: string; phone?: string | null; isActive?: boolean })
      .filter((u) => u.isActive !== false && u.phone);
    for (const role of ['OWNER', 'ADMIN', 'MANAGER']) {
      const hit = rows.find((u) => u.role === role && normalizeGhanaPhoneToE164(u.phone!));
      if (hit) return { phone: normalizeGhanaPhoneToE164(hit.phone!)!, source: `${role} user` };
    }
    return null;
  },

  // ---- state --------------------------------------------------------------

  async readState(tenantId: string): Promise<GraceReminderState> {
    const snap = await states().doc(tenantId).get();
    if (!snap.exists) return EMPTY_REMINDER_STATE;
    const d = snap.data() as Partial<GraceReminderState>;
    return {
      cycleKey: typeof d.cycleKey === 'number' ? d.cycleKey : null,
      lastSentAtMs: typeof d.lastSentAtMs === 'number' ? d.lastSentAtMs : null,
      lastAttemptDay: (d.lastAttemptDay as string | undefined) ?? null,
      finalSent: d.finalSent === true,
      // Absent means "not silenced" for both, so a state doc written before
      // muting existed reads exactly as it always did — no backfill.
      excluded: d.excluded === true,
      mutedUntilMs: typeof d.mutedUntilMs === 'number' ? d.mutedUntilMs : null,
      muteCycleKey: typeof d.muteCycleKey === 'number' ? d.muteCycleKey : null,
      muteReason: (d.muteReason as string | undefined) ?? null,
      mutedBy: (d.mutedBy as string | undefined) ?? null,
    };
  },

  /**
   * Stop chasing a store — the "cancel" a human actually wants.
   *
   * You cannot unsend an SMS and there is no queue to pull a message out of, so
   * cancelling means silencing what has not gone yet. Two different things,
   * because two different situations get confused otherwise:
   *
   *  - **Pause** (`untilMs`, or `forRestOfGrace`) is scoped to THIS lapse. "They
   *    said they will pay on Friday" is a fact about this bill, not about the
   *    store, so a renewal — which moves `expiresAt` and starts a new cycle —
   *    clears it by construction. Nobody has to remember to undo it.
   *  - **Exclude** is a standing arrangement ("we invoice this one by hand"),
   *    so it deliberately survives renewals and only ends when someone lifts it.
   *
   * Both silence EVERYTHING, the final-day warning included. A control labelled
   * "stop texting them" that quietly still sends one is a control that lies.
   */
  async setMute(
    tenantId: string,
    input: {
      excluded?: boolean;
      untilMs?: number | null;
      forRestOfGrace?: boolean;
      reason?: string | null;
    },
    actorEmail: string | null,
  ) {
    const snap = await tenants().doc(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Store not found');
    const tenant = snap.data() as TenantSlice;

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };

    if (input.excluded !== undefined) {
      patch.excluded = input.excluded === true;
    }

    if (input.forRestOfGrace || input.untilMs !== undefined) {
      const state = await this.readState(tenantId);
      const decision = decideGraceReminder(tenant.billing, state, Date.now());
      // A pause has to belong to a lapse. Pausing a store that is not in grace
      // would pin the mute to a cycle key that never comes round, so it would
      // silently do nothing — refuse instead of pretending.
      if (decision.expiresAtMs == null) {
        throw new AppError(409, 'This store has no billing line to pause reminders for.');
      }
      let until: number | null;
      if (input.forRestOfGrace) {
        until = decision.graceEndsAtMs;
      } else {
        until = input.untilMs ?? null;
        // Past the end of grace is the same as the rest of grace; clamping keeps
        // the console's "resumes on" honest rather than showing a date after
        // access has already been paused.
        if (until != null && decision.graceEndsAtMs != null) {
          until = Math.min(until, decision.graceEndsAtMs);
        }
      }
      patch.mutedUntilMs = until;
      patch.muteCycleKey = until == null ? null : decision.expiresAtMs;
    }

    if (input.reason !== undefined) patch.muteReason = input.reason?.trim() || null;
    patch.mutedBy = actorEmail;

    await states().doc(tenantId).set(patch, { merge: true });
    return this.readState(tenantId);
  },

  /** Lift both the pause and the standing exclusion — reminders resume now. */
  async clearMute(tenantId: string, actorEmail: string | null) {
    await states().doc(tenantId).set(
      {
        excluded: false,
        mutedUntilMs: null,
        muteCycleKey: null,
        muteReason: null,
        mutedBy: actorEmail,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return this.readState(tenantId);
  },

  /**
   * Claim today's send for this tenant. Transactional and idempotent: whoever
   * wins writes `lastAttemptDay`, everyone else is told the slot is taken and
   * sends nothing. This is the ONLY thing standing between a retry storm and a
   * shop owner's phone.
   */
  async claimToday(
    tenantId: string,
    cycleKey: number,
    nowMs: number,
  ): Promise<boolean> {
    const ref = states().doc(tenantId);
    const day = utcDayKey(nowMs);
    return appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      const d = (snap.exists ? snap.data() : {}) as Partial<GraceReminderState>;
      if (d.cycleKey === cycleKey && d.lastAttemptDay === day) return false;
      t.set(
        ref,
        {
          cycleKey,
          lastAttemptDay: day,
          // A NEW cycle resets the counters; the same cycle keeps them.
          ...(d.cycleKey === cycleKey ? {} : { lastSentAtMs: null, finalSent: false }),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      return true;
    });
  },

  /** Release today's claim so a FAILED send can be retried by hand the same day. */
  async releaseToday(tenantId: string): Promise<void> {
    await states().doc(tenantId).set({ lastAttemptDay: null }, { merge: true });
  },

  async markSent(tenantId: string, cycleKey: number, nowMs: number, isFinal: boolean) {
    await states()
      .doc(tenantId)
      .set(
        {
          cycleKey,
          lastSentAtMs: nowMs,
          lastAttemptDay: utcDayKey(nowMs),
          ...(isFinal ? { finalSent: true } : {}),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
  },

  // ---- log ----------------------------------------------------------------

  async writeLog(row: {
    /**
     * When set, the row is UPSERTED at this id instead of appended. Used for
     * skip rows, so clicking "Run now" five times leaves one "no phone number"
     * row for the day rather than five identical ones — the log is for reading,
     * and a repeated non-event is what makes a log unreadable.
     */
    dedupeKey?: string;
    tenantId: string;
    tenantName: string;
    tenantSlug?: string | null;
    status: GraceLogStatus;
    trigger: GraceLogTrigger;
    kind: GraceReminderKind | null;
    phone?: string | null;
    recipientSource?: string | null;
    message?: string | null;
    parts?: number | null;
    provider?: string | null;
    senderId?: string | null;
    messageId?: string | null;
    reason?: string | null;
    errorMessage?: string | null;
    dayIndex?: number | null;
    daysLeft?: number | null;
    expiresAt?: string | null;
    graceEndsAt?: string | null;
    link?: string | null;
    actorEmail?: string | null;
  }) {
    const { dedupeKey, ...fields } = row;
    const payload = {
      ...fields,
      tenantSlug: row.tenantSlug ?? null,
      createdAt: FieldValue.serverTimestamp(),
    };
    if (dedupeKey) {
      await logs().doc(dedupeKey).set(payload);
      return;
    }
    await logs().add(payload);
  },

  /**
   * The console's log. Both branches are SINGLE-FIELD queries and the rest is
   * done in memory, on purpose: pairing `where('tenantId','==')` with
   * `orderBy('createdAt')` needs a composite index deployed before the screen
   * works at all, and this collection is small (one row per store per few days).
   * Same trade as the customer-group member list.
   */
  async listLog(params: { tenantId?: string; status?: GraceLogStatus; limit?: number } = {}) {
    const limit = Math.min(Math.max(params.limit ?? 100, 1), 500);
    const snap = params.tenantId
      ? await logs().where('tenantId', '==', params.tenantId).limit(500).get()
      : await logs().orderBy('createdAt', 'desc').limit(500).get();

    const rows = snap.docs
      .map((d) => {
        const v = d.data() as Record<string, unknown>;
        return {
          ...v,
          id: d.id,
          createdAt: (v.createdAt as Timestamp | undefined)?.toDate?.().toISOString() ?? null,
        } as Record<string, unknown> & { id: string; createdAt: string | null };
      })
      .filter((r) => !params.status || r.status === params.status)
      .sort((a, b) => String(b.createdAt ?? '').localeCompare(String(a.createdAt ?? '')));

    return { rows: rows.slice(0, limit), total: rows.length };
  },

  // ---- sending ------------------------------------------------------------

  /**
   * The platform gateway bundle, with OUR sender id forced in. Throws rather
   * than falling back to the tenant stack: an unconfigured gateway must stop the
   * run loudly, not quietly send from whatever sender happens to be around.
   */
  async platformBundle(senderId: string): Promise<SmsProviderBundle> {
    const sms = await platformConfigService.getSmsConfigRaw();
    if (!sms.isEnabled) throw new AppError(400, 'The platform SMS gateway is switched off.');
    const provider = sms.provider || 'HUBTEL';
    if (provider === 'BMS' && !sms.bmsApiKey) {
      throw new AppError(400, 'BMS is the active provider but has no API key configured.');
    }
    if (provider !== 'BMS' && !(sms.hubtelClientId && sms.hubtelClientSecret)) {
      throw new AppError(400, 'Hubtel is the active provider but has no credentials configured.');
    }
    return {
      provider,
      senderId,
      hubtelClientId: sms.hubtelClientId,
      hubtelClientSecret: sms.hubtelClientSecret,
      bmsApiKey: sms.bmsApiKey,
    };
  },

  /**
   * "Can this gateway actually send?" — a side-effect-free probe, in the same
   * spirit as the payouts "Can this account pay out?" check.
   *
   * It exists because the first real failure here was unreadable: a bare HTTP
   * 401 from mNotify, which could equally have meant a bad API key, an
   * unregistered sender, or a malformed request — and answering the question by
   * sending test messages costs money and still does not say which. mNotify's
   * balance endpoint settles the KEY half for free, so a failure afterwards can
   * only be about the sender or the message.
   *
   * It also reports the sender the gateway has on file for the ACTIVE provider,
   * because the trap this feature walked into is that the platform carries a
   * sender id PER provider — `hirobase` for Hubtel, something else for BMS — and
   * a reminder sender that belongs to the other provider fails at send time.
   */
  async probeGateway() {
    const cfg = await this.getConfig();
    const sms = await platformConfigService.getSmsConfigRaw();
    const provider = sms.provider || 'HUBTEL';
    const registeredSenderId = provider === 'BMS' ? sms.bmsSenderId : sms.hubtelSenderId;

    const base = {
      provider,
      enabled: sms.isEnabled,
      /** What reminders will send AS. */
      senderId: cfg.senderId,
      /** What the active provider has on file — a mismatch is the usual culprit. */
      registeredSenderId,
      senderMatches:
        !!registeredSenderId &&
        registeredSenderId.trim().toLowerCase() === cfg.senderId.trim().toLowerCase(),
    };

    if (!sms.isEnabled) {
      return { ...base, ok: false, reason: 'gateway_disabled', message: 'The platform SMS gateway is switched off (System → Providers).' };
    }
    if (provider !== 'BMS') {
      // Hubtel has no side-effect-free credential endpoint we use, so say that
      // rather than implying the key was verified.
      return {
        ...base,
        ok: !!(sms.hubtelClientId && sms.hubtelClientSecret),
        reason: 'no_probe_available',
        message: sms.hubtelClientId && sms.hubtelClientSecret
          ? 'Hubtel credentials are on file. They cannot be verified without sending a message.'
          : 'Hubtel is the active provider but has no credentials configured.',
      };
    }
    if (!sms.bmsApiKey) {
      return { ...base, ok: false, reason: 'no_key', message: 'BMS is the active provider but has no API key configured.' };
    }

    const probe = await bmsService.checkBalance(sms.bmsApiKey);
    if (!probe.success) {
      return {
        ...base,
        ok: false,
        reason: 'key_rejected',
        message: `The provider rejected the platform API key — ${probe.errorMessage ?? 'no detail given'}. Re-enter it under System → Providers.`,
      };
    }
    return {
      ...base,
      ok: true,
      reason: null,
      balance: probe.balance ?? null,
      message: base.senderMatches
        ? `Key accepted${probe.balance != null ? ` — ${probe.balance} SMS credits` : ''}.`
        : `Key accepted${probe.balance != null ? ` — ${probe.balance} SMS credits` : ''}, but the sender ID "${cfg.senderId}" is not the one this provider has on file ("${registeredSenderId ?? 'none'}"). Register it with the provider, or use theirs.`,
    };
  },

  /** A one-off test to a number of the operator's choosing. Never touches state. */
  async sendTest(phone: string, actorEmail: string | null) {
    const cfg = await this.getConfig();
    const to = normalizeGhanaPhoneToE164(phone);
    if (!to) throw new AppError(400, 'That does not look like a Ghana phone number.');
    const message = renderTemplate(cfg.template, {
      store: 'Test Store',
      plan: 'trial',
      expiry: shortDate(Date.now() - 86_400_000),
      graceEnds: shortDate(Date.now() + 6 * 86_400_000),
      daysLeft: '6',
      amount: money(15000),
      // A sample link, NOT a minted one: a test must not leave a live
      // renewal token behind for a tenant that does not exist.
      link: `${platformAppUrl()}/renew/SAMPLE012345`,
    });
    // Preflight the credentials so a bad key is reported as a bad key, rather
    // than as an unreadable failure after the message has already been paid for.
    const probe = await this.probeGateway();
    if (!probe.ok && probe.reason !== 'no_probe_available') {
      throw new AppError(400, probe.message);
    }

    const bundle = await this.platformBundle(cfg.senderId);
    const result = await smsSender.send(bundle, { to, content: message });
    await this.writeLog({
      tenantId: '__test__',
      tenantName: 'Test message',
      status: result.success ? 'SENT' : 'FAILED',
      trigger: 'TEST',
      kind: null,
      phone: to,
      message,
      parts: calculateSmsParts(message).parts,
      provider: bundle.provider,
      senderId: bundle.senderId,
      messageId: result.messageId ?? null,
      errorMessage: result.success ? null : (result.errorMessage ?? 'Send failed'),
      actorEmail,
    });
    if (!result.success) {
      // The key already probed OK, so a refusal here is about the sender or the
      // message — say so, instead of leaving the operator to guess again.
      const senderHint = probe.senderMatches
        ? ''
        : ` The sender ID "${cfg.senderId}" is not the one ${probe.provider} has on file` +
          `${probe.registeredSenderId ? ` ("${probe.registeredSenderId}")` : ''} — that is the usual cause.`;
      throw new AppError(400, `${result.errorMessage || 'The provider rejected the message.'}${senderHint}`);
    }
    return { message, parts: calculateSmsParts(message).parts, provider: bundle.provider };
  },

  /**
   * Ask the provider what actually happened to a message we sent.
   *
   * `status: SENT` on a log row means the PROVIDER ACCEPTED IT — nothing more.
   * mNotify returns 200 with a campaign id for a message it then fails to
   * deliver (no credit, an unapproved route, a number on DND), so a row that
   * says SENT while the owner's phone stayed silent is not a contradiction; it
   * is the gap between submission and delivery. Recording the first and calling
   * it done is the same false green that once let a payout sweep report success
   * while nobody could be paid.
   *
   * The provider's own delivery report is the only authority, so this fetches it
   * on demand and writes the verdict onto the row.
   */
  async refreshDelivery(logId: string) {
    const ref = logs().doc(logId);
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'That log entry no longer exists.');
    const row = snap.data() as {
      messageId?: string | null;
      provider?: string | null;
      senderId?: string | null;
      status?: string;
    };
    if (!row.messageId) {
      throw new AppError(
        409,
        row.status === 'SENT'
          ? 'The provider accepted this message without returning a reference, so it cannot be traced.'
          : 'This message was never accepted by the provider, so there is no delivery report.',
      );
    }

    const cfg = await this.getConfig();
    const bundle = await this.platformBundle(row.senderId || cfg.senderId);
    const result = await smsSender.checkDeliveryStatus(
      row.provider || bundle.provider,
      row.messageId,
      bundle,
    );
    await ref.set(
      {
        deliveryStatus: result.outcome,
        deliveryError: result.errorMessage ?? null,
        deliveryCheckedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return { deliveryStatus: result.outcome, deliveryError: result.errorMessage ?? null };
  },

  /**
   * Send one tenant's reminder. `force` is the console's "Send now": it skips
   * the cadence but NOT the grace window (a store that is current or already
   * blocked has nothing true to be told) and NOT the per-day claim.
   */
  async runForTenant(
    tenantId: string,
    opts: { force?: boolean; trigger?: GraceLogTrigger; actorEmail?: string | null; nowMs?: number } = {},
  ): Promise<{ status: GraceLogStatus; reason?: string; message?: string }> {
    const nowMs = opts.nowMs ?? Date.now();
    const trigger = opts.trigger ?? 'SWEEP';
    const cfg = await this.getConfig();

    const snap = await tenants().doc(tenantId).get();
    if (!snap.exists) throw new AppError(404, 'Store not found');
    const tenant = snap.data() as TenantSlice;

    const base = {
      tenantId,
      tenantName: tenant.name,
      tenantSlug: tenant.slug ?? null,
      trigger,
      actorEmail: opts.actorEmail ?? null,
    };

    // A store that is not trading is not chased for money.
    if (tenant.isPlatform || tenant.status === 'SUSPENDED' || tenant.status === 'ARCHIVED') {
      return { status: 'SKIPPED', reason: 'tenant_inactive' };
    }

    const state = await this.readState(tenantId);
    const decision = decideGraceReminder(tenant.billing, state, nowMs, cfg.cadenceDays);

    if (!decision.inGrace) {
      // Not in grace is the overwhelmingly common case (most stores are fine) —
      // logging it would bury the rows that matter under thousands of no-ops.
      return { status: 'SKIPPED', reason: decision.skipReason ?? 'not_in_grace' };
    }
    // A silence is not a cadence, so "Send now" must not step over it. The
    // console disables the button; the server refuses anyway, so the only way to
    // text a silenced store is to lift the silence first — which is recorded.
    if (decision.muted) {
      return { status: 'SKIPPED', reason: decision.skipReason ?? 'muted' };
    }
    if (!decision.due && !opts.force) {
      return { status: 'SKIPPED', reason: decision.skipReason ?? 'not_due_yet' };
    }

    const logBase = {
      ...base,
      kind: decision.kind ?? (opts.force ? 'CADENCE' : null),
      dayIndex: decision.dayIndex,
      daysLeft: decision.daysUntilBlocked,
      expiresAt: iso(decision.expiresAtMs),
      graceEndsAt: iso(decision.graceEndsAtMs),
    } as const;

    // A store with no renewal price cannot be paid for — `initRenewal` would
    // refuse the checkout, so the link in the SMS would dead-end. Say so in the
    // log rather than sending a message that cannot be acted on.
    const skipId = (reason: string) =>
      `skip__${tenantId}__${decision.expiresAtMs}__${utcDayKey(nowMs)}__${reason}`;

    const price = tenant.billing?.monthlyPriceCents ?? null;
    if (price == null || price <= 0) {
      await this.writeLog({
        ...logBase,
        dedupeKey: skipId('no_renewal_price'),
        status: 'SKIPPED',
        reason: 'no_renewal_price',
      });
      return { status: 'SKIPPED', reason: 'no_renewal_price' };
    }

    const recipient = await this.resolveRecipient(tenantId, tenant);
    if (!recipient) {
      await this.writeLog({
        ...logBase,
        dedupeKey: skipId('no_phone_number'),
        status: 'SKIPPED',
        reason: 'no_phone_number',
      });
      return { status: 'SKIPPED', reason: 'no_phone_number' };
    }

    const cycleKey = decision.expiresAtMs!;
    if (!(await this.claimToday(tenantId, cycleKey, nowMs))) {
      return { status: 'SKIPPED', reason: 'sent_today' };
    }

    const { url } = await renewalLinkService.urlFor(tenantId);
    const template = decision.kind === 'FINAL' ? cfg.finalTemplate : cfg.template;
    const message = renderTemplate(template, this.varsFor(tenant, decision, url));
    const parts = calculateSmsParts(message).parts;

    let bundle: SmsProviderBundle;
    try {
      bundle = await this.platformBundle(cfg.senderId);
    } catch (err: any) {
      await this.releaseToday(tenantId);
      await this.writeLog({
        ...logBase,
        status: 'FAILED',
        phone: recipient.phone,
        recipientSource: recipient.source,
        message,
        parts,
        link: url,
        reason: 'gateway_unavailable',
        errorMessage: err?.message ?? String(err),
      });
      return { status: 'FAILED', reason: 'gateway_unavailable' };
    }

    const result = await smsSender.send(bundle, { to: recipient.phone, content: message });
    if (!result.success) {
      // Release the day so staff can retry from the console, and leave
      // `lastSentAtMs` untouched so the cadence clock self-heals: the next sweep
      // sees "N days since we last got through", not "we already did day 3".
      await this.releaseToday(tenantId);
      await this.writeLog({
        ...logBase,
        status: 'FAILED',
        phone: recipient.phone,
        recipientSource: recipient.source,
        message,
        parts,
        link: url,
        provider: bundle.provider,
        senderId: bundle.senderId,
        reason: 'provider_rejected',
        errorMessage: result.errorMessage ?? 'Send failed',
      });
      return { status: 'FAILED', reason: 'provider_rejected' };
    }

    await this.markSent(tenantId, cycleKey, nowMs, decision.kind === 'FINAL');
    await this.writeLog({
      ...logBase,
      status: 'SENT',
      phone: recipient.phone,
      recipientSource: recipient.source,
      message,
      parts,
      link: url,
      provider: bundle.provider,
      senderId: bundle.senderId,
      messageId: result.messageId ?? null,
    });
    return { status: 'SENT', message };
  },

  /**
   * The scheduled run: every tenant, once. Mirrors `payoutService.sweepAllDueTenants`
   * — it iterates the tenants collection (this is platform work, outside any
   * tenant chain) and never lets one store's failure end the run.
   */
  async sweep(nowMs: number = Date.now()) {
    const cfg = await this.getConfig();
    const summary = {
      enabled: cfg.enabled,
      processed: 0,
      sent: 0,
      failed: 0,
      skipped: 0,
      inGrace: 0,
      results: [] as Array<{ tenantId: string; status: string; reason?: string }>,
    };
    if (!cfg.enabled) return summary;

    const snap = await tenants().get();
    for (const doc of snap.docs) {
      summary.processed++;
      try {
        const out = await this.runForTenant(doc.id, { trigger: 'SWEEP', nowMs });
        if (out.status === 'SENT') summary.sent++;
        else if (out.status === 'FAILED') summary.failed++;
        else summary.skipped++;
        // Only surface the interesting ones — a healthy platform is mostly
        // "not_expired", and a result list of those tells nobody anything.
        if (out.status !== 'SKIPPED' || !['not_expired', 'not_configured', 'tenant_inactive'].includes(out.reason ?? '')) {
          summary.results.push({ tenantId: doc.id, status: out.status, reason: out.reason });
        }
        if (out.reason !== 'not_expired' && out.reason !== 'not_configured' && out.reason !== 'tenant_inactive') {
          summary.inGrace++;
        }
      } catch (err: any) {
        summary.failed++;
        summary.results.push({ tenantId: doc.id, status: 'FAILED', reason: err?.message ?? String(err) });
        console.error(`[grace-sms] tenant ${doc.id} failed:`, err?.message ?? err);
      }
    }
    return summary;
  },

  /**
   * Every store currently in grace, with what the reminder engine thinks about
   * it — what the console's Reminders tab is actually FOR: seeing that a store
   * will get nothing because nobody ever recorded a phone number.
   */
  async listDueStores(nowMs: number = Date.now()) {
    const cfg = await this.getConfig();
    const snap = await tenants().get();
    const out: Array<Record<string, unknown>> = [];
    for (const doc of snap.docs) {
      const tenant = doc.data() as TenantSlice;
      if (tenant.isPlatform || tenant.status === 'SUSPENDED' || tenant.status === 'ARCHIVED') continue;
      const state = await this.readState(doc.id);
      const decision = decideGraceReminder(tenant.billing, state, nowMs, cfg.cadenceDays);
      if (!decision.inGrace) continue;
      const recipient = await this.resolveRecipient(doc.id, tenant);
      const price = tenant.billing?.monthlyPriceCents ?? null;
      out.push({
        tenantId: doc.id,
        name: tenant.name,
        slug: tenant.slug,
        mode: tenant.billing?.mode ?? null,
        expiresAt: iso(decision.expiresAtMs),
        graceEndsAt: iso(decision.graceEndsAtMs),
        daysLeft: decision.daysUntilBlocked,
        dayIndex: decision.dayIndex,
        due: decision.due,
        kind: decision.kind,
        nextDueAt: iso(decision.nextDueAtMs),
        lastSentAt: iso(state.cycleKey === decision.expiresAtMs ? state.lastSentAtMs : null),
        phone: recipient?.phone ?? null,
        recipientSource: recipient?.source ?? null,
        // The two reasons a store in grace gets nothing, named so staff can fix them.
        blockedBy: !recipient ? 'no_phone_number' : price == null || price <= 0 ? 'no_renewal_price' : null,
        // Staff agreed more time to pay: still chased, but the console says so.
        onExtension: deriveBillingState(tenant.billing ?? null, nowMs).onExtension,
        // ...and the third, which is a CHOICE rather than a gap, so it is
        // reported separately and never dressed up as a problem to fix.
        muted: decision.muted,
        excluded: state.excluded,
        mutedUntil: iso(decision.mutedUntilMs),
        muteReason: state.muteReason,
        mutedBy: state.mutedBy,
      });
    }
    return out.sort((a, b) => Number(a.daysLeft ?? 0) - Number(b.daysLeft ?? 0));
  },
};
