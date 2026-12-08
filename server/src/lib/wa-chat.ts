import crypto from 'crypto';
import { normalizeGhanaPhoneToE164 } from './phone.js';

/**
 * Pure helpers for the WhatsApp inbox: reading a waapi webhook payload and
 * turning WhatsApp ids into our own keys. No Firestore, no network — so the
 * parsing rules are testable on their own (scripts/test-wa-chat.ts).
 *
 * waapi wraps events as `{ event, instanceId, data: { message, media } }`, but
 * field placement has shifted across versions, so every field is read from a
 * list of candidate paths.
 */

export type WaChatKind = 'USER' | 'LID' | 'GROUP' | 'BROADCAST' | 'OTHER';
export type WaMessageType = 'TEXT' | 'IMAGE' | 'VIDEO' | 'AUDIO' | 'DOCUMENT' | 'OTHER';

export interface ParsedWaMedia {
  mimetype: string;
  filename: string | null;
  /** Decoded bytes, or null when the gateway sent no file (too big, or failed). */
  data: Buffer | null;
  error: string | null;
}

export interface ParsedWaMessage {
  /** WhatsApp's own serialized id, e.g. `false_233241234567@c.us_3EB0…`. */
  waMessageId: string;
  /** The OTHER party's chat id, whichever direction the message went. */
  chatId: string;
  fromMe: boolean;
  type: WaMessageType;
  text: string;
  timestampMs: number;
  displayName: string | null;
  hasMedia: boolean;
  media: ParsedWaMedia | null;
}

function pick(obj: any, ...paths: string[][]): any {
  for (const path of paths) {
    let cur = obj;
    let ok = true;
    for (const key of path) {
      if (cur == null) {
        ok = false;
        break;
      }
      cur = cur[key];
    }
    if (ok && cur !== undefined && cur !== null) return cur;
  }
  return undefined;
}

export function waChatKind(chatId: string): WaChatKind {
  const id = chatId.toLowerCase();
  if (id.endsWith('@c.us') || id.endsWith('@s.whatsapp.net')) return 'USER';
  if (id.endsWith('@lid')) return 'LID';
  if (id.endsWith('@g.us')) return 'GROUP';
  if (id.endsWith('@broadcast') || id.endsWith('@newsletter')) return 'BROADCAST';
  return 'OTHER';
}

/**
 * The phone number behind a chat id, in E.164 (`+233…`), or null when the id
 * carries no phone. A `@lid` id is WhatsApp's privacy alias — it is NOT a phone
 * number and must never be treated as one (it would match no customer, or worse,
 * the wrong one).
 */
export function waChatPhone(chatId: string): string | null {
  if (waChatKind(chatId) !== 'USER') return null;
  const digits = chatId.split('@')[0].replace(/\D/g, '');
  if (digits.length < 8 || digits.length > 15) return null;
  return normalizeGhanaPhoneToE164(digits) ?? `+${digits}`;
}

/** Firestore doc id for a chat: stable, readable, and never contains a slash. */
export function waChatDocId(chatId: string): string {
  const [user, domain = ''] = chatId.toLowerCase().split('@');
  const safeUser = user.replace(/[^a-z0-9]/g, '').slice(0, 40) || 'unknown';
  const kind = waChatKind(chatId);
  return kind === 'USER' ? safeUser : `${domain.replace(/[^a-z0-9]/g, '') || 'x'}_${safeUser}`;
}

/** Firestore doc id for a message, from WhatsApp's serialized id. */
export function waMessageDocId(waMessageId: string): string {
  return waMessageId.replace(/[^A-Za-z0-9_.@-]/g, '_').slice(0, 200);
}

/** `true_233…@c.us_HASH` → `233…@c.us`. Null when the id has another shape. */
export function chatIdFromSerializedId(waMessageId: string): string | null {
  const m = /^(?:true|false)_([^_]+@[a-z.]+)_/i.exec(waMessageId);
  return m ? m[1] : null;
}

export function waMessageType(rawType: string, mimetype?: string | null): WaMessageType {
  const t = (rawType || '').toLowerCase();
  if (t === 'chat' || t === 'text') return 'TEXT';
  if (t === 'image' || t === 'sticker') return 'IMAGE';
  if (t === 'video' || t === 'gif') return 'VIDEO';
  if (t === 'audio' || t === 'ptt' || t === 'voice') return 'AUDIO';
  if (t === 'document') return 'DOCUMENT';
  const mt = (mimetype || '').toLowerCase();
  if (mt.startsWith('image/')) return 'IMAGE';
  if (mt.startsWith('video/')) return 'VIDEO';
  if (mt.startsWith('audio/')) return 'AUDIO';
  if (mt) return 'DOCUMENT';
  return 'OTHER';
}

/** One-line preview for the conversation list. */
export function waPreview(type: WaMessageType, text: string): string {
  const t = text.replace(/\s+/g, ' ').trim();
  if (t) return t.length > 140 ? `${t.slice(0, 139)}…` : t;
  switch (type) {
    case 'IMAGE':
      return 'Photo';
    case 'VIDEO':
      return 'Video';
    case 'AUDIO':
      return 'Voice message';
    case 'DOCUMENT':
      return 'Document';
    default:
      return 'Message';
  }
}

const EXT_BY_MIME: Record<string, string> = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
  'application/pdf': 'pdf',
  'audio/ogg': 'ogg',
  'audio/mpeg': 'mp3',
  'audio/mp4': 'm4a',
  'video/mp4': 'mp4',
  'text/plain': 'txt',
  'text/csv': 'csv',
  'application/msword': 'doc',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
  'application/vnd.ms-excel': 'xls',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
};

export function extensionForMime(mimetype: string): string {
  const base = mimetype.toLowerCase().split(';')[0].trim();
  return EXT_BY_MIME[base] ?? 'bin';
}

/** A filename that is safe in a storage path and a Content-Disposition header. */
export function safeFilename(name: string | null | undefined, mimetype: string): string {
  const cleaned = (name ?? '')
    .replace(/[^\w.\- ]+/g, '_')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(-80);
  if (cleaned && cleaned.includes('.')) return cleaned;
  return `${cleaned || 'file'}.${extensionForMime(mimetype)}`;
}

/** The event name, lower-cased, wherever this version of waapi put it. */
export function waEventName(body: any): string {
  return String(body?.event ?? body?.type ?? body?.data?.event ?? '').toLowerCase();
}

export function waInstanceId(body: any): string {
  return String(
    pick(body, ['instanceId'], ['data', 'instanceId'], ['instance', 'id'], ['data', 'instance', 'id']) ?? '',
  );
}

/**
 * Read a `message` / `message_create` webhook into our own shape. Returns null
 * when the payload has no usable message id or chat id — the caller acknowledges
 * and moves on; a half-read message must never be stored.
 */
export function parseWaMessage(body: any): ParsedWaMessage | null {
  const msg = pick(body, ['data', 'message'], ['data', 'data', 'message'], ['message'], ['data']) ?? {};
  if (typeof msg !== 'object') return null;

  const waMessageId = String(
    pick(msg, ['id', '_serialized'], ['_data', 'id', '_serialized'], ['id']) ?? '',
  );
  if (!waMessageId || waMessageId === '[object Object]') return null;

  const fromMe = pick(msg, ['fromMe'], ['id', 'fromMe'], ['_data', 'id', 'fromMe']) === true;
  const from = String(pick(msg, ['from'], ['_data', 'from']) ?? '');
  const to = String(pick(msg, ['to'], ['_data', 'to']) ?? '');
  const chatId = (fromMe ? to : from) || chatIdFromSerializedId(waMessageId) || '';
  if (!chatId.includes('@')) return null;

  const mediaRaw = pick(body, ['data', 'media'], ['data', 'data', 'media'], ['media']);
  let media: ParsedWaMedia | null = null;
  if (mediaRaw && typeof mediaRaw === 'object') {
    const mimetype = String(mediaRaw.mimetype ?? mediaRaw.mimeType ?? '');
    const b64 = typeof mediaRaw.data === 'string' ? mediaRaw.data : null;
    const failed = mediaRaw.status === 'error' || !!mediaRaw.error;
    if (mimetype || b64 || failed) {
      let data: Buffer | null = null;
      if (b64 && !failed) {
        try {
          data = Buffer.from(b64, 'base64');
          if (data.length === 0) data = null;
        } catch {
          data = null;
        }
      }
      media = {
        mimetype: mimetype || 'application/octet-stream',
        filename: typeof mediaRaw.filename === 'string' && mediaRaw.filename ? mediaRaw.filename : null,
        data,
        error: failed ? String(mediaRaw.detail ?? mediaRaw.error ?? 'The file could not be downloaded') : null,
      };
    }
  }

  const hasMedia = pick(msg, ['hasMedia'], ['_data', 'hasMedia']) === true || !!media?.data;
  // The docs' own sample carries a media object on a text message; only keep it
  // when the message says it has media or bytes actually arrived.
  if (!hasMedia) media = null;

  const tsRaw = Number(pick(msg, ['timestamp'], ['_data', 't'], ['t']) ?? 0);
  // WhatsApp timestamps are in SECONDS. Anything that small is seconds.
  const timestampMs = tsRaw > 0 ? (tsRaw < 1e11 ? tsRaw * 1000 : tsRaw) : Date.now();

  const text = String(pick(msg, ['body'], ['_data', 'body'], ['caption']) ?? '');
  const rawType = String(pick(msg, ['type'], ['_data', 'type']) ?? '');
  const name = pick(msg, ['_data', 'notifyName'], ['notifyName'], ['pushname'], ['_data', 'pushname']);

  return {
    waMessageId,
    chatId,
    fromMe,
    type: waMessageType(rawType, media?.mimetype),
    // A media message's `body` is sometimes the base64 thumbnail, never a caption
    // that long — drop it rather than show a wall of characters.
    text: hasMedia && text.length > 2000 && !/\s/.test(text) ? '' : text,
    timestampMs,
    displayName: typeof name === 'string' && name.trim() ? name.trim().slice(0, 80) : null,
    hasMedia,
    media,
  };
}

/**
 * Does [presented] match one of the configured webhook secrets? [configured] is
 * the raw env value: comma-separated so a secret can be rotated without a gap.
 * Unconfigured (or too short to be a secret) matches NOTHING — it must never
 * fall back to "open". Constant-time, so the secret cannot be guessed byte by
 * byte from response timing.
 */
export function waWebhookSecretOk(presented: string, configured: string | undefined | null): boolean {
  const secrets = (configured ?? '')
    .split(',')
    .map((s) => s.trim())
    .filter((s) => s.length >= 16);
  if (!presented || secrets.length === 0) return false;
  const a = crypto.createHash('sha256').update(presented).digest();
  let ok = false;
  for (const s of secrets) {
    const b = crypto.createHash('sha256').update(s).digest();
    if (crypto.timingSafeEqual(a, b)) ok = true;
  }
  return ok;
}

/** The events the inbox needs, alongside the ones the app already relied on. */
export const WAAPI_WEBHOOK_EVENTS = [
  'message',
  'message_create',
  'message_ack',
  'ready',
  'authenticated',
  'auth_failure',
  'disconnected',
  'qr',
  'loading_screen',
];
