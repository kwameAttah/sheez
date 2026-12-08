import { randomBytes } from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { SmsCampaignStatus, SmsAuditAction } from '../constants/enums.js';
import { getTenantRoot, getTenantId, getTenantSlug, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { toCents, fromCents } from '../lib/money.js';
import { smsWalletService } from './sms-wallet.service.js';
import { smsSegmentService } from './sms-segment.service.js';
import { smsTemplateService } from './sms-template.service.js';
import { smsConfigService } from './sms-config.service.js';
import { smsSender } from './sms-sender.service.js';
import { smsAuditService } from './sms-audit.service.js';
import { settingsService } from './settings.service.js';
import { billingContextService } from './billing-context.service.js';
import { creditWalletService } from './credit-wallet.service.js';
import { billingUnits } from '../lib/message-billing.js';
import { calculateSmsParts } from '../lib/sms-parts.js';
import { normalizeGhanaPhoneToE164 } from '../lib/phone.js';
import { waapiService } from './waapi.service.js';
import {
  warmupDailyCap,
  whatsappSentToday,
  isWithinQuietHours,
  pacingDelayMs,
  failureRatioExceeded,
} from '../lib/whatsapp-guard.js';

/**
 * Appended to marketing campaign messages so recipients can opt out (and so the
 * inbound STOP handler is discoverable). Included in the billed part count.
 */
const OPT_OUT_FOOTER = '\nReply STOP to opt out';

/**
 * SMS campaigns on Firestore (migrated off the per-tenant Postgres schema).
 *
 * Money rules:
 *   - Account balances and totals are stored as integer cents and the wallet
 *     debit/refund is DELEGATED to smsWalletService / creditWalletService
 *     (already Firestore) — this service never mutates a balance directly.
 *   - Campaign/message cost totals are stored in *Cents fields so the
 *     already-Firestore sms-dashboard/sms-wallet services read them unchanged.
 *   - `costPerMessage` is a unit-rate snapshot (GHS, may carry sub-cent
 *     precision) stored as a plain number.
 */

// ─── Collections ──────────────────────────────────────────────────────────
function smsCampaigns() {
  return getTenantRoot().collection('sms_campaigns');
}
function smsMessages() {
  return getTenantRoot().collection('sms_messages');
}
function smsUsageDaily() {
  return getTenantRoot().collection('sms_usage_daily');
}
function customerSegments() {
  return getTenantRoot().collection('customer_segments');
}
function coupons() {
  return getTenantRoot().collection('coupons');
}
function users() {
  return getTenantRoot().collection('users');
}
function smsWalletDoc() {
  return getTenantRoot().collection('sms_wallet').doc('wallet');
}
// Tracked links minted per campaign at send time (one per unique destination URL);
// their click log lives in sms_campaign_clicks. Both drive the campaign report.
function campaignLinks() {
  return getTenantRoot().collection('campaign_links');
}
function smsCampaignClicks() {
  return getTenantRoot().collection('sms_campaign_clicks');
}

// ─── Types ──────────────────────────────────────────────────────────────────
interface SegmentSnapshot {
  id: string;
  name: string;
  type: string;
  customerCount: number;
}
interface CouponSnapshot {
  id: string;
  code: string;
  name: string;
  status: string | null;
}
interface CampaignDoc {
  campaignNumber: string;
  name: string;
  message: string;
  // Delivery channel. Absent on historical campaigns — treat as 'SMS'.
  channel?: 'SMS' | 'WHATSAPP';
  status: SmsCampaignStatus;
  // Anti-ban auto-pause bookkeeping (WhatsApp only): why the guard stopped early.
  pausedReason?: string | null;
  pausedAt?: Timestamp | null;
  scheduledAt: Timestamp | null;
  sentAt: Timestamp | null;
  completedAt: Timestamp | null;
  totalRecipients: number;
  totalSent: number;
  totalDelivered: number;
  totalFailed: number;
  totalClicks?: number;
  estimatedCostCents: number;
  actualCostCents: number;
  estimatedParts?: number;
  costPerMessage: number;
  finalizedAt?: Timestamp | null;
  createdById: string;
  createdByName: string;
  couponId: string | null;
  coupon: CouponSnapshot | null;
  segments: SegmentSnapshot[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}
interface MessageDoc {
  campaignId: string | null;
  customerId: string | null;
  customerName: string | null;
  customerPhone: string | null;
  phone: string;
  message: string;
  status: string;
  // Which provider sent this row (persisted so delivery status is polled via
  // the same one, even if the active provider changed since). Absent on
  // historical rows — treat as HUBTEL.
  provider?: string | null;
  providerMessageId: string | null;
  chargedAmountCents: number | null;
  messageParts: number;
  sentAt: Timestamp | null;
  deliveredAt: Timestamp | null;
  failedAt: Timestamp | null;
  errorMessage: string | null;
  createdAt: Timestamp;
}

// ─── Mappers ─────────────────────────────────────────────────────────────────
function tsToDate(ts: Timestamp | null | undefined): Date | null {
  return ts ? ts.toDate() : null;
}

function campaignToDto(id: string, d: CampaignDoc) {
  return {
    id,
    campaignNumber: d.campaignNumber,
    name: d.name,
    message: d.message,
    channel: d.channel ?? 'SMS',
    status: d.status,
    pausedReason: d.pausedReason ?? null,
    scheduledAt: tsToDate(d.scheduledAt),
    sentAt: tsToDate(d.sentAt),
    completedAt: tsToDate(d.completedAt),
    totalRecipients: d.totalRecipients ?? 0,
    totalSent: d.totalSent ?? 0,
    totalDelivered: d.totalDelivered ?? 0,
    totalFailed: d.totalFailed ?? 0,
    totalClicks: d.totalClicks ?? 0,
    estimatedCost: fromCents(d.estimatedCostCents ?? 0),
    actualCost: fromCents(d.actualCostCents ?? 0),
    costPerMessage: d.costPerMessage ?? 0,
    createdBy: { id: d.createdById, name: d.createdByName ?? '' },
    // Mirror the previous Prisma include shape: segments: [{ segment: {...} }]
    segments: (d.segments ?? []).map((s) => ({
      segment: { id: s.id, name: s.name, type: s.type, customerCount: s.customerCount },
    })),
    coupon: d.coupon ?? null,
    createdAt: tsToDate(d.createdAt),
    updatedAt: tsToDate(d.updatedAt),
  };
}

function messageToDto(id: string, d: MessageDoc) {
  return {
    id,
    campaignId: d.campaignId,
    phone: d.phone,
    message: d.message,
    status: d.status,
    provider: d.provider ?? null,
    providerMessageId: d.providerMessageId,
    chargedAmount: d.chargedAmountCents != null ? fromCents(d.chargedAmountCents) : null,
    messageParts: d.messageParts,
    sentAt: tsToDate(d.sentAt),
    deliveredAt: tsToDate(d.deliveredAt),
    failedAt: tsToDate(d.failedAt),
    errorMessage: d.errorMessage,
    createdAt: tsToDate(d.createdAt),
    customer: d.customerId
      ? { id: d.customerId, name: d.customerName, phone: d.customerPhone }
      : null,
  };
}

// ─── Helpers ─────────────────────────────────────────────────────────────────
async function resolveSegmentSnapshots(segmentIds: string[]): Promise<SegmentSnapshot[]> {
  const out: SegmentSnapshot[] = [];
  for (const id of segmentIds) {
    const doc = await customerSegments().doc(id).get();
    if (!doc.exists) continue;
    const data = doc.data() as { name: string; type: string; customerCount?: number };
    out.push({ id, name: data.name, type: data.type, customerCount: data.customerCount ?? 0 });
  }
  return out;
}

async function resolveCouponSnapshot(couponId: string | null | undefined): Promise<CouponSnapshot | null> {
  if (!couponId) return null;
  const doc = await coupons().doc(couponId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { code?: string; name?: string; status?: string };
  return {
    id: couponId,
    code: data.code ?? '',
    name: data.name ?? '',
    status: data.status ?? null,
  };
}

async function userName(userId: string): Promise<string> {
  const doc = await users().doc(userId).get();
  return doc.exists ? ((doc.data() as { name?: string }).name ?? '') : '';
}

/**
 * Everyone this campaign will text: every opted-in member of its segments,
 * deduped by canonical Ghana number so a contact saved in two formats (0244…
 * and +233244…) is charged and texted once.
 */
async function resolveAudience(
  segments: SegmentSnapshot[],
): Promise<Array<{ id: string; name: string; phone: string }>> {
  const byPhone = new Map<string, { id: string; name: string; phone: string }>();
  for (const seg of segments ?? []) {
    const members = await smsSegmentService.resolveMembers(seg.id);
    for (const m of members) {
      const normalized = normalizeGhanaPhoneToE164(m.phone);
      const key = normalized ?? m.phone.trim();
      if (key && !byPhone.has(key)) {
        byPhone.set(key, { ...m, phone: normalized ?? m.phone });
      }
    }
  }
  return Array.from(byPhone.values());
}

interface PricedMessage {
  recipient: { id: string; name: string; phone: string };
  message: string;
  parts: number;
}

/**
 * The exact message each recipient will receive, and what it will cost.
 *
 * Merge tags are resolved PER RECIPIENT before the parts are counted, because a
 * resolved message is what the carrier actually bills. Counting the raw template
 * instead — which is what this used to do — prices `{{name}}` at 8 characters and
 * then sends "Kwabena Owusu-Ansah", so a message sitting near the 160-character
 * boundary quietly becomes two parts for the half of the audience with long
 * names. The wallet is debited for the estimate up front and the refund is
 * `max(0, estimated - actual)`, so every under-estimate was silently absorbed by
 * the platform — and, worse, the "can my wallet cover this?" answer was wrong in
 * the one direction that matters.
 */
function priceAudience(
  recipients: Array<{ id: string; name: string; phone: string }>,
  template: string,
  storeName: string,
  costPerSms: number,
  footerEnabled: boolean,
  // The sending provider — decides billable units per message (SMS segments vs a
  // flat 1 for WhatsApp). Defaults to a non-WhatsApp provider (SMS segment count).
  provider: string,
  extras?: { orderUrl?: string; couponCode?: string },
): {
  priced: PricedMessage[];
  totalParts: number;
  totalCost: number;
  minParts: number;
  maxParts: number;
} {
  const priced: PricedMessage[] = [];
  let totalParts = 0;
  let minParts = 0;
  let maxParts = 0;

  for (const recipient of recipients) {
    const resolved = smsTemplateService.resolveVariables(
      template,
      recipient,
      storeName,
      extras,
    );
    // The opt-out footer is part of the billed message (and of the estimate).
    const message = footerEnabled ? `${resolved}${OPT_OUT_FOOTER}` : resolved;
    const parts = billingUnits(provider, message);
    priced.push({ recipient, message, parts });

    totalParts += parts;
    // Tracked in a loop rather than Math.min(...arr): a spread over a
    // multi-thousand-recipient audience overflows the call stack.
    if (priced.length === 1 || parts < minParts) minParts = parts;
    if (parts > maxParts) maxParts = parts;
  }

  return { priced, totalParts, totalCost: totalParts * costPerSms, minParts, maxParts };
}

/** Where the storefront lives, for the `{{order_url}}` merge tag. */
function storeOrderUrl(): string {
  const appUrl = getTenantPublicBaseUrl();
  return `${appUrl}/order/${getTenantSlug()}`;
}

/** URL-safe short code for a tracked link. 62^8-ish space → collisions negligible. */
function generateLinkCode(): string {
  return randomBytes(6).toString('base64url').slice(0, 8);
}

/** Matches http(s) URLs in an SMS body (whitespace-delimited). */
const URL_RE = /https?:\/\/[^\s]+/g;

/** Trailing sentence punctuation isn't part of a pasted URL — don't wrap it in. */
function trimUrl(url: string): string {
  return url.replace(/[.,;:!?)\]}'"]+$/, '');
}

/**
 * Rewrite a campaign message so every link it contains — the `{{order_url}}` tag
 * and any literal http(s) URL (pasted links, private pre-order links) — becomes a
 * tracked `/api/r/{code}` redirect. Mints one `campaign_links` doc per unique
 * destination (the URLs are identical for every recipient, so tracking is
 * per-campaign). Returns the rewritten template + the tracked order-url to feed
 * into `resolveVariables`. The rewritten text is what gets priced AND sent, so
 * billing stays exact (parts are counted on the final message).
 */
async function buildTrackedMessage(
  campaignId: string,
  message: string,
  rawOrderUrl: string,
): Promise<{ message: string; orderUrl: string }> {
  const base = getTenantPublicBaseUrl();
  const cache = new Map<string, string>();

  const trackedFor = async (destination: string): Promise<string> => {
    const hit = cache.get(destination);
    if (hit) return hit;
    const code = generateLinkCode();
    await campaignLinks().doc().set({
      campaignId,
      destinationUrl: destination,
      code,
      clickCount: 0,
      createdAt: FieldValue.serverTimestamp(),
    });
    const tracked = `${base}/api/r/${code}`;
    cache.set(destination, tracked);
    return tracked;
  };

  // Literal URLs in the body. Replace longest-first so a URL that is a prefix of
  // another isn't corrupted.
  let rewritten = message;
  const literals = [...new Set([...message.matchAll(URL_RE)].map((m) => trimUrl(m[0])))].sort(
    (a, b) => b.length - a.length,
  );
  for (const url of literals) {
    const tracked = await trackedFor(url);
    rewritten = rewritten.split(url).join(tracked);
  }

  // The {{order_url}} tag resolves via resolveVariables later — hand it a tracked
  // link only when the message actually uses it.
  const orderUrl = message.includes('{{order_url}}') ? await trackedFor(rawOrderUrl) : rawOrderUrl;

  return { message: rewritten, orderUrl };
}

/**
 * The authoritative pre-send bill: who it reaches, how many parts that really
 * costs, and whether the wallet covers it. Shared by the composer's live preview
 * (an unsaved draft), the saved-campaign preview, and `send()` itself — so what
 * the shop owner was quoted and what the wallet is actually debited cannot drift
 * apart.
 */
async function computeCampaignCost(input: {
  message: string;
  segments: SegmentSnapshot[];
  couponCode?: string;
  channel?: 'SMS' | 'WHATSAPP';
}) {
  const channel = input.channel ?? 'SMS';
  const config = await smsConfigService.getSendConfigForChannel(channel);
  const costPerSms = Number(config.resellPrice) || 0;
  // WhatsApp carries its own inbound-STOP opt-out; the SMS "Reply STOP" footer is
  // never appended (and never billed) on that channel.
  const footerEnabled =
    channel !== 'WHATSAPP' &&
    (config as { smsOptOutFooterEnabled?: boolean }).smsOptOutFooterEnabled !== false;

  const [recipients, store, wallet] = await Promise.all([
    resolveAudience(input.segments),
    settingsService.get(),
    smsWalletService.getBalance(),
  ]);

  const { totalParts, totalCost, minParts, maxParts } = priceAudience(
    recipients,
    input.message,
    store.name || 'Foodbase',
    costPerSms,
    footerEnabled,
    config.provider,
    { orderUrl: storeOrderUrl(), couponCode: input.couponCode },
  );

  const walletBalance = Number(wallet.balance);
  // Encoding/length of the template itself, for the composer's character counter.
  const templateInfo = calculateSmsParts(
    footerEnabled ? `${input.message}${OPT_OUT_FOOTER}` : input.message,
  );

  return {
    recipientCount: recipients.length,
    costPerMessage: costPerSms,
    costPerSms,
    // Once merge tags are resolved, parts vary per recipient — so report the real
    // range and the exact total instead of one number that is wrong for most of
    // the audience. `estimatedPartsPerRecipient` stays as the worst case for the
    // older callers that still read it.
    estimatedPartsPerRecipient: maxParts,
    minPartsPerRecipient: minParts,
    maxPartsPerRecipient: maxParts,
    totalParts,
    costPerRecipient: costPerSms * maxParts,
    encoding: templateInfo.encoding,
    charCount: templateInfo.charCount,
    totalCost,
    walletBalance,
    balanceAfter: walletBalance - totalCost,
    hasSufficientBalance: walletBalance >= totalCost,
    deficit: walletBalance < totalCost ? totalCost - walletBalance : 0,
    optOutFooter: footerEnabled,
    smsEnabled: config.isEnabled,
  };
}

async function generateCampaignNumber(): Promise<string> {
  const dateStr = new Date().toISOString().slice(0, 10).replace(/-/g, '');
  const prefix = `SMS-${dateStr}-`;
  const snap = await smsCampaigns()
    .where('campaignNumber', '>=', prefix)
    .where('campaignNumber', '<', prefix + '')
    .orderBy('campaignNumber', 'desc')
    .limit(1)
    .get();

  let seq = 1;
  if (!snap.empty) {
    const last = (snap.docs[0].data() as CampaignDoc).campaignNumber;
    seq = (parseInt(last.split('-').pop() || '0', 10) || 0) + 1;
  }
  return `${prefix}${String(seq).padStart(4, '0')}`;
}

export const smsCampaignService = {
  async list(params: {
    page?: number;
    limit?: number;
    status?: SmsCampaignStatus;
    startDate?: string;
    endDate?: string;
  }) {
    const { page = 1, limit = 20, status, startDate, endDate } = params;

    // Fetch ordered, filter in memory (avoids composite-index requirements;
    // campaign volume per tenant is modest).
    const snap = await smsCampaigns().orderBy('createdAt', 'desc').get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as CampaignDoc }));

    if (status) rows = rows.filter((r) => r.data.status === status);
    if (startDate) {
      const from = new Date(startDate).getTime();
      rows = rows.filter((r) => (r.data.createdAt?.toMillis() ?? 0) >= from);
    }
    if (endDate) {
      const to = new Date(endDate).getTime();
      rows = rows.filter((r) => (r.data.createdAt?.toMillis() ?? 0) <= to);
    }

    const total = rows.length;
    const start = (page - 1) * limit;
    const pageRows = rows.slice(start, start + limit);

    return {
      data: pageRows.map((r) => campaignToDto(r.id, r.data)),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await smsCampaigns().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    return campaignToDto(doc.id, doc.data() as CampaignDoc);
  },

  async create(
    input: {
      name: string;
      message: string;
      segmentIds: string[];
      scheduledAt?: string;
      couponId?: string;
      channel?: 'SMS' | 'WHATSAPP';
    },
    userId: string,
    ipAddress?: string,
  ) {
    // A campaign created WITH a send time is scheduled, not a draft. It used to be
    // written as DRAFT with `scheduledAt` set — and processScheduled() only picks
    // up status == 'SCHEDULED', so scheduling one at creation time silently
    // guaranteed it would never send.
    let scheduledAt: Date | null = null;
    if (input.scheduledAt) {
      scheduledAt = new Date(input.scheduledAt);
      if (Number.isNaN(scheduledAt.getTime())) {
        throw new AppError(400, 'Invalid scheduled time');
      }
      if (scheduledAt <= new Date()) {
        throw new AppError(400, 'Scheduled time must be in the future');
      }
    }

    const campaignNumber = await generateCampaignNumber();
    const [segments, coupon, createdByName] = await Promise.all([
      resolveSegmentSnapshots(input.segmentIds),
      resolveCouponSnapshot(input.couponId),
      userName(userId),
    ]);

    const now = FieldValue.serverTimestamp();
    const ref = smsCampaigns().doc();
    await ref.set({
      campaignNumber,
      name: input.name,
      message: input.message,
      channel: input.channel ?? 'SMS',
      status: scheduledAt ? 'SCHEDULED' : 'DRAFT',
      pausedReason: null,
      pausedAt: null,
      scheduledAt: scheduledAt ? Timestamp.fromDate(scheduledAt) : null,
      sentAt: null,
      completedAt: null,
      totalRecipients: 0,
      totalSent: 0,
      totalDelivered: 0,
      totalFailed: 0,
      estimatedCostCents: 0,
      actualCostCents: 0,
      costPerMessage: 0,
      createdById: userId,
      createdByName,
      couponId: input.couponId ?? null,
      coupon,
      segments,
      createdAt: now,
      updatedAt: now,
    });

    await smsAuditService.log({
      action: 'CAMPAIGN_CREATED',
      entityType: 'SmsCampaign',
      entityId: ref.id,
      details: {
        campaignNumber,
        name: input.name,
        segmentIds: input.segmentIds,
        ...(scheduledAt ? { scheduledAt: scheduledAt.toISOString() } : {}),
      },
      userId,
      ipAddress,
    });

    const after = await ref.get();
    return campaignToDto(ref.id, after.data() as CampaignDoc);
  },

  async update(
    id: string,
    input: {
      name?: string;
      message?: string;
      segmentIds?: string[];
      scheduledAt?: string | null;
      couponId?: string | null;
      channel?: 'SMS' | 'WHATSAPP';
    },
  ) {
    const ref = smsCampaigns().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;
    if (campaign.status !== 'DRAFT') {
      throw new AppError(400, 'Can only update draft campaigns');
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name;
    if (input.message !== undefined) patch.message = input.message;
    if (input.channel !== undefined) patch.channel = input.channel;
    if (input.scheduledAt !== undefined) {
      patch.scheduledAt = input.scheduledAt ? Timestamp.fromDate(new Date(input.scheduledAt)) : null;
    }
    if (input.couponId !== undefined) {
      patch.couponId = input.couponId || null;
      patch.coupon = await resolveCouponSnapshot(input.couponId);
    }
    if (input.segmentIds) {
      patch.segments = await resolveSegmentSnapshots(input.segmentIds);
    }

    await ref.set(patch, { merge: true });
    const after = await ref.get();
    return campaignToDto(id, after.data() as CampaignDoc);
  },

  async delete(id: string, userId: string, ipAddress?: string) {
    const ref = smsCampaigns().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;

    // Only campaigns that never went out can be deleted. SENDING is in-flight
    // (the wallet is already debited and the finalize/refund is still pending);
    // COMPLETED/FAILED own a trail of `sms_messages` that the dashboard's
    // month-to-date "sent / spend / delivery rate" reads live, so removing them
    // would silently rewrite reported usage. DRAFT/SCHEDULED/CANCELLED have no
    // messages, so the delete is clean — cancel a sent-or-sending one instead.
    if (
      campaign.status !== 'DRAFT' &&
      campaign.status !== 'SCHEDULED' &&
      campaign.status !== 'CANCELLED'
    ) {
      throw new AppError(400, 'Only draft, scheduled or cancelled campaigns can be deleted');
    }

    await ref.delete();

    await smsAuditService.log({
      // CAMPAIGN_DELETED isn't in the Prisma SmsAuditAction enum (logged as a
      // string in Firestore); cast keeps the existing behaviour, types clean —
      // same as CAMPAIGN_SCHEDULED above.
      action: 'CAMPAIGN_DELETED' as SmsAuditAction,
      entityType: 'SmsCampaign',
      entityId: id,
      details: {
        campaignNumber: campaign.campaignNumber,
        name: campaign.name,
        previousStatus: campaign.status,
      },
      userId,
      ipAddress,
    });

    return { message: 'Campaign deleted' };
  },

  /**
   * Duplicate a campaign into a fresh DRAFT — same name (suffixed " (copy)"),
   * message, segments and coupon, but a new campaign number, reset counters and
   * no send time. Works for ANY source status (re-run a sent campaign, or fork a
   * draft); delegating to create() re-resolves the segment/coupon snapshots so
   * the copy reflects current audiences, and the copy always starts as an
   * editable draft.
   */
  async duplicate(id: string, userId: string, ipAddress?: string) {
    const doc = await smsCampaigns().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const source = doc.data() as CampaignDoc;
    return this.create(
      {
        name: `${source.name} (copy)`,
        message: source.message,
        segmentIds: (source.segments ?? []).map((s) => s.id),
        couponId: source.couponId ?? undefined,
      },
      userId,
      ipAddress,
    );
  },

  /** Pre-send bill for a SAVED campaign. */
  async costPreview(id: string) {
    const doc = await smsCampaigns().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;

    return computeCampaignCost({
      message: campaign.message,
      segments: campaign.segments ?? [],
      couponCode: campaign.coupon?.code || undefined,
      channel: campaign.channel ?? 'SMS',
    });
  },

  /**
   * Per-campaign link-click report: how many clicks the campaign's tracked links
   * got, from where (country), and on what device. `hasLinks` distinguishes a
   * campaign that had no tracked links (older sends, or a link-free message) from
   * one that simply got zero clicks. Country codes are mapped to names for display.
   */
  async getClickReport(campaignId: string) {
    const [linksSnap, clicksSnap] = await Promise.all([
      campaignLinks().where('campaignId', '==', campaignId).get(),
      smsCampaignClicks().where('campaignId', '==', campaignId).get(),
    ]);

    const regionNames = new Intl.DisplayNames(['en'], { type: 'region' });
    const countryName = (iso: string | null | undefined): string => {
      if (!iso) return 'Unknown';
      try {
        return regionNames.of(iso) ?? iso;
      } catch {
        return iso;
      }
    };

    const byCountry = new Map<string, number>();
    const byDevice = new Map<string, number>();
    const unique = new Set<string>();
    let totalClicks = 0;
    for (const d of clicksSnap.docs) {
      const c = d.data() as {
        country?: string | null;
        deviceType?: string | null;
        visitorHash?: string;
      };
      totalClicks++;
      if (c.visitorHash) unique.add(c.visitorHash);
      const country = countryName(c.country);
      byCountry.set(country, (byCountry.get(country) ?? 0) + 1);
      const device = c.deviceType || 'unknown';
      byDevice.set(device, (byDevice.get(device) ?? 0) + 1);
    }

    const byLink = linksSnap.docs
      .map((d) => {
        const data = d.data() as { destinationUrl: string; clickCount?: number };
        return { destinationUrl: data.destinationUrl, clicks: data.clickCount ?? 0 };
      })
      .sort((a, b) => b.clicks - a.clicks);

    return {
      hasLinks: linksSnap.size > 0,
      totalClicks,
      uniqueClicks: unique.size,
      byCountry: Array.from(byCountry.entries())
        .sort((a, b) => b[1] - a[1])
        .map(([country, count]) => ({ country, count })),
      byDevice: Array.from(byDevice.entries())
        .sort((a, b) => b[1] - a[1])
        .map(([device, count]) => ({ device, count })),
      byLink,
    };
  },

  /**
   * Pre-send bill for an UNSAVED draft, so the composer can price a campaign
   * while it is being typed. Same numbers as costPreview/send — it just takes the
   * message and segments directly instead of loading a campaign that does not
   * exist yet.
   */
  async previewDraft(input: {
    message: string;
    segmentIds: string[];
    couponId?: string;
    channel?: 'SMS' | 'WHATSAPP';
  }) {
    const [segments, coupon] = await Promise.all([
      resolveSegmentSnapshots(input.segmentIds),
      resolveCouponSnapshot(input.couponId),
    ]);

    return computeCampaignCost({
      message: input.message,
      segments,
      couponCode: coupon?.code || undefined,
      channel: input.channel ?? 'SMS',
    });
  },

  async send(id: string, userId: string, ipAddress?: string) {
    const ref = smsCampaigns().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;

    if (campaign.status !== 'DRAFT' && campaign.status !== 'SCHEDULED') {
      throw new AppError(400, 'Campaign is not in a sendable state');
    }

    const channel = campaign.channel ?? 'SMS';
    const isWhatsapp = channel === 'WHATSAPP';
    const config = await smsConfigService.getSendConfigForChannel(channel);
    if (!config.isEnabled) {
      throw new AppError(400, isWhatsapp ? 'WhatsApp is not enabled for this store' : 'SMS is not enabled');
    }
    if (!config.providerReady || !config.senderId) {
      throw new AppError(
        400,
        isWhatsapp
          ? 'No WhatsApp number is connected. Connect one in Messaging settings first.'
          : 'SMS credentials are not configured',
      );
    }

    // ── Anti-ban guards (WhatsApp only) — enforced BEFORE billing so no money
    // moves when we refuse or trim. See lib/whatsapp-guard.ts. ──────────────────
    let whatsappCap = 0;
    let whatsappRemaining = Number.POSITIVE_INFINITY;
    if (isWhatsapp) {
      const guard = await smsConfigService.getWhatsappGuardContext();
      const now = new Date();
      // Quiet hours: refuse now rather than blast at 3am (looks like abuse).
      if (!isWithinQuietHours(guard.quietHours, now)) {
        const q = guard.quietHours ?? { start: 8, end: 20 };
        throw new AppError(
          400,
          `Outside WhatsApp sending hours (${String(q.start).padStart(2, '0')}:00–${String(q.end).padStart(2, '0')}:00). Try again during that window.`,
        );
      }
      // Warm-up ramp: cap daily WhatsApp volume by how long the number has been
      // connected, so a fresh number can't blast its way to a ban.
      const connectedAt = guard.connectedAt ? guard.connectedAt.toDate() : null;
      whatsappCap = warmupDailyCap(connectedAt, guard.dailyCapOverride, now);
      const alreadySent = await whatsappSentToday(now);
      whatsappRemaining = Math.max(0, whatsappCap - alreadySent);
      if (whatsappRemaining <= 0) {
        throw new AppError(
          400,
          `Today's WhatsApp limit of ${whatsappCap} is already used up (warm-up in progress). Try again tomorrow or send fewer.`,
        );
      }
    }

    // Daily/monthly quota (mirror sms-dashboard's createdAt + non-QUEUED query).
    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const startOfMonth = new Date(today.getFullYear(), today.getMonth(), 1);
    const [dailySnap, monthlySnap] = await Promise.all([
      smsMessages()
        .where('createdAt', '>=', Timestamp.fromDate(today))
        .where('status', '!=', 'QUEUED')
        .get(),
      smsMessages()
        .where('createdAt', '>=', Timestamp.fromDate(startOfMonth))
        .where('status', '!=', 'QUEUED')
        .get(),
    ]);
    const dailyCount = dailySnap.size;
    const monthlyCount = monthlySnap.size;

    let recipients = await resolveAudience(campaign.segments ?? []);
    if (recipients.length === 0) throw new AppError(400, 'No recipients found for this campaign');
    // WhatsApp: trim to today's warm-up allowance (the rest is simply not sent /
    // charged) and log what was dropped so it's never a silent truncation.
    let deferredForWarmup = 0;
    if (isWhatsapp && recipients.length > whatsappRemaining) {
      deferredForWarmup = recipients.length - whatsappRemaining;
      recipients = recipients.slice(0, whatsappRemaining);
      console.warn(
        `[whatsapp-guard] Campaign ${campaign.campaignNumber}: warm-up cap ${whatsappCap}/day — sending ${recipients.length}, deferring ${deferredForWarmup} to a later day.`,
      );
    }
    const recipientCount = recipients.length;
    // SMS carrier daily/monthly quotas don't apply to WhatsApp (the warm-up cap
    // governs that channel).
    if (!isWhatsapp) {
      if (dailyCount + recipientCount > config.dailySendLimit) {
        throw new AppError(400, `Daily send limit (${config.dailySendLimit}) would be exceeded`);
      }
      if (monthlyCount + recipientCount > config.monthlySendLimit) {
        throw new AppError(400, `Monthly send limit (${config.monthlySendLimit}) would be exceeded`);
      }
    }

    const costPerSms = Number(config.resellPrice) || 0;
    // WhatsApp has no SMS "Reply STOP" footer (its opt-out is inbound STOP + app-side).
    const footerEnabled =
      !isWhatsapp &&
      (config as { smsOptOutFooterEnabled?: boolean }).smsOptOutFooterEnabled !== false;

    const store = await settingsService.get();
    const storeName = store.name || 'Foodbase';
    const couponCode = campaign.coupon?.code || undefined;

    // Swap every link (the {{order_url}} tag + any literal URL) for a tracked
    // /api/r/{code} redirect so the report can count clicks. Done BEFORE pricing so
    // the tracked text is what is priced and sent — billing stays exact.
    const { message: trackedMessage, orderUrl: trackedOrderUrl } = await buildTrackedMessage(
      id,
      campaign.message,
      storeOrderUrl(),
    );

    // Price the audience message-by-message with merge tags resolved, and send
    // exactly what was priced. This is the same call the composer's preview made,
    // so the shop owner is debited the figure they were quoted — not a count of
    // the raw template, which under-bills every recipient whose name pushes the
    // message over a part boundary.
    const { priced, totalParts, totalCost } = priceAudience(
      recipients,
      trackedMessage,
      storeName,
      costPerSms,
      footerEnabled,
      config.provider,
      { orderUrl: trackedOrderUrl, couponCode },
    );
    const estimatedCost = totalCost;
    const chargeNote = `${recipientCount} recipients, ${totalParts} parts`;

    // Charge: CREDIT tenants use the credit wallet, others the SMS wallet.
    const tenantId = getTenantId();
    const billingModel = await billingContextService.getBillingModel(tenantId);
    if (billingModel === 'CREDIT') {
      const creditCostPerMsg = await creditWalletService.getFeatureCost('SMS_SEND');
      const totalCreditCost = totalParts * creditCostPerMsg;
      await creditWalletService.debit({
        featureType: 'SMS_SEND',
        amount: totalCreditCost,
        description: `Campaign: ${campaign.campaignNumber} - ${campaign.name} (${chargeNote})`,
        featureEntityId: id,
        userId,
      });
    } else {
      await smsWalletService.debit({
        amount: estimatedCost,
        description: `Campaign: ${campaign.campaignNumber} - ${campaign.name} (${chargeNote})`,
        campaignId: id,
        userId,
      });
    }

    await ref.set(
      {
        status: 'SENDING',
        totalRecipients: recipientCount,
        estimatedCostCents: toCents(estimatedCost),
        estimatedParts: totalParts,
        costPerMessage: costPerSms,
        finalizedAt: null,
        sentAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    await smsAuditService.log({
      action: 'CAMPAIGN_SENT',
      entityType: 'SmsCampaign',
      entityId: id,
      details: { recipientCount, totalParts, estimatedCost },
      userId,
      ipAddress,
    });

    // WhatsApp always sends through the guard-driven, paced sender (one message
    // every 3–8s), so it is fire-and-forget regardless of size; finalize/refund
    // runs at the end (and on early auto-pause). SMS keeps the batch path.
    if (isWhatsapp) {
      this._sendWhatsappBatch(id, priced, config, costPerSms).catch((err) =>
        console.error(`WhatsApp campaign ${campaign.campaignNumber} send error:`, err),
      );
      return {
        message: 'WhatsApp campaign is being sent',
        recipientCount,
        estimatedCost,
        ...(deferredForWarmup > 0 ? { deferredForWarmup } : {}),
      };
    }

    // Small SMS campaigns send synchronously so the finalize/refund runs reliably
    // within the request (Cloud Run throttles CPU after the response). Large
    // ones go async and are backstopped by the reconcile sweeper.
    const SYNC_CAP = Number(process.env.SMS_SYNC_SEND_CAP || 300);
    if (priced.length <= SYNC_CAP) {
      await this._sendBatch(id, priced, config, costPerSms);
    } else {
      this._sendBatch(id, priced, config, costPerSms).catch((err) =>
        console.error(`Campaign ${campaign.campaignNumber} batch send error:`, err),
      );
    }

    return { message: 'Campaign is being sent', recipientCount, estimatedCost };
  },

  /**
   * Guard-driven WhatsApp campaign sender. Unlike the parallel SMS batcher, this
   * sends ONE message at a time with a randomized 3–8s gap (human-like pacing),
   * skips numbers not on WhatsApp, and auto-pauses on a failure/block spike or a
   * dropped session — all to keep the shop's unofficial number from being banned.
   * Any message it does NOT send is refunded by `_finalizeCampaign` (estimated
   * minus actual), so stopping early is always money-safe.
   */
  async _sendWhatsappBatch(
    campaignId: string,
    priced: PricedMessage[],
    config: any,
    costPerSms: number,
  ) {
    const guardCtx = await smsConfigService.getWhatsappGuardContext();
    let sent = 0;
    let failed = 0;
    let pausedReason: string | null = null;

    // Re-check the session every so often — a dropped session sending blindly
    // looks like abuse.
    const STATUS_RECHECK_EVERY = 25;

    for (let i = 0; i < priced.length; i++) {
      // Stop if a reconcile sweeper already finalized this campaign.
      const cur = await smsCampaigns().doc(campaignId).get();
      if ((cur.data() as CampaignDoc | undefined)?.finalizedAt) {
        console.warn(`WhatsApp campaign ${campaignId} finalized externally; stopping at ${i}.`);
        return;
      }

      // Circuit-breaker: too many failures/blocks → stop before a ban.
      if (failureRatioExceeded(sent, failed, guardCtx.maxFailureRatePercent)) {
        pausedReason = 'failure_ratio';
        console.error(
          `[whatsapp-guard] Campaign ${campaignId} auto-paused: failure ratio too high (${failed}/${sent + failed}).`,
        );
        break;
      }

      // Periodic session-health check.
      if (i > 0 && i % STATUS_RECHECK_EVERY === 0 && guardCtx.apiToken && guardCtx.instanceId) {
        const status = await waapiService.getStatus(guardCtx.apiToken, guardCtx.instanceId);
        if (status.success && !status.connected) {
          pausedReason = 'disconnected';
          await smsConfigService.applyWaapiStatusByInstanceId(guardCtx.instanceId, { connected: false });
          console.error(`[whatsapp-guard] Campaign ${campaignId} auto-paused: number disconnected.`);
          break;
        }
      }

      const { recipient, message, parts } = priced[i];
      const msgRef = smsMessages().doc();
      await msgRef.set({
        campaignId,
        customerId: recipient.id,
        customerName: recipient.name ?? null,
        customerPhone: recipient.phone ?? null,
        phone: recipient.phone,
        message,
        status: 'QUEUED',
        provider: config.provider,
        providerMessageId: null,
        chargedAmountCents: toCents(costPerSms * parts),
        messageParts: parts,
        sentAt: null,
        deliveredAt: null,
        failedAt: null,
        errorMessage: null,
        createdAt: FieldValue.serverTimestamp(),
      });

      // Skip numbers not on WhatsApp — sending to them bounces and hurts the
      // number's reputation. An unknown (probe failure) is given the benefit of
      // the doubt and sent.
      let registered: boolean | undefined = true;
      if (guardCtx.apiToken && guardCtx.instanceId) {
        registered = await waapiService.isRegistered(guardCtx.apiToken, guardCtx.instanceId, recipient.phone);
      }
      if (registered === false) {
        await msgRef.set(
          { status: 'FAILED', errorMessage: 'Not on WhatsApp', failedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
        failed++;
        continue; // no pacing delay for a skip
      }

      const result = await smsSender.send(config, { to: recipient.phone, content: message });
      if (result.success) {
        await msgRef.set(
          { status: 'SENT', providerMessageId: result.messageId ?? null, sentAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
        sent++;
      } else {
        await msgRef.set(
          { status: 'FAILED', errorMessage: result.errorMessage ?? null, failedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
        failed++;
      }

      // Human-like pacing between real sends (skip after the last one).
      if (i < priced.length - 1) {
        await new Promise((r) => setTimeout(r, pacingDelayMs()));
      }
    }

    if (pausedReason) {
      await smsCampaigns()
        .doc(campaignId)
        .set(
          { pausedReason, pausedAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
    }

    // Finalize from the per-message ledger — refunds every unsent/skipped/paused
    // message automatically (estimated parts minus actually-charged parts).
    await this._finalizeCampaign(campaignId);
  },

  /**
   * Send the already-priced messages. Takes the exact text and part count that
   * `send()` charged for, rather than re-deriving them, so the per-message ledger
   * (which `_finalizeCampaign` refunds from) can never disagree with the debit.
   */
  async _sendBatch(
    campaignId: string,
    priced: PricedMessage[],
    config: any,
    costPerSms: number,
  ) {
    const BATCH_SIZE = 50;
    const DELAY_MS = 100;

    for (let i = 0; i < priced.length; i += BATCH_SIZE) {
      // Stop if a reconcile sweeper already finalized this campaign, so we never
      // keep sending after a refund has been applied.
      if (i > 0) {
        const cur = await smsCampaigns().doc(campaignId).get();
        if ((cur.data() as CampaignDoc | undefined)?.finalizedAt) {
          console.warn(`Campaign ${campaignId} finalized externally; stopping batch at ${i}.`);
          return;
        }
      }
      const batch = priced.slice(i, i + BATCH_SIZE);
      const promises = batch.map(async ({ recipient, message, parts }) => {
        const msgRef = smsMessages().doc();
        await msgRef.set({
          campaignId,
          customerId: recipient.id,
          customerName: recipient.name ?? null,
          customerPhone: recipient.phone ?? null,
          phone: recipient.phone,
          message,
          status: 'QUEUED',
          provider: config.provider,
          providerMessageId: null,
          chargedAmountCents: toCents(costPerSms * parts),
          messageParts: parts,
          sentAt: null,
          deliveredAt: null,
          failedAt: null,
          errorMessage: null,
          createdAt: FieldValue.serverTimestamp(),
        });

        const result = await smsSender.send(config, {
          to: recipient.phone,
          content: message,
        });

        if (result.success) {
          await msgRef.set(
            { status: 'SENT', providerMessageId: result.messageId ?? null, sentAt: FieldValue.serverTimestamp() },
            { merge: true },
          );
        } else {
          await msgRef.set(
            { status: 'FAILED', failedAt: FieldValue.serverTimestamp(), errorMessage: result.errorMessage ?? null },
            { merge: true },
          );
        }
      });
      await Promise.allSettled(promises);
      if (i + BATCH_SIZE < priced.length) {
        await new Promise((r) => setTimeout(r, DELAY_MS));
      }
    }

    // Finalize from the immutable per-message ledger (idempotent + crash-safe).
    await this._finalizeCampaign(campaignId);
  },

  /**
   * Finalize a campaign from its per-message ledger: set COMPLETED/FAILED +
   * actual cost, bump the wallet message counter, refund the unsent/over-
   * estimated remainder, and roll up daily usage. Idempotent via the campaign's
   * `finalizedAt` claim, so the in-request finisher and the reconcile sweeper can
   * both call it without ever double-refunding. QUEUED orphans (from a batch
   * that died mid-run) count as unsent and are refunded.
   */
  async _finalizeCampaign(campaignId: string) {
    const campaignRef = smsCampaigns().doc(campaignId);
    const snap0 = await campaignRef.get();
    if (!snap0.exists) return;
    const campaign = snap0.data() as CampaignDoc;
    if (campaign.finalizedAt) return;

    const msgSnap = await smsMessages().where('campaignId', '==', campaignId).get();
    let totalSent = 0;
    let totalFailed = 0;
    let totalPartsCharged = 0;
    for (const m of msgSnap.docs) {
      const md = m.data() as MessageDoc;
      if (md.status === 'SENT' || md.status === 'DELIVERED') {
        totalSent++;
        totalPartsCharged += md.messageParts || 0;
      } else {
        totalFailed++;
      }
    }

    const costPerSms = Number(campaign.costPerMessage) || 0;
    const actualCost = totalPartsCharged * costPerSms;
    const actualCostCents = toCents(actualCost);
    const estimatedParts = campaign.estimatedParts ?? 0;
    const estimatedCostCents = campaign.estimatedCostCents ?? 0;

    // Claim finalize atomically — only the winner applies the refund.
    const claimed = await campaignRef.firestore.runTransaction(async (t) => {
      const s = await t.get(campaignRef);
      if (!s.exists || (s.data() as CampaignDoc).finalizedAt) return false;
      t.update(campaignRef, {
        status: totalSent === 0 ? 'FAILED' : 'COMPLETED',
        totalSent,
        totalFailed,
        actualCostCents,
        completedAt: FieldValue.serverTimestamp(),
        finalizedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
    if (!claimed) return;

    // Wallet message counter.
    await smsWalletDoc().set(
      { totalMessages: FieldValue.increment(totalSent), updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    // Refund the parts charged up-front but never sent.
    const billingModel = await billingContextService.getBillingModel(getTenantId());
    if (billingModel === 'CREDIT') {
      const refundParts = Math.max(0, estimatedParts - totalPartsCharged);
      if (refundParts > 0) {
        const creditCostPerMsg = await creditWalletService.getFeatureCost('SMS_SEND');
        const creditRefund = refundParts * creditCostPerMsg;
        if (creditRefund > 0) {
          await creditWalletService.refund({
            featureType: 'SMS_SEND',
            amount: creditRefund,
            description: `Refund for campaign ${campaign.campaignNumber}: ${totalFailed} unsent, ${refundParts} part(s)`,
            featureEntityId: campaignId,
            userId: campaign.createdById,
          });
        }
      }
    } else {
      const refundCents = Math.max(0, estimatedCostCents - actualCostCents);
      if (refundCents > 0) {
        await smsWalletService.refund({
          amount: fromCents(refundCents),
          description: `Refund for campaign ${campaign.campaignNumber}: ${totalFailed} unsent message(s)`,
          campaignId,
          userId: campaign.createdById,
        });
      }
    }

    // Daily usage rollup (doc id = dateKey; shape matches sms-dashboard).
    const todayDate = new Date();
    todayDate.setHours(0, 0, 0, 0);
    const dateKey = todayDate.toISOString().slice(0, 10);
    await smsUsageDaily().doc(dateKey).set(
      {
        date: Timestamp.fromDate(todayDate),
        dateKey,
        messagesSent: FieldValue.increment(totalSent),
        messagesFailed: FieldValue.increment(totalFailed),
        totalCostCents: FieldValue.increment(actualCostCents),
      },
      { merge: true },
    );
  },

  /**
   * Backstop for campaigns whose async batch died (e.g. Cloud Run recycled the
   * instance): finalize any still stuck in SENDING past `maxAgeMinutes`,
   * refunding the unsent remainder. Idempotent (see _finalizeCampaign). Invoked
   * by the /reconcile-stuck cron, per tenant.
   */
  async reconcileStuck(maxAgeMinutes = 15) {
    const cutoffMs = Date.now() - maxAgeMinutes * 60 * 1000;
    const snap = await smsCampaigns().where('status', '==', 'SENDING').get();
    const stuck = snap.docs.filter((d) => {
      const c = d.data() as CampaignDoc;
      if (c.finalizedAt) return false;
      const sentMs = c.sentAt?.toMillis() ?? 0;
      return sentMs > 0 && sentMs <= cutoffMs;
    });
    let reconciled = 0;
    for (const d of stuck) {
      try {
        await this._finalizeCampaign(d.id);
        reconciled++;
      } catch (err) {
        console.error(`Reconcile failed for campaign ${d.id}:`, err);
      }
    }
    return { found: stuck.length, reconciled };
  },

  async cancel(id: string, userId: string, ipAddress?: string) {
    const ref = smsCampaigns().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;
    if (campaign.status !== 'DRAFT' && campaign.status !== 'SCHEDULED') {
      throw new AppError(400, 'Can only cancel draft or scheduled campaigns');
    }

    await ref.set({ status: 'CANCELLED', updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    await smsAuditService.log({
      action: 'CAMPAIGN_CANCELLED',
      entityType: 'SmsCampaign',
      entityId: id,
      details: { previousStatus: campaign.status },
      userId,
      ipAddress,
    });
    return { message: 'Campaign cancelled' };
  },

  async schedule(id: string, scheduledAt: string, userId: string, ipAddress?: string) {
    const ref = smsCampaigns().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Campaign not found');
    const campaign = doc.data() as CampaignDoc;
    if (campaign.status !== 'DRAFT' && campaign.status !== 'SCHEDULED') {
      throw new AppError(400, 'Can only schedule draft or scheduled campaigns');
    }
    const scheduledDate = new Date(scheduledAt);
    if (scheduledDate <= new Date()) {
      throw new AppError(400, 'Scheduled time must be in the future');
    }

    await ref.set(
      { scheduledAt: Timestamp.fromDate(scheduledDate), status: 'SCHEDULED', updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    await smsAuditService.log({
      // CAMPAIGN_SCHEDULED isn't in the Prisma SmsAuditAction enum (logged as a
      // string in Firestore); cast keeps the existing behaviour, types clean.
      action: 'CAMPAIGN_SCHEDULED' as SmsAuditAction,
      entityType: 'SmsCampaign',
      entityId: id,
      details: { scheduledAt },
      userId,
      ipAddress,
    });
    return { message: 'Campaign scheduled', scheduledAt: scheduledDate };
  },

  async processScheduled() {
    const now = Date.now();
    // Equality on status only (avoids a composite index); filter time in memory.
    const snap = await smsCampaigns().where('status', '==', 'SCHEDULED').get();
    const due = snap.docs.filter((d) => {
      const at = (d.data() as CampaignDoc).scheduledAt;
      return at != null && at.toMillis() <= now;
    });

    let processed = 0;
    for (const d of due) {
      try {
        await this.send(d.id, (d.data() as CampaignDoc).createdById);
        processed++;
      } catch (err) {
        console.error(`Failed to send scheduled campaign ${d.id}:`, err);
      }
    }
    return { processed, total: due.length };
  },

  async checkDeliveryStatus(campaignId: string) {
    const campaignDoc = await smsCampaigns().doc(campaignId).get();
    if (!campaignDoc.exists) throw new AppError(404, 'Campaign not found');

    // SENT messages with a providerMessageId (filter in memory to avoid indexes).
    // WhatsApp is EXCLUDED: it has no poll-status endpoint — its delivery/read
    // state arrives via the waapi `message.ack` webhook, so polling it would be
    // pointless (and smsSender treats it as always-pending).
    const snap = await smsMessages().where('campaignId', '==', campaignId).get();
    const messages = snap.docs.filter((d) => {
      const m = d.data() as MessageDoc;
      return m.status === 'SENT' && !!m.providerMessageId && m.provider !== 'WHATSAPP';
    });

    // Resolve each provider's send bundle once (keys rarely rotate); every
    // message is polled through the provider that ACTUALLY sent it.
    const bundleCache = new Map<
      string,
      Awaited<ReturnType<typeof smsConfigService.getBundleForProvider>>
    >();
    const bundleFor = async (provider: string) => {
      let b = bundleCache.get(provider);
      if (!b) {
        b = await smsConfigService.getBundleForProvider(provider);
        bundleCache.set(provider, b);
      }
      return b;
    };

    let delivered = 0;
    let failed = 0;
    let pending = 0;

    for (const d of messages) {
      const m = d.data() as MessageDoc;
      const provider = m.provider || 'HUBTEL';
      try {
        const bundle = await bundleFor(provider);
        const { outcome, errorMessage } = await smsSender.checkDeliveryStatus(
          provider,
          m.providerMessageId!,
          bundle,
        );
        if (outcome === 'DELIVERED') {
          await d.ref.set({ status: 'DELIVERED', deliveredAt: FieldValue.serverTimestamp() }, { merge: true });
          delivered++;
        } else if (outcome === 'FAILED') {
          await d.ref.set(
            { status: 'FAILED', failedAt: FieldValue.serverTimestamp(), errorMessage: errorMessage || 'Delivery failed' },
            { merge: true },
          );
          failed++;
        } else {
          pending++; // PENDING or UNKNOWN — re-check on the next run.
        }
      } catch {
        pending++;
      }
    }

    if (delivered > 0 || failed > 0) {
      await smsCampaigns().doc(campaignId).set(
        {
          totalDelivered: FieldValue.increment(delivered),
          totalFailed: FieldValue.increment(failed),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    }

    return { checked: messages.length, delivered, failed, pending };
  },

  async getMessages(campaignId: string, params: { page?: number; limit?: number; status?: string }) {
    const { page = 1, limit = 50, status } = params;
    const snap = await smsMessages().where('campaignId', '==', campaignId).get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as MessageDoc }));
    if (status) rows = rows.filter((r) => r.data.status === status);
    rows.sort((a, b) => (b.data.createdAt?.toMillis() ?? 0) - (a.data.createdAt?.toMillis() ?? 0));

    const total = rows.length;
    const start = (page - 1) * limit;
    const pageRows = rows.slice(start, start + limit);

    return {
      data: pageRows.map((r) => messageToDto(r.id, r.data)),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },
};
