import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../lib/firestore.js';
import { getTenantId, getTenantRoot, tenantStorage } from '../lib/tenant-context.js';
import { toCents } from '../lib/money.js';
import { ghanaPhoneCandidates, normalizeGhanaPhoneToE164, toWaapiChatId } from '../lib/phone.js';
import {
  chatIdFromSerializedId,
  parseWaMessage,
  safeFilename,
  waChatDocId,
  waChatKind,
  waChatPhone,
  waMessageDocId,
  waMessageType,
  waPreview,
  type ParsedWaMessage,
  type WaMessageType,
} from '../lib/wa-chat.js';
import { AppError } from '../middleware/errorHandler.js';
import { billingContextService } from './billing-context.service.js';
import { creditWalletService } from './credit-wallet.service.js';
import { customerService } from './customer.service.js';
import { featureFlagService } from './feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY, mealProgrammeService } from './meal-programme.service.js';
import { smsConfigService } from './sms-config.service.js';
import { smsWalletService } from './sms-wallet.service.js';
import { waapiService } from './waapi.service.js';

/**
 * WhatsApp inbox — the store's own WhatsApp number, read and answered inside the
 * app (docs/prd/meal-programmes-prd.md, section 8).
 *
 * OFF BY DEFAULT. The gate is the `whatsapp_inbox` platform feature, switched on
 * per store in the System console. With it off, an incoming message is
 * acknowledged and NOT stored — exactly what happened before this existed.
 *
 * Data: `tenants/{t}/wa_chats/{chat}` (one per contact) and
 * `…/wa_chats/{chat}/messages/{message}`. Every query is single-field, so there
 * is no index to deploy.
 *
 * Attachments are NEVER public. They are written without a public ACL, under a
 * path that carries 128 random bits, and are only ever handed out by
 * `readMedia()` behind the route's permission check. A payment slip is a
 * customer's bank details; the public-URL helper the rest of the app uses
 * (`uploadPublicObject`) is the wrong tool for it.
 */

export const WHATSAPP_INBOX_FEATURE_KEY = 'whatsapp_inbox';

/** waapi accepts base64 in a JSON body; keep outgoing files well inside that. */
export const MAX_OUTBOUND_MEDIA_BYTES = 8 * 1024 * 1024;

type Direction = 'IN' | 'OUT';
type MessageStatus = 'RECEIVED' | 'QUEUED' | 'SENT' | 'DELIVERED' | 'READ' | 'FAILED';

interface StoredMedia {
  path: string;
  mimetype: string;
  filename: string;
  sizeBytes: number;
}

interface ChatDoc {
  chatId: string;
  phone: string | null;
  displayName: string | null;
  customerId: string | null;
  customerName: string | null;
  lastMessageAt: Timestamp | null;
  lastMessageText: string;
  lastMessageDirection: Direction | null;
  lastMessageType: WaMessageType | null;
  unreadCount: number;
  createdAt?: Timestamp;
  updatedAt?: Timestamp;
}

interface MessageDoc {
  waMessageId: string | null;
  direction: Direction;
  type: WaMessageType;
  text: string;
  media: StoredMedia | null;
  mediaError: string | null;
  status: MessageStatus;
  sentBy: { id: string; name: string } | null;
  viaPhone: boolean;
  errorMessage: string | null;
  chargedAmountCents: number;
  timestamp: Timestamp;
  createdAt?: Timestamp;
}

export interface Actor {
  id: string;
  name: string;
}

export type IngestOutcome =
  | 'stored'
  | 'duplicate'
  | 'linked'
  | 'ignored'
  | 'feature_off'
  | 'unknown_instance';

// ── Storage (swappable so the emulator test needs no bucket) ────────────────

export interface InboxStorage {
  save(path: string, data: Buffer, mimetype: string): Promise<void>;
  read(path: string): Promise<Buffer>;
}

const BUCKET =
  process.env.SHEEZ_PRIVATE_BUCKET ||
  process.env.SHEEZ_MEDIA_BUCKET ||
  'sheez-app.firebasestorage.app';

let _gcs: Storage | null = null;
const gcsStorage: InboxStorage = {
  async save(path, data, mimetype) {
    if (!_gcs) _gcs = new Storage();
    // No makePublic(): the object stays private to the service account.
    await _gcs.bucket(BUCKET).file(path).save(data, {
      contentType: mimetype,
      resumable: false,
      metadata: { cacheControl: 'private, max-age=0, no-store' },
    });
  },
  async read(path) {
    if (!_gcs) _gcs = new Storage();
    const [buf] = await _gcs.bucket(BUCKET).file(path).download();
    return buf;
  },
};

let inboxStorage: InboxStorage = gcsStorage;
/** Test seam only. */
export function setInboxStorageForTests(s: InboxStorage | null) {
  inboxStorage = s ?? gcsStorage;
}

/** The private store, for other modules that hold personal files (member photos). */
export const privateFiles: InboxStorage = {
  save: (path, data, mimetype) => inboxStorage.save(path, data, mimetype),
  read: (path) => inboxStorage.read(path),
};

// ── What happens after a customer's attachment is stored ───────────────────

export interface InboundAttachment {
  chatDocId: string;
  messageDocId: string;
  senderPhone: string | null;
  senderName: string | null;
  note: string;
  hasAttachment: boolean;
  receivedAtMs: number;
}

/**
 * A late-bound hook, set by the meal-payments service: the inbox itself knows
 * nothing about payment claims, and must keep working without them.
 */
let inboundAttachmentHook: ((m: InboundAttachment) => Promise<void>) | null = null;
export function setInboundAttachmentHook(fn: ((m: InboundAttachment) => Promise<void>) | null) {
  inboundAttachmentHook = fn;
}

// ── Refs & small helpers ────────────────────────────────────────────────────

function chats() {
  return getTenantRoot().collection('wa_chats');
}
function messagesOf(chatDocId: string) {
  return chats().doc(chatDocId).collection('messages');
}
function smsMessages() {
  return getTenantRoot().collection('sms_messages');
}

const iso = (t?: Timestamp | null) => (t ? t.toDate().toISOString() : null);

function chatDto(id: string, d: ChatDoc) {
  return {
    id,
    phone: d.phone ?? null,
    displayName: d.displayName ?? null,
    customerId: d.customerId ?? null,
    customerName: d.customerName ?? null,
    title: d.customerName || d.displayName || d.phone || 'WhatsApp contact',
    lastMessageAt: iso(d.lastMessageAt),
    lastMessageText: d.lastMessageText ?? '',
    lastMessageDirection: d.lastMessageDirection ?? null,
    lastMessageType: d.lastMessageType ?? null,
    unreadCount: d.unreadCount ?? 0,
    // A privacy-alias chat has no phone: staff can reply, but cannot look the
    // sender up until they tell us their number.
    hasPhone: !!d.phone,
  };
}

function messageDto(id: string, d: MessageDoc) {
  return {
    id,
    direction: d.direction,
    type: d.type,
    text: d.text ?? '',
    // The storage path is deliberately NOT in the DTO.
    media: d.media
      ? { mimetype: d.media.mimetype, filename: d.media.filename, sizeBytes: d.media.sizeBytes }
      : null,
    mediaError: d.mediaError ?? null,
    status: d.status,
    sentByName: d.sentBy?.name ?? null,
    viaPhone: d.viaPhone === true,
    errorMessage: d.errorMessage ?? null,
    timestamp: iso(d.timestamp),
  };
}

const STATUS_RANK: Record<MessageStatus, number> = {
  FAILED: 0,
  QUEUED: 1,
  RECEIVED: 2,
  SENT: 2,
  DELIVERED: 3,
  READ: 4,
};

/** The tenant that owns a waapi instance, or null. Context-less (webhook). */
async function tenantIdForInstance(instanceId: string): Promise<string | null> {
  if (!instanceId) return null;
  const snap = await appDb()
    .collectionGroup('sms_config')
    .where('waapiInstanceId', '==', instanceId)
    .limit(1)
    .get();
  if (snap.empty) return null;
  return snap.docs[0].ref.parent.parent?.id ?? null;
}

async function findCustomerByPhone(phone: string | null) {
  if (!phone) return null;
  const candidates = ghanaPhoneCandidates(phone).slice(0, 30);
  if (candidates.length === 0) return null;
  const snap = await getTenantRoot()
    .collection('customers')
    .where('phoneNormalized', 'in', candidates)
    .limit(1)
    .get();
  if (snap.empty) return null;
  const d = snap.docs[0];
  return { id: d.id, name: String(d.data().name ?? '') };
}

async function storeMedia(
  chatDocId: string,
  data: Buffer,
  mimetype: string,
  filename: string | null,
): Promise<StoredMedia> {
  const name = safeFilename(filename, mimetype);
  const token = crypto.randomBytes(16).toString('hex');
  const path = `wa-inbox/${getTenantId()}/${chatDocId}/${token}-${name}`;
  await inboxStorage.save(path, data, mimetype);
  return { path, mimetype, filename: name, sizeBytes: data.length };
}

/** Store one parsed message inside the CURRENT tenant context. */
async function ingestParsed(m: ParsedWaMessage): Promise<IngestOutcome> {
  const kind = waChatKind(m.chatId);
  // Groups, status updates and channels are not conversations with a customer.
  if (kind !== 'USER' && kind !== 'LID') return 'ignored';

  const chatDocId = waChatDocId(m.chatId);
  const chatRef = chats().doc(chatDocId);
  const msgRef = messagesOf(chatDocId).doc(waMessageDocId(m.waMessageId));

  if ((await msgRef.get()).exists) return 'duplicate';

  if (m.fromMe) {
    // A reply typed in the app is stored under a random id BEFORE waapi answers,
    // and waapi then echoes it back as `message_create`. Recognise the echo.
    const byId = await messagesOf(chatDocId).where('waMessageId', '==', m.waMessageId).limit(1).get();
    if (!byId.empty) return 'duplicate';
    const recent = await messagesOf(chatDocId).orderBy('timestamp', 'desc').limit(10).get();
    const pending = recent.docs.find((d) => {
      const x = d.data() as MessageDoc;
      return (
        x.direction === 'OUT' &&
        !x.waMessageId &&
        x.status !== 'FAILED' &&
        (x.text ?? '') === m.text &&
        Math.abs(x.timestamp.toMillis() - m.timestampMs) < 3 * 60 * 1000
      );
    });
    if (pending) {
      await pending.ref.set({ waMessageId: m.waMessageId }, { merge: true });
      return 'linked';
    }
  }

  let media: StoredMedia | null = null;
  let mediaError: string | null = null;
  if (m.hasMedia) {
    if (m.media?.data) {
      try {
        media = await storeMedia(chatDocId, m.media.data, m.media.mimetype, m.media.filename);
      } catch (e: any) {
        mediaError = 'The file could not be saved';
        console.error('[wa-inbox] media save failed', { chatDocId, error: e?.message });
      }
    } else {
      mediaError = m.media?.error || 'The file was too large to receive';
    }
  }

  const phone = waChatPhone(m.chatId);
  const type = m.type === 'OTHER' && media ? waMessageType('', media.mimetype) : m.type;
  const ts = Timestamp.fromMillis(m.timestampMs);
  const direction: Direction = m.fromMe ? 'OUT' : 'IN';

  const outcome = await appDb().runTransaction(async (t) => {
    const [msgSnap, chatSnap] = await Promise.all([t.get(msgRef), t.get(chatRef)]);
    if (msgSnap.exists) return 'duplicate' as const;
    const chat = chatSnap.exists ? (chatSnap.data() as ChatDoc) : null;

    const message: MessageDoc = {
      waMessageId: m.waMessageId,
      direction,
      type,
      text: m.text,
      media,
      mediaError,
      status: m.fromMe ? 'SENT' : 'RECEIVED',
      sentBy: null,
      viaPhone: m.fromMe,
      errorMessage: null,
      chargedAmountCents: 0,
      timestamp: ts,
    };
    t.set(msgRef, { ...message, createdAt: FieldValue.serverTimestamp() });

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (!chat) {
      Object.assign(patch, {
        chatId: m.chatId,
        phone,
        displayName: null,
        customerId: null,
        customerName: null,
        unreadCount: 0,
        createdAt: FieldValue.serverTimestamp(),
      });
    }
    if (!m.fromMe && m.displayName) patch.displayName = m.displayName;
    // A late or replayed message must not drag the list preview backwards.
    const isNewest = !chat?.lastMessageAt || chat.lastMessageAt.toMillis() <= m.timestampMs;
    if (isNewest) {
      Object.assign(patch, {
        lastMessageAt: ts,
        lastMessageText: waPreview(type, m.text),
        lastMessageDirection: direction,
        lastMessageType: type,
      });
    }
    if (!m.fromMe) patch.unreadCount = FieldValue.increment(1);
    t.set(chatRef, patch, { merge: true });
    return 'stored' as const;
  });

  // A stored attachment FROM a customer may be a payment slip. Never let the
  // hook undo the message: the chat is the record, the claim is a convenience.
  if (outcome === 'stored' && !m.fromMe && media && inboundAttachmentHook) {
    try {
      await inboundAttachmentHook({
        chatDocId,
        messageDocId: msgRef.id,
        senderPhone: phone,
        senderName: m.displayName,
        note: m.text,
        hasAttachment: true,
        receivedAtMs: m.timestampMs,
      });
    } catch (e: any) {
      console.error('[wa-inbox] attachment hook failed', { chatDocId, error: e?.message });
    }
  }
  return outcome;
}

async function requireChat(chatDocId: string) {
  const snap = await chats().doc(chatDocId).get();
  if (!snap.exists) throw new AppError(404, 'Conversation not found');
  return { ref: snap.ref, data: snap.data() as ChatDoc };
}

/**
 * Charge the store's messaging wallet for ONE WhatsApp message, exactly as the
 * receipt and order-notification sends do (same price, same credit/wallet
 * split). Returns what to refund if the send then fails.
 */
async function chargeOne(resellPrice: number, description: string, actor: Actor) {
  const useCredits = (await billingContextService.getBillingModel(getTenantId())) === 'CREDIT';
  if (useCredits) {
    const amount = await creditWalletService.getFeatureCost('SMS_SEND');
    await creditWalletService.debit({ featureType: 'SMS_SEND', amount, description, userId: actor.id });
    return {
      chargedCents: 0,
      refund: () =>
        creditWalletService.refund({
          featureType: 'SMS_SEND',
          amount,
          description: `Refund - ${description}`,
          userId: actor.id,
        }),
    };
  }
  if (resellPrice > 0) {
    const wallet = await smsWalletService.getBalance();
    if (wallet.balance < resellPrice) {
      throw new AppError(400, 'Your messaging wallet is too low to send this. Please top up.');
    }
    await smsWalletService.debit({
      amount: resellPrice,
      description,
      userId: actor.id,
      channel: 'WHATSAPP',
    });
  }
  return {
    chargedCents: toCents(resellPrice),
    refund: async () => {
      if (resellPrice > 0) {
        await smsWalletService.refund({
          amount: resellPrice,
          description: `Refund - ${description}`,
          userId: actor.id,
          channel: 'WHATSAPP',
        });
      }
    },
  };
}

async function sendOutbound(input: {
  chatDocId: string;
  text: string;
  file?: { buffer: Buffer; mimetype: string; originalname: string } | null;
  actor: Actor;
  /** What the wallet statement calls the charge, and the log's `source`. Default: a chat reply. */
  purpose?: { label: string; source: string };
}) {
  const text = input.text.trim();
  if (!text && !input.file) throw new AppError(400, 'Type a message or attach a file');
  if (text.length > 4000) throw new AppError(400, 'That message is too long');
  if (input.file && input.file.buffer.length > MAX_OUTBOUND_MEDIA_BYTES) {
    throw new AppError(400, 'That file is larger than 8MB');
  }

  const { ref: chatRef, data: chat } = await requireChat(input.chatDocId);
  const bundle = await smsConfigService.getWhatsappBundle();
  if (!bundle.providerReady || !bundle.isEnabled || !bundle.waapiApiToken || !bundle.waapiInstanceId) {
    throw new AppError(400, 'WhatsApp is not connected for this store. Link the number in Settings first.');
  }

  const label = chat.phone || chat.displayName || 'contact';
  const charge = await chargeOne(
    bundle.resellPrice,
    input.purpose ? `${input.purpose.label} to ${label}` : `WhatsApp chat reply to ${label}`,
    input.actor,
  );

  let media: StoredMedia | null = null;
  const type: WaMessageType = input.file ? waMessageType('', input.file.mimetype) : 'TEXT';
  const now = Timestamp.now();
  const msgRef = messagesOf(input.chatDocId).doc();
  const logRef = smsMessages().doc();

  try {
    if (input.file) {
      media = await storeMedia(
        input.chatDocId,
        input.file.buffer,
        input.file.mimetype,
        input.file.originalname,
      );
    }
    const queued: MessageDoc = {
      waMessageId: null,
      direction: 'OUT',
      type,
      text,
      media,
      mediaError: null,
      status: 'QUEUED',
      sentBy: input.actor,
      viaPhone: false,
      errorMessage: null,
      chargedAmountCents: charge.chargedCents,
      timestamp: now,
    };
    await msgRef.set({ ...queued, createdAt: FieldValue.serverTimestamp() });
    // The shared message log: it is what the wallet statement, the daily WhatsApp
    // count and the delivery-receipt webhook already read.
    await logRef.set({
      campaignId: null,
      customerId: chat.customerId ?? null,
      customerName: chat.customerName ?? null,
      phone: chat.phone ?? chat.chatId,
      message: text || waPreview(type, ''),
      status: 'QUEUED',
      provider: 'WHATSAPP',
      providerMessageId: null,
      providerCostCents: null,
      chargedAmountCents: charge.chargedCents,
      messageParts: 1,
      source: input.purpose?.source ?? 'INBOX',
      sentAt: null,
      deliveredAt: null,
      failedAt: null,
      errorMessage: null,
      createdAt: FieldValue.serverTimestamp(),
    });
  } catch (e) {
    await charge.refund().catch(() => undefined);
    throw e;
  }

  const result = input.file
    ? await waapiService.sendMedia({
        apiToken: bundle.waapiApiToken,
        instanceId: bundle.waapiInstanceId,
        chatId: chat.chatId,
        mediaBase64: input.file.buffer.toString('base64'),
        mediaName: media!.filename,
        caption: text || undefined,
        asDocument: type === 'DOCUMENT',
      })
    : await waapiService.sendToChat({
        apiToken: bundle.waapiApiToken,
        instanceId: bundle.waapiInstanceId,
        chatId: chat.chatId,
        message: text,
      });

  if (!result.success) {
    const errorMessage = result.errorMessage || 'WhatsApp did not accept the message';
    await Promise.all([
      msgRef.set({ status: 'FAILED', errorMessage }, { merge: true }),
      logRef.set(
        { status: 'FAILED', errorMessage, failedAt: FieldValue.serverTimestamp() },
        { merge: true },
      ),
      charge.refund().catch((e) =>
        console.error('[wa-inbox] refund failed', { tenantId: getTenantId(), error: e?.message }),
      ),
    ]);
    throw new AppError(400, `Not sent: ${errorMessage}`);
  }

  await Promise.all([
    msgRef.set({ status: 'SENT', waMessageId: result.messageId ?? null }, { merge: true }),
    logRef.set(
      {
        status: 'SENT',
        providerMessageId: result.messageId ?? null,
        sentAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    ),
    chatRef.set(
      {
        lastMessageAt: now,
        lastMessageText: waPreview(type, text),
        lastMessageDirection: 'OUT',
        lastMessageType: type,
        // Answering a conversation is reading it.
        unreadCount: 0,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    ),
  ]);

  const saved = await msgRef.get();
  return messageDto(saved.id, saved.data() as MessageDoc);
}

export const whatsappInboxService = {
  /**
   * Webhook entry: a `message` / `message_create` event for [instanceId].
   * Context-less — resolves the store from the instance, then runs inside that
   * store's tenant context. Never throws for a payload it cannot use.
   */
  async ingestWebhook(instanceId: string, body: unknown): Promise<IngestOutcome> {
    const parsed = parseWaMessage(body);
    if (!parsed) return 'ignored';
    const tenantId = await tenantIdForInstance(instanceId);
    if (!tenantId) return 'unknown_instance';
    return tenantStorage.run({ tenantId, tenantSlug: '' }, async () => {
      if (!(await featureFlagService.isEnabled(WHATSAPP_INBOX_FEATURE_KEY, {}))) return 'feature_off';
      return ingestParsed(parsed);
    });
  },

  /** Webhook entry: a delivery/read receipt for a message the inbox sent. */
  async applyAck(instanceId: string, waMessageId: string, status: 'DELIVERED' | 'READ'): Promise<boolean> {
    const chatId = chatIdFromSerializedId(waMessageId);
    if (!chatId) return false;
    const tenantId = await tenantIdForInstance(instanceId);
    if (!tenantId) return false;
    return tenantStorage.run({ tenantId, tenantSlug: '' }, async () => {
      const snap = await messagesOf(waChatDocId(chatId))
        .where('waMessageId', '==', waMessageId)
        .limit(1)
        .get();
      if (snap.empty) return false;
      const cur = snap.docs[0].data() as MessageDoc;
      // Receipts arrive out of order; a status only ever moves forward.
      if (cur.direction !== 'OUT' || STATUS_RANK[status] <= STATUS_RANK[cur.status]) return false;
      await snap.docs[0].ref.set({ status }, { merge: true });
      return true;
    });
  },

  async listChats(input: { q?: string; limit?: number; before?: string } = {}) {
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    const q = (input.q ?? '').trim().toLowerCase();
    let query = chats().orderBy('lastMessageAt', 'desc');
    if (input.before) {
      const ms = Date.parse(input.before);
      if (!Number.isNaN(ms)) query = query.startAfter(Timestamp.fromMillis(ms));
    }
    // Search filters in memory over the most recent conversations: a contains-
    // match on name, number and last message has no Firestore index to lean on.
    const snap = await query.limit(q ? 500 : limit + 1).get();
    let rows = snap.docs.map((d) => chatDto(d.id, d.data() as ChatDoc));
    if (q) {
      const digits = q.replace(/\D/g, '');
      rows = rows.filter(
        (c) =>
          c.title.toLowerCase().includes(q) ||
          (c.displayName ?? '').toLowerCase().includes(q) ||
          c.lastMessageText.toLowerCase().includes(q) ||
          (digits.length >= 3 && (c.phone ?? '').replace(/\D/g, '').includes(digits.replace(/^0/, ''))),
      );
    }
    const hasMore = !q && rows.length > limit;
    const items = rows.slice(0, limit);
    return { items, nextBefore: hasMore ? items[items.length - 1].lastMessageAt : null };
  },

  /** Conversations with something unread — the number on the nav badge. */
  async unreadSummary() {
    const snap = await chats().where('unreadCount', '>', 0).count().get();
    return { unreadChats: snap.data().count };
  },

  async getChat(chatDocId: string) {
    const { data } = await requireChat(chatDocId);
    return chatDto(chatDocId, data);
  },

  async listMessages(chatDocId: string, input: { limit?: number; before?: string } = {}) {
    await requireChat(chatDocId);
    const limit = Math.min(Math.max(input.limit ?? 50, 1), 100);
    let query = messagesOf(chatDocId).orderBy('timestamp', 'desc');
    if (input.before) {
      const ms = Date.parse(input.before);
      if (!Number.isNaN(ms)) query = query.startAfter(Timestamp.fromMillis(ms));
    }
    const snap = await query.limit(limit + 1).get();
    const docs = snap.docs.slice(0, limit);
    const items = docs.map((d) => messageDto(d.id, d.data() as MessageDoc)).reverse();
    return {
      items,
      nextBefore: snap.docs.length > limit && items.length > 0 ? items[0].timestamp : null,
    };
  },

  async markRead(chatDocId: string) {
    const { ref } = await requireChat(chatDocId);
    await ref.set({ unreadCount: 0, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { success: true };
  },

  /** Open (or create) the conversation with a phone number, to message first. */
  async openChatWithPhone(rawPhone: string) {
    const e164 = normalizeGhanaPhoneToE164(rawPhone);
    if (!e164) throw new AppError(400, 'Enter a valid phone number');
    const chatId = toWaapiChatId(e164);
    const chatDocId = waChatDocId(chatId);
    const ref = chats().doc(chatDocId);
    const snap = await ref.get();
    if (!snap.exists) {
      const customer = await findCustomerByPhone(e164);
      const fresh: ChatDoc = {
        chatId,
        phone: e164,
        displayName: null,
        customerId: customer?.id ?? null,
        customerName: customer?.name ?? null,
        // Epoch, not null: `orderBy('lastMessageAt')` drops docs missing the
        // field, and a conversation that vanishes from the list is worse than
        // one that sorts last.
        lastMessageAt: Timestamp.fromMillis(0),
        lastMessageText: '',
        lastMessageDirection: null,
        lastMessageType: null,
        unreadCount: 0,
      };
      await ref.set({
        ...fresh,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    return this.getChat(chatDocId);
  },

  sendText(chatDocId: string, text: string, actor: Actor) {
    return sendOutbound({ chatDocId, text, actor });
  },

  sendFile(
    chatDocId: string,
    file: { buffer: Buffer; mimetype: string; originalname: string },
    caption: string,
    actor: Actor,
    purpose?: { label: string; source: string },
  ) {
    return sendOutbound({ chatDocId, text: caption, file, actor, purpose });
  },

  /** The bytes of one attachment. The caller has already passed the permission check. */
  async readMedia(chatDocId: string, messageId: string) {
    const snap = await messagesOf(chatDocId).doc(messageId).get();
    const media = snap.exists ? (snap.data() as MessageDoc).media : null;
    if (!media) throw new AppError(404, 'Attachment not found');
    const buffer = await inboxStorage.read(media.path);
    return { buffer, mimetype: media.mimetype, filename: media.filename };
  },

  /** What a payment claim needs to know about one stored message. */
  async attachmentInfo(chatDocId: string, messageId: string): Promise<InboundAttachment> {
    const { data: chat } = await requireChat(chatDocId);
    const snap = await messagesOf(chatDocId).doc(messageId).get();
    if (!snap.exists) throw new AppError(404, 'Message not found');
    const m = snap.data() as MessageDoc;
    if (m.direction !== 'IN') throw new AppError(400, 'Only a message from the customer can be a payment claim');
    return {
      chatDocId,
      messageDocId: messageId,
      senderPhone: chat.phone ?? null,
      senderName: chat.customerName ?? chat.displayName ?? null,
      note: m.text ?? '',
      hasAttachment: !!m.media,
      receivedAtMs: m.timestamp.toMillis(),
    };
  },

  /**
   * Who is this? The sender's number looked up in the store's own records.
   * Customers today; guardians and company contacts join here when the meal
   * programme lists exist (PRD step 4).
   */
  async contact(chatDocId: string) {
    const { ref, data } = await requireChat(chatDocId);
    const customer = data.phone ? await customerService.lookupByPhone(data.phone) : null;
    const linkedId = customer?.id ?? null;
    const linkedName = customer?.name ?? null;
    if (linkedId !== (data.customerId ?? null) || linkedName !== (data.customerName ?? null)) {
      // Keep the list's name in step with the customer record (renamed, deleted).
      await ref.set({ customerId: linkedId, customerName: linkedName }, { merge: true });
    }
    // A parent is rarely a "customer": look them up on the meal programme lists
    // too, when the store has that feature.
    const guardian =
      data.phone && (await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))
        ? await mealProgrammeService.guardianByPhone(data.phone)
        : null;
    return {
      chat: chatDto(chatDocId, { ...data, customerId: linkedId, customerName: linkedName }),
      customer,
      guardian,
    };
  },

  /** Save the sender as a customer (or attach the chat to the one they already are). */
  async saveAsCustomer(chatDocId: string, input: { name: string; phone?: string }) {
    const { ref, data } = await requireChat(chatDocId);
    let phone = data.phone;
    if (!phone) {
      // A privacy-alias chat: the number has to come from the staff member.
      phone = input.phone ? normalizeGhanaPhoneToE164(input.phone) : null;
      if (!phone) throw new AppError(400, 'This contact hides their number. Enter it to save them.');
    }
    const customer = await customerService.findOrCreateByPhone({ phone, name: input.name.trim() });
    await ref.set(
      {
        phone,
        customerId: customer.id,
        customerName: customer.name,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return this.contact(chatDocId);
  },
};
