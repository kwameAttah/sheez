import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { normalizeGhanaPhoneToE164 } from '../lib/phone.js';
import { applyReceipt, applyReceiptReversal, takeFromAdvance, type Balance } from '../lib/meal-balance.js';
import { AppError } from '../middleware/errorHandler.js';
import { UserRole } from '../constants/enums.js';
import { featureFlagService } from './feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY, mealProgrammeService, slotPriceOn, type Actor } from './meal-programme.service.js';
import { todayInAccra } from './meal-serving.service.js';
import { permissionService } from './permission.service.js';
import { setInboundAttachmentHook, whatsappInboxService } from './whatsapp-inbox.service.js';

/**
 * Meal programmes, step 4 of docs/prd/meal-programmes-prd.md: money in.
 *
 *   mp_claims/{id}        "somebody says they paid": a slip from WhatsApp, with
 *                         who sent it and which children it may be for.
 *   mp_receipts/{id}      money an accountant has VERIFIED against the bank or
 *                         MoMo statement, split across children.
 *   mp_receipt_refs/{k}   one doc per payment reference: the duplicate guard.
 *   mp_transfers/{id}     credit moved from one child to another.
 *   mp_refunds/{id}       credit paid back: requested, approved, paid, checked.
 *
 * The line this file exists to hold (finance review MP-024, MP-025, UAT-09):
 * A CLAIM IS NOT MONEY. A slip changes no balance and no child's standing.
 * Only `verify()` does, and only with the amount, date and reference the
 * accountant read off the statement — never off the picture.
 *
 * Also held here:
 *   - one payment reference can be verified once (UAT: duplicate reference);
 *   - a receipt's allocations add up to it, to the pesewa (UAT-08);
 *   - paying off what is owed never counts as revenue again: it only reduces
 *     arrears (UAT-10);
 *   - a transfer moves credit between children without changing the total
 *     (UAT-13); a refund's approval is not its payment (UAT-12);
 *   - whoever asked for a transfer or refund cannot approve it, unless nobody
 *     else in the business could.
 *
 * Nothing posts to the ledger from here: step 5 reads `mp_movements`.
 */

export type ClaimStatus = 'RECEIVED' | 'NEEDS_REVIEW' | 'VERIFIED' | 'REJECTED';
export type PayMethod = 'MOBILE_MONEY' | 'BANK_TRANSFER' | 'CASH' | 'CHEQUE' | 'OTHER';
export type RefundStatus = 'REQUESTED' | 'APPROVED' | 'REJECTED' | 'CANCELLED' | 'DISBURSED' | 'RECONCILED';

const root = () => getTenantRoot();
const claims = () => root().collection('mp_claims');
const receipts = () => root().collection('mp_receipts');
const receiptRefs = () => root().collection('mp_receipt_refs');
const transfers = () => root().collection('mp_transfers');
const refunds = () => root().collection('mp_refunds');
const members = () => root().collection('mp_members');
const balances = () => root().collection('mp_balances');
const movements = () => root().collection('mp_movements');
const programmes = () => root().collection('mp_programmes');

const iso = (t?: Timestamp | null) => (t ? t.toDate().toISOString() : null);
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const clean = (v: unknown, max = 200) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const balanceOf = (d: FirebaseFirestore.DocumentData | undefined): Balance => ({
  advanceCents: Number(d?.advanceCents ?? 0),
  arrearsCents: Number(d?.arrearsCents ?? 0),
});
const heldOf = (d: FirebaseFirestore.DocumentData | undefined) => Number(d?.refundHeldCents ?? 0);
const cents = (n: unknown, what: string) => {
  if (!Number.isInteger(n) || (n as number) <= 0) throw new AppError(400, `${what} must be more than zero`);
  return n as number;
};

/** "Txn 0012-AB 34" and "txn0012ab34" are the same reference. */
export const referenceKey = (raw: string) => raw.toUpperCase().replace(/[^A-Z0-9]/g, '');

/**
 * Does anyone other than [excludeUserId] hold [key]? When nobody does, the
 * business is one person and approving your own request is allowed, flagged.
 * Same provision, and same shape, as the ledger's journal approval.
 */
async function anotherHolderExists(key: string, excludeUserId: string): Promise<boolean> {
  const snap = await root().collection('users').where('isActive', '==', true).get();
  const cache = new Map<string, boolean>();
  for (const d of snap.docs) {
    if (d.id === excludeUserId) continue;
    const role = (d.data() as { role?: UserRole }).role;
    if (!role || role === UserRole.SYSTEM_ADMIN) continue;
    if (!cache.has(role)) cache.set(role, await permissionService.hasPermission(role, key));
    if (cache.get(role)) return true;
  }
  return false;
}

/** Refuse a second pair of eyes that is the first pair. Returns `selfApproved`. */
async function assertSecondPerson(requestedById: string, actor: Actor): Promise<boolean> {
  if (requestedById !== actor.id) return false;
  if (await anotherHolderExists('meal_programmes.approve', actor.id)) {
    throw new AppError(403, 'Someone other than the person who asked must approve this.', true, 'NEEDS_SECOND_PERSON');
  }
  return true;
}

function movement(
  memberId: string,
  programmeId: string,
  type: string,
  amountCents: number,
  deltas: { advance?: number; arrears?: number; held?: number },
  after: Balance & { heldCents: number },
  extra: Record<string, unknown>,
  actor: Actor,
) {
  return {
    memberId,
    programmeId,
    type,
    date: todayInAccra(),
    amountCents,
    advanceDeltaCents: deltas.advance ?? 0,
    arrearsDeltaCents: deltas.arrears ?? 0,
    heldDeltaCents: deltas.held ?? 0,
    advanceAfterCents: after.advanceCents,
    arrearsAfterCents: after.arrearsCents,
    heldAfterCents: after.heldCents,
    servingId: null,
    slotName: null,
    reason: null,
    ...extra,
    by: actor,
    at: FieldValue.serverTimestamp(),
  };
}

function claimDto(id: string, d: any) {
  return {
    id,
    status: d.status as ClaimStatus,
    source: d.source as string,
    chatId: (d.chatId as string | null) ?? null,
    hasAttachment: !!d.messageId && d.hasAttachment === true,
    senderPhone: (d.senderPhone as string | null) ?? null,
    senderName: (d.senderName as string | null) ?? null,
    note: (d.note as string) ?? '',
    guardianName: (d.guardianName as string | null) ?? null,
    candidates: (d.candidates as any[] | undefined) ?? [],
    receivedAt: iso(d.receivedAt),
    receiptId: (d.receiptId as string | null) ?? null,
    decidedBy: d.decided?.by?.name ?? null,
    decidedAt: iso(d.decided?.at),
    reason: (d.decided?.reason as string | null) ?? null,
  };
}

function receiptDto(id: string, d: any) {
  return {
    id,
    number: d.number as string,
    status: d.status as string,
    amountCents: Number(d.amountCents ?? 0),
    method: d.method as PayMethod,
    reference: (d.reference as string) ?? '',
    paidOn: d.paidOn as string,
    recipientAccount: (d.recipientAccount as string) ?? '',
    payerName: (d.payerName as string) ?? '',
    payerPhone: (d.payerPhone as string | null) ?? null,
    claimId: (d.claimId as string | null) ?? null,
    allocations: ((d.allocations as any[]) ?? []).map((a) => ({
      memberId: a.memberId,
      memberName: a.memberName,
      group: a.group,
      amountCents: a.amountCents,
      toArrearsCents: a.toArrearsCents,
      toAdvanceCents: a.toAdvanceCents,
    })),
    verifiedBy: d.verifiedBy?.name ?? '',
    verifiedAt: iso(d.verifiedAt),
    reversedBy: d.reversal?.by?.name ?? null,
    reversalReason: d.reversal?.reason ?? null,
  };
}

async function candidatesFor(phone: string | null) {
  const g = await mealProgrammeService.guardianByPhone(phone);
  if (!g) return { guardianName: null as string | null, candidates: [] as any[] };
  return {
    guardianName: g.name || null,
    candidates: g.wards
      .filter((w) => w.status === 'ACTIVE')
      .map((w) => ({ memberId: w.memberId, name: w.name, group: w.group, programmeId: w.programmeId, programmeName: w.programmeName })),
  };
}

export interface AllocationInput {
  memberId: string;
  amountCents: number;
  /** Default true: pay off what is owed before adding to the advance (MP-026). */
  settleArrearsFirst?: boolean;
}

export interface VerifyInput {
  claimId?: string;
  amountCents: number;
  method: PayMethod;
  reference?: string;
  /** The day the money arrived, off the statement. */
  paidOn: string;
  recipientAccount?: string;
  payerName?: string;
  payerPhone?: string;
  allocations: AllocationInput[];
}

export const mealPaymentsService = {
  // ── Claims ────────────────────────────────────────────────────────────────

  /**
   * Put a WhatsApp message on the claims list. Idempotent per message: the id
   * is derived from it, so a replayed webhook or a second click adds nothing.
   * [auto] claims are only made for a sender who IS a guardian; staff can add
   * anyone's by hand.
   */
  async claimFromMessage(
    input: { chatDocId: string; messageDocId: string; senderPhone: string | null; senderName?: string | null; note?: string; hasAttachment: boolean; receivedAtMs?: number },
    opts: { auto: boolean },
  ) {
    const { guardianName, candidates } = await candidatesFor(input.senderPhone);
    if (opts.auto && candidates.length === 0) return null;
    const id = `wa_${crypto.createHash('sha256').update(`${input.chatDocId}|${input.messageDocId}`).digest('hex').slice(0, 32)}`;
    const ref = claims().doc(id);
    const created = await appDb().runTransaction(async (t) => {
      if ((await t.get(ref)).exists) return false;
      t.set(ref, {
        source: 'WHATSAPP',
        chatId: input.chatDocId,
        messageId: input.messageDocId,
        hasAttachment: input.hasAttachment,
        senderPhone: input.senderPhone,
        senderName: clean(input.senderName, 80) || null,
        note: clean(input.note, 500),
        guardianName,
        candidates,
        // Nobody to match it to yet: it still goes on the list, marked.
        status: candidates.length > 0 ? 'RECEIVED' : 'NEEDS_REVIEW',
        receivedAt: input.receivedAtMs ? Timestamp.fromMillis(input.receivedAtMs) : FieldValue.serverTimestamp(),
        receiptId: null,
        decided: null,
        createdAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
    return { id, created };
  },

  async listClaims(input: { status?: 'OPEN' | 'DONE' } = {}) {
    const snap = await claims().get();
    const rows = snap.docs.map((d) => claimDto(d.id, d.data()));
    const open = (c: { status: ClaimStatus }) => c.status === 'RECEIVED' || c.status === 'NEEDS_REVIEW';
    const filtered = input.status === 'OPEN' ? rows.filter(open) : input.status === 'DONE' ? rows.filter((c) => !open(c)) : rows;
    return {
      // Oldest first while open (the one waiting longest is on top), newest
      // first once decided.
      items: filtered.sort((a, b) =>
        input.status === 'DONE' ? (b.receivedAt ?? '').localeCompare(a.receivedAt ?? '') : (a.receivedAt ?? '').localeCompare(b.receivedAt ?? ''),
      ),
      counts: { open: rows.filter(open).length, needsReview: rows.filter((c) => c.status === 'NEEDS_REVIEW').length },
    };
  },

  async getClaim(id: string) {
    const snap = await claims().doc(id).get();
    if (!snap.exists) throw new AppError(404, 'Claim not found');
    const d = snap.data() as any;
    // The household as it stands NOW (a child may have been added since).
    const household = d.senderPhone ? await this.household(d.senderPhone) : { guardianName: null, wards: [] };
    return { ...claimDto(id, d), household };
  },

  /** The slip itself. Served to finance staff who may not have inbox access. */
  async claimAttachment(id: string) {
    const snap = await claims().doc(id).get();
    const d = snap.data() as any;
    if (!snap.exists || !d.chatId || !d.messageId) throw new AppError(404, 'This claim has no attachment');
    return whatsappInboxService.readMedia(d.chatId, d.messageId);
  },

  async rejectClaim(id: string, reason: string, actor: Actor) {
    const why = clean(reason);
    if (why.length < 3) throw new AppError(400, 'Say why this claim is rejected');
    const ref = claims().doc(id);
    await appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Claim not found');
      const status = (snap.data() as any).status as ClaimStatus;
      if (status === 'VERIFIED') throw new AppError(409, 'This claim has already been verified');
      t.set(ref, { status: 'REJECTED', decided: { by: actor, at: Timestamp.now(), reason: why } }, { merge: true });
    });
    return this.getClaim(id);
  },

  /** A guardian's children with what each has paid ahead and owes. */
  async household(phone: string) {
    const g = await mealProgrammeService.guardianByPhone(phone);
    if (!g) return { guardianName: null as string | null, wards: [] as any[] };
    const snaps = await appDb().getAll(...g.wards.map((w) => balances().doc(w.memberId)));
    return {
      guardianName: g.name || null,
      wards: g.wards.map((w, i) => ({
        ...w,
        ...balanceOf(snaps[i].data()),
        refundHeldCents: heldOf(snaps[i].data()),
      })),
    };
  },

  /** Find any member by name, number or guardian phone, across programmes. */
  async searchMembers(q: string) {
    const needle = clean(q, 60).toLowerCase();
    if (needle.length < 2) return [];
    const digits = needle.replace(/\D/g, '').replace(/^0/, '');
    const [memberSnap, progSnap] = await Promise.all([members().get(), programmes().get()]);
    const prog = new Map(progSnap.docs.map((d) => [d.id, (d.data() as any).name as string]));
    const hits = memberSnap.docs
      .map((d) => ({ id: d.id, m: d.data() as any }))
      .filter(
        (x) =>
          String(x.m.nameLower ?? '').includes(needle) ||
          String(x.m.externalId ?? '').toLowerCase().includes(needle) ||
          (digits.length >= 4 && (x.m.guardianPhones ?? []).some((p: string) => p.replace(/\D/g, '').includes(digits))),
      )
      .slice(0, 20);
    const bals = hits.length ? await appDb().getAll(...hits.map((h) => balances().doc(h.id))) : [];
    return hits.map((h, i) => ({
      memberId: h.id,
      name: h.m.name,
      group: h.m.group,
      status: h.m.status,
      programmeId: h.m.programmeId,
      programmeName: prog.get(h.m.programmeId) ?? '',
      ...balanceOf(bals[i]?.data()),
    }));
  },

  // ── Verified receipts ─────────────────────────────────────────────────────

  /**
   * Record money the accountant has seen on the statement, and split it across
   * children. One transaction: the duplicate guard, the receipt, every child's
   * balance and movement, and the claim's outcome. All of it or none of it.
   */
  async verify(input: VerifyInput, actor: Actor) {
    const amountCents = cents(input.amountCents, 'The amount');
    if (!DATE.test(input.paidOn)) throw new AppError(400, 'Enter the date the money arrived');
    if (input.paidOn > todayInAccra()) throw new AppError(400, 'The payment date cannot be in the future');
    const reference = clean(input.reference, 80);
    const needsRef = input.method === 'MOBILE_MONEY' || input.method === 'BANK_TRANSFER' || input.method === 'CHEQUE';
    if (needsRef && referenceKey(reference).length < 4) {
      throw new AppError(400, 'Enter the transaction reference from the statement');
    }
    if (input.allocations.length === 0) throw new AppError(400, 'Choose who this payment is for');
    const seen = new Set<string>();
    let total = 0;
    for (const a of input.allocations) {
      cents(a.amountCents, 'Each amount');
      if (seen.has(a.memberId)) throw new AppError(400, 'A child is listed twice');
      seen.add(a.memberId);
      total += a.amountCents;
    }
    // To the pesewa. Nothing is left unallocated and nothing is invented.
    if (total !== amountCents) {
      throw new AppError(400, `The amounts add up to ${(total / 100).toFixed(2)}, not ${(amountCents / 100).toFixed(2)}`, true, 'ALLOCATION_MISMATCH');
    }

    const receiptRef = receipts().doc();
    const refKey = referenceKey(reference);
    const guardRef = refKey ? receiptRefs().doc(`${input.method}__${refKey}`) : null;
    const claimRef = input.claimId ? claims().doc(input.claimId) : null;
    const number = `MPR-${input.paidOn.replace(/-/g, '')}-${receiptRef.id.slice(0, 5).toUpperCase()}`;

    await appDb().runTransaction(async (t) => {
      const memberRefs = input.allocations.map((a) => members().doc(a.memberId));
      const balanceRefs = input.allocations.map((a) => balances().doc(a.memberId));
      const [guardSnap, claimSnap, memberSnaps, balanceSnaps] = await Promise.all([
        guardRef ? t.get(guardRef) : Promise.resolve(null),
        claimRef ? t.get(claimRef) : Promise.resolve(null),
        Promise.all(memberRefs.map((r) => t.get(r))),
        Promise.all(balanceRefs.map((r) => t.get(r))),
      ]);
      if (guardSnap?.exists) {
        const prior = guardSnap.data() as any;
        throw new AppError(409, `Reference ${reference} was already recorded on ${prior.paidOn} (receipt ${prior.number})`, true, 'DUPLICATE_REFERENCE');
      }
      if (claimRef) {
        if (!claimSnap?.exists) throw new AppError(404, 'Claim not found');
        const status = (claimSnap.data() as any).status as ClaimStatus;
        if (status === 'VERIFIED') throw new AppError(409, 'This claim has already been verified', true, 'CLAIM_ALREADY_VERIFIED');
        if (status === 'REJECTED') throw new AppError(409, 'This claim was rejected');
      }

      const allocations: any[] = [];
      input.allocations.forEach((a, i) => {
        const snap = memberSnaps[i];
        if (!snap.exists) throw new AppError(404, 'One of the children was not found');
        const m = snap.data() as any;
        const before = balanceOf(balanceSnaps[i].data());
        const held = heldOf(balanceSnaps[i].data());
        const r = applyReceipt(before, a.amountCents, { settleArrearsFirst: a.settleArrearsFirst !== false });
        allocations.push({
          memberId: a.memberId,
          memberName: m.name,
          group: m.group,
          programmeId: m.programmeId,
          amountCents: a.amountCents,
          toArrearsCents: r.toArrearsCents,
          toAdvanceCents: r.toAdvanceCents,
        });
        t.set(balanceRefs[i], { programmeId: m.programmeId, ...r.next, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
        t.set(
          movements().doc(`${receiptRef.id}__${a.memberId}`),
          movement(a.memberId, m.programmeId, 'PAYMENT_VERIFIED', a.amountCents, { advance: r.toAdvanceCents, arrears: -r.toArrearsCents }, { ...r.next, heldCents: held }, { receiptId: receiptRef.id, reason: `Receipt ${number}` }, actor),
        );
      });

      const phone = input.payerPhone ? normalizeGhanaPhoneToE164(input.payerPhone) : null;
      t.set(receiptRef, {
        number,
        status: 'POSTED',
        amountCents,
        method: input.method,
        reference,
        referenceKey: refKey,
        paidOn: input.paidOn,
        recipientAccount: clean(input.recipientAccount, 80),
        payerName: clean(input.payerName, 120),
        payerPhone: phone ?? (claimSnap?.data() as any)?.senderPhone ?? null,
        claimId: input.claimId ?? null,
        allocations,
        memberIds: allocations.map((a) => a.memberId),
        verifiedBy: actor,
        verifiedAt: FieldValue.serverTimestamp(),
        reversal: null,
      });
      if (guardRef) t.set(guardRef, { receiptId: receiptRef.id, number, paidOn: input.paidOn, at: FieldValue.serverTimestamp() });
      if (claimRef) {
        t.set(claimRef, { status: 'VERIFIED', receiptId: receiptRef.id, decided: { by: actor, at: Timestamp.now(), reason: null } }, { merge: true });
      }
    });
    return receiptDto(receiptRef.id, (await receiptRef.get()).data());
  },

  async listReceipts() {
    const snap = await receipts().get();
    return snap.docs.map((d) => receiptDto(d.id, d.data())).sort((a, b) => (b.verifiedAt ?? '').localeCompare(a.verifiedAt ?? '')).slice(0, 500);
  },

  /**
   * The bank took the money back, or the receipt was recorded in error. A
   * separate correcting event (MP state machine): the receipt stays, marked
   * REVERSED; its reference is freed so the right entry can be made.
   */
  async reverseReceipt(id: string, reason: string, actor: Actor) {
    const why = clean(reason);
    if (why.length < 3) throw new AppError(400, 'Say why this receipt is being reversed');
    const ref = receipts().doc(id);
    await appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Receipt not found');
      const r = snap.data() as any;
      if (r.status === 'REVERSED') return;
      const balanceRefs = (r.allocations as any[]).map((a) => balances().doc(a.memberId));
      const balSnaps = await Promise.all(balanceRefs.map((b) => t.get(b)));
      (r.allocations as any[]).forEach((a, i) => {
        const before = balanceOf(balSnaps[i].data());
        const held = heldOf(balSnaps[i].data());
        const x = applyReceiptReversal(before, a);
        t.set(balanceRefs[i], { ...x.next, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
        t.set(
          movements().doc(`${id}__${a.memberId}__reverse`),
          movement(a.memberId, a.programmeId, 'PAYMENT_REVERSED', a.amountCents, { advance: -x.advanceTakenCents, arrears: x.newArrearsCents }, { ...x.next, heldCents: held }, { receiptId: id, reason: why }, actor),
        );
      });
      t.set(ref, { status: 'REVERSED', reversal: { by: actor, at: Timestamp.now(), reason: why } }, { merge: true });
      if (r.referenceKey) t.delete(receiptRefs().doc(`${r.method}__${r.referenceKey}`));
      // The claim is open again: the slip is still unproven.
      if (r.claimId) t.set(claims().doc(r.claimId), { status: 'NEEDS_REVIEW', receiptId: null }, { merge: true });
    });
    return receiptDto(id, (await ref.get()).data());
  },

  // ── Statements ────────────────────────────────────────────────────────────

  /**
   * Everything a guardian is entitled to see, and nothing about anyone else's
   * child (MP-028, UAT-22): each of THEIR wards with its balance and its
   * movements in the period.
   */
  async guardianStatement(phone: string, input: { from?: string; to?: string } = {}) {
    const house = await this.household(phone);
    if (house.wards.length === 0) throw new AppError(404, 'No children are linked to that number');
    const from = input.from && DATE.test(input.from) ? input.from : '0000-00-00';
    const to = input.to && DATE.test(input.to) ? input.to : '9999-99-99';
    const wards = [];
    for (const w of house.wards) {
      const snap = await movements().where('memberId', '==', w.memberId).get();
      const items = snap.docs
        .map((d) => d.data() as any)
        .filter((x) => x.date >= from && x.date <= to)
        .map((x) => ({
          type: x.type as string,
          date: x.date as string,
          amountCents: Number(x.amountCents ?? 0),
          advanceDeltaCents: Number(x.advanceDeltaCents ?? 0),
          arrearsDeltaCents: Number(x.arrearsDeltaCents ?? 0),
          slotName: x.slotName ?? null,
          reason: x.reason ?? null,
          at: iso(x.at),
        }))
        .sort((a, b) => (a.at ?? '').localeCompare(b.at ?? ''));
      wards.push({
        ...w,
        mealsCollected: items.filter((i) => i.type === 'MEAL_SERVED').length - items.filter((i) => i.type === 'MEAL_REVERSED').length,
        paidCents: items.filter((i) => i.type === 'PAYMENT_VERIFIED').reduce((s, i) => s + i.amountCents, 0),
        movements: items,
      });
    }
    return {
      guardianName: house.guardianName,
      from: input.from ?? null,
      to: input.to ?? null,
      totals: {
        advanceCents: wards.reduce((s, w) => s + w.advanceCents, 0),
        arrearsCents: wards.reduce((s, w) => s + w.arrearsCents, 0),
        refundHeldCents: wards.reduce((s, w) => s + w.refundHeldCents, 0),
      },
      wards,
    };
  },

  /**
   * What to ask each guardian for, for a period (MP-021). A REQUEST, not a
   * charge: it changes nothing and posts nothing. For each child: the meals
   * the period could hold at today's prices, plus what is owed, less what is
   * already paid ahead.
   */
  async fundingRequests(programmeId: string, input: { from: string; to: string }) {
    if (!DATE.test(input.from) || !DATE.test(input.to) || input.to < input.from) throw new AppError(400, 'Choose a valid period');
    const pSnap = await programmes().doc(programmeId).get();
    if (!pSnap.exists) throw new AppError(404, 'Programme not found');
    const p = pSnap.data() as any;
    let periodCents = 0;
    let days = 0;
    for (let ms = Date.parse(`${input.from}T00:00:00Z`); ms <= Date.parse(`${input.to}T00:00:00Z`) && days < 400; ms += 86_400_000) {
      const day = new Date(ms).toISOString().slice(0, 10);
      const weekday = ((new Date(ms).getUTCDay() + 6) % 7) + 1;
      if (!(p.weekdays ?? [1, 2, 3, 4, 5]).includes(weekday)) continue;
      if (day < p.startDate || (p.endDate && day > p.endDate)) continue;
      days++;
      for (const s of p.slots ?? []) periodCents += slotPriceOn(s, day) ?? 0;
    }
    const [memberSnap, balSnap] = await Promise.all([
      members().where('programmeId', '==', programmeId).get(),
      balances().where('programmeId', '==', programmeId).get(),
    ]);
    const bal = new Map(balSnap.docs.map((d) => [d.id, balanceOf(d.data())]));
    const byGuardian = new Map<string, { phone: string | null; name: string; children: any[]; totalCents: number }>();
    for (const d of memberSnap.docs) {
      const m = d.data() as any;
      if (m.status !== 'ACTIVE') continue;
      const b = bal.get(d.id) ?? { advanceCents: 0, arrearsCents: 0 };
      const askCents = Math.max(0, periodCents + b.arrearsCents - b.advanceCents);
      const g = (m.guardians ?? []).find((x: any) => x.primary) ?? (m.guardians ?? [])[0];
      const key = g?.phone ?? `none:${d.id}`;
      const entry = byGuardian.get(key) ?? { phone: g?.phone ?? null, name: g?.name ?? '', children: [], totalCents: 0 };
      entry.children.push({ memberId: d.id, name: m.name, group: m.group, periodCents, advanceCents: b.advanceCents, arrearsCents: b.arrearsCents, askCents });
      entry.totalCents += askCents;
      byGuardian.set(key, entry);
    }
    return {
      from: input.from,
      to: input.to,
      servingDays: days,
      perChildPeriodCents: periodCents,
      requests: [...byGuardian.values()].sort((a, b) => b.totalCents - a.totalCents),
    };
  },

  // ── Transfers between children ────────────────────────────────────────────

  async requestTransfer(input: { fromMemberId: string; toMemberId: string; amountCents: number; reason: string }, actor: Actor) {
    const amountCents = cents(input.amountCents, 'The amount');
    const why = clean(input.reason);
    if (why.length < 3) throw new AppError(400, 'Say why this credit is being moved');
    if (input.fromMemberId === input.toMemberId) throw new AppError(400, 'Choose two different children');
    const [from, to, bal] = await Promise.all([
      members().doc(input.fromMemberId).get(),
      members().doc(input.toMemberId).get(),
      balances().doc(input.fromMemberId).get(),
    ]);
    if (!from.exists || !to.exists) throw new AppError(404, 'Child not found');
    const f = from.data() as any;
    const tt = to.data() as any;
    // Safe default until the client signs a wider rule: credit moves only
    // between children who share a guardian.
    const shared = (f.guardianPhones ?? []).some((p: string) => (tt.guardianPhones ?? []).includes(p));
    if (!shared) throw new AppError(409, 'Credit can only move between children of the same parent or guardian.', true, 'NOT_SAME_HOUSEHOLD');
    const check = takeFromAdvance(balanceOf(bal.data()), amountCents);
    if (!check.ok) throw new AppError(409, `${f.name} has only ${(check.availableCents / 100).toFixed(2)} paid ahead`, true, 'INSUFFICIENT_ADVANCE');
    const ref = transfers().doc();
    await ref.set({
      fromMemberId: input.fromMemberId,
      fromName: f.name,
      toMemberId: input.toMemberId,
      toName: tt.name,
      amountCents,
      reason: why,
      status: 'REQUESTED',
      requestedBy: actor,
      requestedAt: FieldValue.serverTimestamp(),
      decided: null,
    });
    return this._transferDto(ref.id, (await ref.get()).data());
  },

  _transferDto(id: string, d: any) {
    return {
      id,
      fromMemberId: d.fromMemberId,
      fromName: d.fromName,
      toMemberId: d.toMemberId,
      toName: d.toName,
      amountCents: d.amountCents,
      reason: d.reason,
      status: d.status as string,
      requestedBy: d.requestedBy?.name ?? '',
      requestedAt: iso(d.requestedAt),
      decidedBy: d.decided?.by?.name ?? null,
      selfApproved: d.decided?.selfApproved === true,
    };
  },

  async decideTransfer(id: string, approve: boolean, actor: Actor, note = '') {
    const ref = transfers().doc(id);
    const pre = await ref.get();
    if (!pre.exists) throw new AppError(404, 'Transfer not found');
    const selfApproved = approve ? await assertSecondPerson((pre.data() as any).requestedBy?.id, actor) : false;
    await appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      const x = snap.data() as any;
      if (x.status !== 'REQUESTED') throw new AppError(409, 'This transfer has already been decided');
      const decided = { by: actor, at: Timestamp.now(), note: clean(note), selfApproved };
      if (!approve) {
        t.set(ref, { status: 'REJECTED', decided }, { merge: true });
        return;
      }
      const fromRef = balances().doc(x.fromMemberId);
      const toRef = balances().doc(x.toMemberId);
      const [fromBal, toBal, fromM, toM] = await Promise.all([t.get(fromRef), t.get(toRef), t.get(members().doc(x.fromMemberId)), t.get(members().doc(x.toMemberId))]);
      const take = takeFromAdvance(balanceOf(fromBal.data()), x.amountCents);
      // The money may have been eaten since it was asked for.
      if (!take.ok) throw new AppError(409, `${x.fromName} now has only ${(take.availableCents / 100).toFixed(2)} paid ahead`, true, 'INSUFFICIENT_ADVANCE');
      const toBefore = balanceOf(toBal.data());
      const toAfter: Balance = { advanceCents: toBefore.advanceCents + x.amountCents, arrearsCents: toBefore.arrearsCents };
      const fp = (fromM.data() as any).programmeId;
      const tp = (toM.data() as any).programmeId;
      t.set(fromRef, { programmeId: fp, ...take.next, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      t.set(toRef, { programmeId: tp, ...toAfter, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      t.set(movements().doc(`${id}__out`), movement(x.fromMemberId, fp, 'ADVANCE_TRANSFER_OUT', x.amountCents, { advance: -x.amountCents }, { ...take.next, heldCents: heldOf(fromBal.data()) }, { transferId: id, reason: `To ${x.toName}: ${x.reason}` }, actor));
      t.set(movements().doc(`${id}__in`), movement(x.toMemberId, tp, 'ADVANCE_TRANSFER_IN', x.amountCents, { advance: x.amountCents }, { ...toAfter, heldCents: heldOf(toBal.data()) }, { transferId: id, reason: `From ${x.fromName}: ${x.reason}` }, actor));
      t.set(ref, { status: 'APPLIED', decided }, { merge: true });
    });
    return this._transferDto(id, (await ref.get()).data());
  },

  // ── Refunds ───────────────────────────────────────────────────────────────

  _refundDto(id: string, d: any) {
    return {
      id,
      memberId: d.memberId,
      memberName: d.memberName,
      amountCents: d.amountCents,
      reason: d.reason,
      payTo: d.payTo ?? '',
      status: d.status as RefundStatus,
      requestedBy: d.requestedBy?.name ?? '',
      requestedAt: iso(d.requestedAt),
      approvedBy: d.approved?.by?.name ?? null,
      selfApproved: d.approved?.selfApproved === true,
      disbursedBy: d.disbursed?.by?.name ?? null,
      disbursedOn: d.disbursed?.paidOn ?? null,
      disbursementReference: d.disbursed?.reference ?? null,
      reconciledBy: d.reconciled?.by?.name ?? null,
    };
  },

  /** Asking changes nothing: the money stays the child's, and stays spendable. */
  async requestRefund(input: { memberId: string; amountCents: number; reason: string; payTo?: string }, actor: Actor) {
    const amountCents = cents(input.amountCents, 'The amount');
    const why = clean(input.reason);
    if (why.length < 3) throw new AppError(400, 'Say why this refund is being asked for');
    const [m, bal] = await Promise.all([members().doc(input.memberId).get(), balances().doc(input.memberId).get()]);
    if (!m.exists) throw new AppError(404, 'Child not found');
    const check = takeFromAdvance(balanceOf(bal.data()), amountCents);
    if (!check.ok) throw new AppError(409, `Only ${(check.availableCents / 100).toFixed(2)} is paid ahead and can be refunded`, true, 'INSUFFICIENT_ADVANCE');
    const ref = refunds().doc();
    await ref.set({
      memberId: input.memberId,
      memberName: (m.data() as any).name,
      programmeId: (m.data() as any).programmeId,
      amountCents,
      reason: why,
      payTo: clean(input.payTo, 120),
      status: 'REQUESTED',
      requestedBy: actor,
      requestedAt: FieldValue.serverTimestamp(),
    });
    return this._refundDto(ref.id, (await ref.get()).data());
  },

  /**
   * Approve (the money is set aside so it cannot be eaten while it waits to be
   * paid out) or reject. APPROVAL IS NOT PAYMENT: no money has left.
   */
  async decideRefund(id: string, approve: boolean, actor: Actor) {
    const ref = refunds().doc(id);
    const pre = await ref.get();
    if (!pre.exists) throw new AppError(404, 'Refund not found');
    const selfApproved = approve ? await assertSecondPerson((pre.data() as any).requestedBy?.id, actor) : false;
    await appDb().runTransaction(async (t) => {
      const x = (await t.get(ref)).data() as any;
      if (x.status !== 'REQUESTED') throw new AppError(409, 'This refund has already been decided');
      if (!approve) {
        t.set(ref, { status: 'REJECTED', approved: { by: actor, at: Timestamp.now(), selfApproved: false } }, { merge: true });
        return;
      }
      const balRef = balances().doc(x.memberId);
      const snap = await t.get(balRef);
      const take = takeFromAdvance(balanceOf(snap.data()), x.amountCents);
      if (!take.ok) throw new AppError(409, `Only ${(take.availableCents / 100).toFixed(2)} is still paid ahead`, true, 'INSUFFICIENT_ADVANCE');
      const held = heldOf(snap.data()) + x.amountCents;
      t.set(balRef, { ...take.next, refundHeldCents: held, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      t.set(movements().doc(`${id}__approved`), movement(x.memberId, x.programmeId, 'REFUND_APPROVED', x.amountCents, { advance: -x.amountCents, held: x.amountCents }, { ...take.next, heldCents: held }, { refundId: id, reason: x.reason }, actor));
      t.set(ref, { status: 'APPROVED', approved: { by: actor, at: Timestamp.now(), selfApproved } }, { merge: true });
    });
    return this._refundDto(id, (await ref.get()).data());
  },

  /** An approved refund that will not be paid after all: the money goes back. */
  async cancelRefund(id: string, reason: string, actor: Actor) {
    const why = clean(reason);
    if (why.length < 3) throw new AppError(400, 'Say why this refund is cancelled');
    const ref = refunds().doc(id);
    await appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Refund not found');
      const x = snap.data() as any;
      if (x.status === 'REQUESTED') {
        t.set(ref, { status: 'CANCELLED', cancelled: { by: actor, at: Timestamp.now(), reason: why } }, { merge: true });
        return;
      }
      if (x.status !== 'APPROVED') throw new AppError(409, 'Only a refund that has not been paid out can be cancelled');
      const balRef = balances().doc(x.memberId);
      const b = await t.get(balRef);
      const before = balanceOf(b.data());
      const held = Math.max(0, heldOf(b.data()) - x.amountCents);
      const after: Balance = { advanceCents: before.advanceCents + x.amountCents, arrearsCents: before.arrearsCents };
      t.set(balRef, { ...after, refundHeldCents: held, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      t.set(movements().doc(`${id}__cancelled`), movement(x.memberId, x.programmeId, 'REFUND_CANCELLED', x.amountCents, { advance: x.amountCents, held: -x.amountCents }, { ...after, heldCents: held }, { refundId: id, reason: why }, actor));
      t.set(ref, { status: 'CANCELLED', cancelled: { by: actor, at: Timestamp.now(), reason: why } }, { merge: true });
    });
    return this._refundDto(id, (await ref.get()).data());
  },

  /** The money has actually gone out: say when, how, and under what reference. */
  async disburseRefund(id: string, input: { paidOn: string; method: PayMethod; reference?: string }, actor: Actor) {
    if (!DATE.test(input.paidOn) || input.paidOn > todayInAccra()) throw new AppError(400, 'Enter the date the refund was paid');
    const reference = clean(input.reference, 80);
    if (input.method !== 'CASH' && referenceKey(reference).length < 4) throw new AppError(400, 'Enter the transaction reference');
    const ref = refunds().doc(id);
    await appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Refund not found');
      const x = snap.data() as any;
      if (x.status !== 'APPROVED') throw new AppError(409, 'Only an approved refund can be paid out', true, 'REFUND_NOT_APPROVED');
      const balRef = balances().doc(x.memberId);
      const b = await t.get(balRef);
      const held = Math.max(0, heldOf(b.data()) - x.amountCents);
      t.set(balRef, { refundHeldCents: held, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      t.set(movements().doc(`${id}__disbursed`), movement(x.memberId, x.programmeId, 'REFUND_DISBURSED', x.amountCents, { held: -x.amountCents }, { ...balanceOf(b.data()), heldCents: held }, { refundId: id, reason: `Refund paid ${input.paidOn}${reference ? `, ref ${reference}` : ''}` }, actor));
      t.set(ref, { status: 'DISBURSED', disbursed: { by: actor, at: Timestamp.now(), paidOn: input.paidOn, method: input.method, reference } }, { merge: true });
    });
    return this._refundDto(id, (await ref.get()).data());
  },

  /** Seen leaving on the statement. The last step, and it moves nothing. */
  async reconcileRefund(id: string, actor: Actor) {
    const ref = refunds().doc(id);
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Refund not found');
    if ((snap.data() as any).status !== 'DISBURSED') throw new AppError(409, 'Only a paid-out refund can be checked off');
    await ref.set({ status: 'RECONCILED', reconciled: { by: actor, at: Timestamp.now() } }, { merge: true });
    return this._refundDto(id, (await ref.get()).data());
  },

  async listAdjustments() {
    const [t, r] = await Promise.all([transfers().get(), refunds().get()]);
    const byNewest = (a: { requestedAt: string | null }, b: { requestedAt: string | null }) => (b.requestedAt ?? '').localeCompare(a.requestedAt ?? '');
    return {
      transfers: t.docs.map((d) => this._transferDto(d.id, d.data())).sort(byNewest),
      refunds: r.docs.map((d) => this._refundDto(d.id, d.data())).sort(byNewest),
    };
  },
};

// A photo or document from a known guardian goes on the claims list by itself
// (PRD section 7). Registered here, not imported by the inbox, so the inbox
// keeps working with meal programmes switched off and there is no import cycle.
setInboundAttachmentHook(async (m) => {
  if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) return;
  await mealPaymentsService.claimFromMessage(m, { auto: true });
});
