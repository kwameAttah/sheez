import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantId, getTenantRoot, tenantStorage } from '../lib/tenant-context.js';
import {
  cleanFaceTemplates,
  codeKey,
  formatCardNumber,
  mintCardNumber,
  mintCheckInCode,
  resolveMethod,
  validCardKey,
  type CheckInMethod,
} from '../lib/meal-checkin.js';
import { AppError } from '../middleware/errorHandler.js';
import { featureFlagService } from './feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY, type Actor } from './meal-programme.service.js';
import { mealServingService, todayInAccra } from './meal-serving.service.js';
import { privateFiles, whatsappInboxService } from './whatsapp-inbox.service.js';
import { smsConfigService } from './sms-config.service.js';
import { isWithinQuietHours, warmupDailyCap, whatsappSentToday } from '../lib/whatsapp-guard.js';

/**
 * Meal programmes: how people check in for a meal (PRD section 8).
 *
 * The store picks one method (`settings/meal_checkin.method`); absent means the
 * name list, which is how every store started. Every method ends in the SAME
 * call, `mealServingService.serve`, so the one-meal-per-day rule, the balance
 * and the offline replay behave identically whichever way a person was
 * recognised. Nothing here charges on its own.
 *
 * What we hold per person, and what we do not:
 *   checkInCode    a random code printed as a QR. Not derived from the person.
 *   cardKey        the number on a card they carry.
 *   photo          a picture staff look at. Private storage, never a public URL.
 *   terminalUserId the number a fingerprint or face terminal knows them by.
 *
 * A TERMINAL's fingerprints and faces are never stored or sent here: it does
 * its own matching and tells us only "user 42 was recognised".
 *
 * The BIO_SCANNER method is the exception, decided by the owner on 2026-11-16
 * with the school's and parents' consent on file: the Foodbase scanner app
 * enrolls a face on a phone and keeps its TEMPLATES (lists of numbers from the
 * app's face model, not pictures) here, so any phone signed in to the store can
 * recognise the person, also with no connection. They live in their own
 * collection, never on the member record, and are read only by the scanner
 * app's own route:
 *
 *   mp_faces/{personId || memberId}  { templates: [{ v: number[192] }], ... }
 *   mp_devices/{id}              a registered terminal (programme, meal, name)
 *   mp_device_keys/{sha256(key)} TOP-LEVEL: key → store and device
 */

const KEYS = 'mp_device_keys';
const root = () => getTenantRoot();
const members = () => root().collection('mp_members');
const programmes = () => root().collection('mp_programmes');
const devices = () => root().collection('mp_devices');
const faces = () => root().collection('mp_faces');
/** A face follows the person to next term's copy of their record, like a card. */
const faceKey = (memberId: string, m: any) => (m?.personId as string) || memberId;
const settingsRef = () => root().collection('settings').doc('meal_checkin');
const deviceKeys = () => appDb().collection(KEYS);
const clean = (v: unknown, max = 120) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const sha = (s: string) => crypto.createHash('sha256').update(s).digest('hex');

const PHOTO_TYPES: Record<string, string> = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp' };

async function requireMember(id: string) {
  const ref = members().doc(id);
  const snap = await ref.get();
  if (!snap.exists) throw new AppError(404, 'That person is not on a programme');
  return { ref, data: snap.data() as any };
}

/**
 * One card, one person, across the whole store. The same person on another
 * programme (a record copied for a new term, sharing a `personId`) is not a
 * clash: the card follows its owner.
 */
async function assertFree(field: 'cardKey' | 'terminalUserId', value: string, exceptMemberId: string, programmeId?: string, personId?: string | null) {
  const snap = await members().where(field, '==', value).get();
  const self = personId || exceptMemberId;
  const clash = snap.docs.find((d) => {
    if (d.id === exceptMemberId) return false;
    const other = d.data() as any;
    if ((other.personId || d.id) === self) return false;
    return !programmeId || other.programmeId === programmeId;
  });
  if (clash) {
    const what = field === 'cardKey' ? 'That card' : 'That terminal number';
    throw new AppError(409, `${what} already belongs to ${(clash.data() as any).name}`, true, 'CODE_IN_USE');
  }
}

/** A card number nobody in the store holds yet. */
async function mintFreeCard() {
  for (let i = 0; i < 8; i++) {
    const key = mintCardNumber(crypto.randomBytes(16));
    const taken = await members().where('cardKey', '==', key).limit(1).get();
    if (taken.empty) return { key, shown: formatCardNumber(key) };
  }
  throw new AppError(503, 'Could not make a new card number. Try again.');
}

function mainParent(m: any) {
  const gs = (m.guardians ?? []) as Array<{ name: string; phone: string; primary?: boolean }>;
  return gs.find((g) => g.primary) ?? gs[0] ?? null;
}

/**
 * Send one person's QR code or meal card (a picture the app draws) to their
 * main parent, from the store's own number, through the WhatsApp inbox's own
 * send: charged like any WhatsApp message, refunded if refused, shown in Chat.
 * The campaign anti-ban limits apply. Refusals carry a code the app matches on.
 */
async function sendToParent(kind: 'QR' | 'CARD', memberId: string, file: { buffer: Buffer; mimetype: string }, actor: Actor) {
  const { ref, data } = await requireMember(memberId);
  if (data.status !== 'ACTIVE') throw new AppError(409, `${data.name} has left this programme`, true, 'MEMBER_INACTIVE');
  const parent = mainParent(data);
  if (!parent?.phone) throw new AppError(409, `${data.name} has no parent phone on file`, true, 'NO_PARENT_PHONE');
  if (file.mimetype !== 'image/png' || file.buffer.length === 0) {
    throw new AppError(400, kind === 'QR' ? 'The QR picture is missing' : 'The card picture is missing');
  }

  const status = await mealCheckInService.whatsappStatus();
  if (!status.connected) {
    throw new AppError(409, "The shop's WhatsApp number is not connected. Connect it in Messaging settings first.", true, 'WHATSAPP_NOT_CONNECTED');
  }
  if (!status.withinHours) {
    const h = (n: number) => `${String(n).padStart(2, '0')}:00`;
    throw new AppError(409, `WhatsApp messages go out between ${h(status.hours.start)} and ${h(status.hours.end)}. Send the rest then.`, true, 'WHATSAPP_QUIET_HOURS');
  }
  if (status.remainingToday <= 0) {
    throw new AppError(409, `Today's WhatsApp limit of ${status.dailyLimit} is used up. Send the rest tomorrow.`, true, 'WHATSAPP_DAILY_LIMIT');
  }

  // What the picture carries: the QR code, or the card number (minted if missing).
  let key: string;
  let shownCard = '';
  if (kind === 'QR') {
    key = data.checkInCode as string;
    if (!key) {
      key = mintCheckInCode(crypto.randomBytes(10));
      await ref.set({ checkInCode: key }, { merge: true });
    }
  } else {
    key = data.cardKey as string;
    shownCard = (data.cardNumber as string) || key;
    if (!key) {
      const card = await mintFreeCard();
      key = card.key;
      shownCard = card.shown;
      await ref.set({ cardKey: key, cardNumber: shownCard, cardMinted: true }, { merge: true });
    }
  }

  const [programme, store] = await Promise.all([
    programmes().doc(data.programmeId).get(),
    root().collection('settings').doc('store').get(),
  ]);
  const p = (programme.data() ?? {}) as any;
  const storeName = clean((store.data() as any)?.name, 80) || 'the canteen';
  const slot = ((p.slots ?? []) as Array<{ name: string }>).map((x) => x.name.toLowerCase()).join(' and ') || 'meals';
  const hello = clean(parent.name, 60) ? `Hello ${clean(parent.name, 60)}, ` : 'Hello, ';
  const where = `${clean(p.name, 80)} at ${clean(p.institutionName, 80)}${data.group ? ` (${data.group})` : ''}`;
  const caption =
    kind === 'QR'
      ? `${hello}this is ${data.name}'s meal code for ${where}. Show it at the ${storeName} counter to collect ${slot}. ` +
        `If it is lost, tell us and we will send a new one.`
      : `${hello}this is ${data.name}'s prepaid meal card for ${where}, card number ${shownCard}. ` +
        `The barcode on it is scanned at the ${storeName} counter to collect ${slot}. ` +
        `If the card is lost, tell us and we will issue a new one.`;

  const chat = await whatsappInboxService.openChatWithPhone(parent.phone);
  const safeName = String(data.name).replace(/[^A-Za-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40) || 'meal';
  await whatsappInboxService.sendFile(
    chat.id,
    { buffer: file.buffer, mimetype: 'image/png', originalname: `${safeName}-${kind === 'QR' ? 'meal-code' : 'meal-card'}.png` },
    caption,
    actor,
    kind === 'QR' ? { label: 'Meal QR code', source: 'MEAL_QR' } : { label: 'Meal card', source: 'MEAL_CARD' },
  );
  const at = Timestamp.now();
  const sentField = kind === 'QR' ? { qrSent: { at, to: parent.phone, code: key, by: actor } } : { cardSent: { at, to: parent.phone, key, by: actor } };
  await ref.set({ ...sentField, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
  return { memberId, sentAt: at.toDate().toISOString(), sentTo: parent.phone as string };
}

function deviceDto(id: string, d: any) {
  return {
    id,
    name: d.name as string,
    programmeId: d.programmeId as string,
    programmeName: (d.programmeName as string) ?? '',
    slotId: (d.slotId as string | null) ?? null,
    active: d.active !== false,
    lastSeenAt: (d.lastSeenAt as Timestamp | undefined)?.toDate().toISOString() ?? null,
    lastResult: (d.lastResult as string | null) ?? null,
  };
}

export const mealCheckInService = {
  // ── The store's choice ────────────────────────────────────────────────────

  async getSettings(): Promise<{ method: CheckInMethod }> {
    return { method: resolveMethod(((await settingsRef().get()).data() as any)?.method) };
  },

  async setSettings(input: { method: string }, actor: Actor) {
    const method = resolveMethod(input.method);
    if (method !== input.method) throw new AppError(400, 'Choose one of the check-in methods');
    await settingsRef().set({ method, updatedBy: actor, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { method };
  },

  // ── What identifies a person ──────────────────────────────────────────────

  /** A card number and/or the number a terminal knows the person by. Empty clears it. */
  async setIdentity(memberId: string, input: { cardNumber?: string | null; terminalUserId?: string | null }) {
    const { ref, data } = await requireMember(memberId);
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.cardNumber !== undefined) {
      const shown = clean(input.cardNumber, 40);
      const key = codeKey(shown);
      if (shown && !validCardKey(key)) throw new AppError(400, 'A card number needs at least 4 letters or digits');
      if (key) await assertFree('cardKey', key, memberId, undefined, data.personId);
      patch.cardNumber = shown || null;
      patch.cardKey = key || null;
      // A number typed in (a plastic tap card's own number) is not one we printed.
      patch.cardMinted = false;
    }
    if (input.terminalUserId !== undefined) {
      const id = clean(input.terminalUserId, 40);
      // A terminal's numbers are its own, so two programmes on two terminals may reuse one.
      if (id) await assertFree('terminalUserId', id, memberId, data.programmeId);
      patch.terminalUserId = id || null;
    }
    await ref.set(patch, { merge: true });
    return this.identity(memberId);
  },

  async identity(memberId: string) {
    const { data } = await requireMember(memberId);
    const face = await faces().doc(faceKey(memberId, data)).get();
    return {
      memberId,
      cardNumber: (data.cardNumber as string | null) ?? null,
      terminalUserId: (data.terminalUserId as string | null) ?? null,
      checkInCode: (data.checkInCode as string | null) ?? null,
      hasPhoto: !!data.photo?.path,
      hasFace: face.exists,
    };
  },

  // ── Faces enrolled with the scanner app (BIO_SCANNER) ─────────────────────

  /**
   * Enroll or re-capture a person's face from the scanner app. Templates only:
   * the reference picture, when one is sent, goes to the ordinary private photo
   * store. [consentAt] is when the person (or their parent) agreed on the phone.
   */
  async setFace(
    memberId: string,
    input: { templates: unknown; consentAt?: string | null; photo?: { buffer: Buffer; mimetype: string } | null },
    actor: Actor,
  ) {
    const { data } = await requireMember(memberId);
    if (data.status !== 'ACTIVE') throw new AppError(409, `${data.name} has left this programme`, true, 'MEMBER_INACTIVE');
    const templates = cleanFaceTemplates(input.templates);
    if (!templates) throw new AppError(400, 'The face capture is not valid. Capture it again.');
    const consent = input.consentAt ? new Date(input.consentAt) : null;
    const ref = faces().doc(faceKey(memberId, data));
    const before = await ref.get();
    await ref.set({
      memberId,
      programmeId: data.programmeId,
      // Firestore cannot hold a list of lists, so each template is wrapped.
      templates: templates.map((v) => ({ v })),
      count: templates.length,
      consentAt: consent && !Number.isNaN(consent.getTime()) ? Timestamp.fromDate(consent) : (before.data() as any)?.consentAt ?? null,
      enrolledBy: actor,
      enrolledAt: (before.data() as any)?.enrolledAt ?? FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    if (input.photo) await this.setPhoto(memberId, input.photo);
    return { memberId, hasFace: true, count: templates.length };
  },

  /** Remove a person's face templates. Their photo, card and code are untouched. */
  async removeFace(memberId: string) {
    const { data } = await requireMember(memberId);
    await faces().doc(faceKey(memberId, data)).delete();
    return { memberId, hasFace: false };
  },

  /**
   * Everyone active on a programme with the templates the scanner app matches
   * against, on the phone. Someone not enrolled has an empty list. Read only by
   * the scanner app: children's biometric data, so nothing else asks for it.
   */
  async faceRegister(programmeId: string) {
    const snap = await members().where('programmeId', '==', programmeId).get();
    const active = snap.docs.filter((d) => (d.data() as any).status === 'ACTIVE');
    const refs = active.map((d) => faces().doc(faceKey(d.id, d.data())));
    const faceDocs = refs.length ? await appDb().getAll(...refs) : [];
    return active
      .map((d, i) => {
        const m = d.data() as any;
        const f = faceDocs[i]?.data() as any;
        return {
          memberId: d.id,
          name: m.name as string,
          group: (m.group as string) ?? '',
          externalId: (m.externalId as string | null) ?? null,
          hasPhoto: !!m.photo?.path,
          templates: ((f?.templates ?? []) as Array<{ v: number[] }>).map((t) => t.v),
          enrolledAt: (f?.enrolledAt as Timestamp | undefined)?.toDate().toISOString() ?? null,
        };
      })
      .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));
  },

  /**
   * The QR code of everyone active on a programme, minted on first ask and
   * reused after, for printing. A code is random: it says nothing about the
   * person and can be replaced if a printout is lost.
   */
  async qrCodes(programmeId: string) {
    const snap = await members().where('programmeId', '==', programmeId).get();
    const out = [];
    for (const d of snap.docs) {
      const m = d.data() as any;
      if (m.status !== 'ACTIVE') continue;
      let code = m.checkInCode as string | undefined;
      if (!code) {
        code = mintCheckInCode(crypto.randomBytes(10));
        await d.ref.set({ checkInCode: code }, { merge: true });
      }
      const gs = (m.guardians ?? []) as Array<{ name: string; phone: string; primary?: boolean }>;
      const parent = gs.find((g) => g.primary) ?? gs[0] ?? null;
      // A send counts only for the code it carried: a replaced code is unsent.
      const sent = m.qrSent && m.qrSent.code === code ? m.qrSent : null;
      out.push({
        memberId: d.id,
        name: m.name as string,
        group: (m.group as string) ?? '',
        externalId: (m.externalId as string | null) ?? null,
        code,
        parentName: parent?.name ?? null,
        parentPhone: parent?.phone ?? null,
        sentAt: sent?.at ? (sent.at as Timestamp).toDate().toISOString() : null,
        sentTo: sent?.to ?? null,
      });
    }
    return out.sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));
  },

  /** A lost printout: the old code stops working at once. */
  async replaceQrCode(memberId: string) {
    const { ref } = await requireMember(memberId);
    const code = mintCheckInCode(crypto.randomBytes(10));
    await ref.set({ checkInCode: code, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { memberId, code };
  },

  // ── Prepaid meal cards ────────────────────────────────────────────────────

  /**
   * Everyone's meal card, like `qrCodes`: someone with no card number is given
   * one (16 digits, bank-card style, see lib/meal-checkin.ts) on first ask, and a
   * number staff already entered is kept as it is. The barcode printed on the
   * card is this number, so any handheld scanner reads it into the card station.
   */
  async cards(programmeId: string) {
    const snap = await members().where('programmeId', '==', programmeId).get();
    const out = [];
    for (const d of snap.docs) {
      const m = d.data() as any;
      if (m.status !== 'ACTIVE') continue;
      let key = m.cardKey as string | undefined;
      let shown = (m.cardNumber as string | undefined) || key;
      let minted = m.cardMinted === true;
      if (!key) {
        const card = await mintFreeCard();
        key = card.key;
        shown = card.shown;
        minted = true;
        await d.ref.set({ cardKey: key, cardNumber: shown, cardMinted: true }, { merge: true });
      }
      const parent = mainParent(m);
      // A send counts only for the number it carried: a replaced card is unsent.
      const sent = m.cardSent && m.cardSent.key === key ? m.cardSent : null;
      out.push({
        memberId: d.id,
        name: m.name as string,
        group: (m.group as string) ?? '',
        externalId: (m.externalId as string | null) ?? null,
        code: shown as string,
        cardKey: key,
        minted,
        parentName: parent?.name ?? null,
        parentPhone: parent?.phone ?? null,
        sentAt: sent?.at ? (sent.at as Timestamp).toDate().toISOString() : null,
        sentTo: sent?.to ?? null,
      });
    }
    return out.sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));
  },

  /** A lost card: a new number, and the old card stops working at once. */
  async replaceCard(memberId: string) {
    const { ref } = await requireMember(memberId);
    const card = await mintFreeCard();
    await ref.set(
      { cardKey: card.key, cardNumber: card.shown, cardMinted: true, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    return { memberId, cardNumber: card.shown };
  },

  // ── Photos ────────────────────────────────────────────────────────────────

  async setPhoto(memberId: string, file: { buffer: Buffer; mimetype: string }) {
    const { ref, data } = await requireMember(memberId);
    const ext = PHOTO_TYPES[file.mimetype];
    if (!ext) throw new AppError(400, 'Use a JPG, PNG or WebP picture');
    // An unguessable path, and never a public link: this is a child's face.
    const path = `mp-photos/${getTenantId()}/${data.programmeId}/${memberId}-${crypto.randomBytes(16).toString('hex')}.${ext}`;
    await privateFiles.save(path, file.buffer, file.mimetype);
    await ref.set({ photo: { path, mimetype: file.mimetype, at: Timestamp.now() }, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { memberId, hasPhoto: true };
  },

  /**
   * A copy of a photo for a record on another programme, under that record's own
   * private path, so removing one never takes the other's picture.
   */
  async copyPhoto(photo: { path: string; mimetype: string }, programmeId: string, memberId: string) {
    const ext = PHOTO_TYPES[photo.mimetype];
    if (!ext || !photo.path) return null;
    const path = `mp-photos/${getTenantId()}/${programmeId}/${memberId}-${crypto.randomBytes(16).toString('hex')}.${ext}`;
    await privateFiles.save(path, await privateFiles.read(photo.path), photo.mimetype);
    return { path, mimetype: photo.mimetype };
  },

  // ── Sending a QR code to a parent on WhatsApp ─────────────────────────────

  /**
   * Can the store send QR codes on WhatsApp right now, and how many more today?
   * The same anti-ban limits a campaign obeys (lib/whatsapp-guard.ts): sending
   * every parent their child's code is bulk, proactive sending, which is what
   * gets a number banned, even though each message is expected.
   */
  async whatsappStatus() {
    const [bundle, guard] = await Promise.all([smsConfigService.getWhatsappBundle(), smsConfigService.getWhatsappGuardContext()]);
    const now = new Date();
    const connected = !!(bundle.providerReady && bundle.isEnabled);
    const cap = warmupDailyCap(guard.connectedAt ? guard.connectedAt.toDate() : null, guard.dailyCapOverride, now);
    const sentToday = connected ? await whatsappSentToday(now) : 0;
    const hours = guard.quietHours ?? { start: 8, end: 20 };
    return {
      connected,
      number: bundle.senderId ?? null,
      dailyLimit: cap,
      sentToday,
      remainingToday: Math.max(0, cap - sentToday),
      withinHours: isWithinQuietHours(guard.quietHours, now),
      hours,
      priceCents: Math.round(Number(bundle.resellPrice ?? 0) * 100),
    };
  },

  /**
   * Send one person's QR code to their main parent from the store's own number.
   * The picture is drawn by the app (the same card it prints); the caption is
   * written here. It goes through the WhatsApp inbox's own send, so it is
   * charged like any WhatsApp message, refunded if refused, and shows in the
   * Chat thread with that parent. Refusals carry a code the app matches on.
   */
  async sendQrToParent(memberId: string, file: { buffer: Buffer; mimetype: string }, actor: Actor) {
    return sendToParent('QR', memberId, file, actor);
  },

  /** The same send for the prepaid meal card: its picture carries the barcode. */
  async sendCardToParent(memberId: string, file: { buffer: Buffer; mimetype: string }, actor: Actor) {
    return sendToParent('CARD', memberId, file, actor);
  },

  async removePhoto(memberId: string) {
    const { ref } = await requireMember(memberId);
    await ref.set({ photo: FieldValue.delete(), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { memberId, hasPhoto: false };
  },

  async readPhoto(memberId: string) {
    const { data } = await requireMember(memberId);
    if (!data.photo?.path) throw new AppError(404, 'No photo on file');
    return { buffer: await privateFiles.read(data.photo.path), mimetype: data.photo.mimetype as string };
  },

  // ── Checking in by a scanned code ─────────────────────────────────────────

  /**
   * A QR code or a card, scanned at the serving point. Finds whose it is ON
   * THIS PROGRAMME and records the meal by the ordinary serve. A device that
   * holds the serving list resolves the code itself and uses its offline queue;
   * this is the same thing for a caller that does not.
   */
  async checkInByCode(
    programmeId: string,
    input: { code: string; date: string; slotId: string; clientEventId?: string },
    actor: Actor,
    opts: { today?: string } = {},
  ) {
    const key = codeKey(input.code);
    if (!key) throw new AppError(400, 'Nothing was scanned');
    const [byQr, byCard] = await Promise.all([
      members().where('checkInCode', '==', key).get(),
      members().where('cardKey', '==', key).get(),
    ]);
    const hit = [...byQr.docs, ...byCard.docs].find((d) => (d.data() as any).programmeId === programmeId);
    if (!hit) throw new AppError(404, 'That code is not on this programme', true, 'UNKNOWN_CODE');
    const r = await mealServingService.serve(
      { programmeId, memberId: hit.id, date: input.date, slotId: input.slotId, clientEventId: input.clientEventId },
      actor,
      opts,
    );
    return { ...r, memberId: hit.id, memberName: (hit.data() as any).name as string };
  },

  // ── Fingerprint and face terminals ────────────────────────────────────────

  /**
   * Register a terminal for one programme (and one meal, when the programme has
   * several). The key is shown ONCE; only its hash is kept.
   */
  async addDevice(input: { name: string; programmeId: string; slotId?: string | null }, actor: Actor) {
    const name = clean(input.name, 60);
    if (!name) throw new AppError(400, 'Give the terminal a name');
    const pSnap = await programmes().doc(input.programmeId).get();
    const p = pSnap.data() as any;
    if (!pSnap.exists) throw new AppError(404, 'Programme not found');
    const slotId = input.slotId || null;
    if (slotId && !(p.slots ?? []).some((s: any) => s.id === slotId)) throw new AppError(400, 'That meal is not on this programme');
    const key = `fbt_${crypto.randomBytes(24).toString('base64url')}`;
    const ref = devices().doc();
    await ref.set({ name, programmeId: input.programmeId, programmeName: p.name, slotId, active: true, keyHash: sha(key), createdBy: actor, createdAt: FieldValue.serverTimestamp() });
    await deviceKeys().doc(sha(key)).set({ tenantId: getTenantId(), deviceId: ref.id, createdAt: FieldValue.serverTimestamp() });
    return { ...deviceDto(ref.id, (await ref.get()).data()), key };
  },

  async listDevices() {
    const snap = await devices().get();
    return snap.docs.map((d) => deviceDto(d.id, d.data())).sort((a, b) => a.name.localeCompare(b.name));
  },

  /** Switch a terminal off. Its key stops working at once. */
  async removeDevice(deviceId: string) {
    const ref = devices().doc(deviceId);
    const d = (await ref.get()).data() as any;
    if (!d) throw new AppError(404, 'Terminal not found');
    if (d.keyHash) await deviceKeys().doc(d.keyHash).delete();
    await ref.set({ active: false, keyHash: null }, { merge: true });
    return this.listDevices();
  },

  /**
   * A terminal reporting that it recognised someone. PUBLIC: the key is the
   * whole gate. It can do exactly one thing, record today's meal for a person
   * on its own programme, and it is told only that person's name back.
   */
  async terminalCheckIn(key: string, input: { userId: string; slotId?: string; eventId?: string }, opts: { today?: string } = {}) {
    const snap = await deviceKeys().doc(sha(String(key ?? ''))).get();
    const link = snap.data() as any;
    if (!snap.exists) throw new AppError(401, 'This terminal is not registered');
    return tenantStorage.run({ tenantId: link.tenantId, tenantSlug: '' }, async () => {
      if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) throw new AppError(401, 'This terminal is not registered');
      const dRef = devices().doc(link.deviceId);
      const device = (await dRef.get()).data() as any;
      if (!device || device.active === false) throw new AppError(401, 'This terminal is not registered');
      const note = (lastResult: string) => dRef.set({ lastSeenAt: FieldValue.serverTimestamp(), lastResult }, { merge: true });

      const userId = clean(input.userId, 40);
      const p = (await programmes().doc(device.programmeId).get()).data() as any;
      const slots: any[] = p?.slots ?? [];
      const slotId = device.slotId ?? input.slotId ?? (slots.length === 1 ? slots[0].id : null);
      if (!slotId) {
        await note('NO_MEAL_SET');
        throw new AppError(409, 'Set which meal this terminal serves', true, 'NO_MEAL_SET');
      }
      const mSnap = userId ? await members().where('terminalUserId', '==', userId).get() : null;
      const hit = mSnap?.docs.find((d) => (d.data() as any).programmeId === device.programmeId);
      if (!hit) {
        await note('UNKNOWN_USER');
        throw new AppError(404, 'That person is not on this programme', true, 'UNKNOWN_USER');
      }
      try {
        const r = await mealServingService.serve(
          { programmeId: device.programmeId, memberId: hit.id, date: opts.today ?? todayInAccra(), slotId, clientEventId: input.eventId ? `term:${link.deviceId}:${clean(input.eventId, 50)}` : undefined },
          { id: `terminal:${link.deviceId}`, name: device.name },
          opts,
        );
        await note(r.duplicate ? 'ALREADY_SERVED' : 'SERVED');
        return { result: r.duplicate ? ('ALREADY_SERVED' as const) : ('SERVED' as const), name: (hit.data() as any).name as string };
      } catch (e: any) {
        await note(e?.code ?? 'REFUSED');
        throw e;
      }
    });
  },
};
