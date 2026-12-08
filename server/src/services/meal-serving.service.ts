import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import {
  applyReceipt,
  applyServe,
  applyServeReversal,
  fundingState,
  ZERO_BALANCE,
  type Balance,
} from '../lib/meal-balance.js';
import { AppError } from '../middleware/errorHandler.js';
import { slotPriceOn, type Actor } from './meal-programme.service.js';

/**
 * Meal programmes, step 3 of docs/prd/meal-programmes-prd.md: recording that a
 * child actually took a meal, and keeping each child's running balance.
 *
 *   mp_servings/{key}       one meal handed over. The doc id IS the uniqueness
 *                           rule: programme + member + date + slot (MP-012).
 *   mp_balances/{memberId}  advance and arrears, in whole pesewas.
 *   mp_movements/{id}       every change to a balance, append-only.
 *
 * Rules that must not be "simplified":
 *   - A serving, its balance change and its movement are written in ONE
 *     transaction. There is no state where a meal was served and not charged.
 *   - A second tap, a retry, or an offline replay returns the FIRST serving. It
 *     never charges twice (UAT-03, UAT-18).
 *   - Nothing is deleted. A wrong serving is REVERSED, with a reason and a
 *     name, and the original stays (MP-017).
 *   - A meal not collected creates nothing at all: no charge, no movement. The
 *     child's money stays theirs (UAT-11).
 *
 * This file moves no money and posts nothing to the ledger; the accounting
 * link is step 5 and reads `mp_movements`.
 */

type ServingStatus = 'ACTIVE' | 'REVERSED';

interface ServingDoc {
  programmeId: string;
  memberId: string;
  memberName: string;
  group: string;
  date: string;
  /** `${programmeId}__${date}`: the one field the day's register queries. */
  dayKey: string;
  slotId: string;
  slotName: string;
  priceCents: number;
  billTo: 'GUARDIAN' | 'INSTITUTION';
  appliedAdvanceCents: number;
  arrearsCents: number;
  status: ServingStatus;
  servedBy: Actor;
  servedAt: Timestamp;
  clientEventId: string | null;
  reversal: { by: Actor; at: Timestamp; reason: string } | null;
  createdAt?: Timestamp;
}

interface BalanceDoc extends Balance {
  programmeId: string;
  lastServedDate: string | null;
  updatedAt?: Timestamp;
}

const root = () => getTenantRoot();
const programmes = () => root().collection('mp_programmes');
const members = () => root().collection('mp_members');
const servings = () => root().collection('mp_servings');
const balances = () => root().collection('mp_balances');
const movements = () => root().collection('mp_movements');

const iso = (t?: Timestamp | null) => (t ? t.toDate().toISOString() : null);
const DATE = /^\d{4}-\d{2}-\d{2}$/;
/** Ghana keeps UTC all year, so the store's day is the UTC day. */
export const todayInAccra = (now = new Date()) => now.toISOString().slice(0, 10);
const isoWeekday = (date: string) => ((new Date(`${date}T00:00:00Z`).getUTCDay() + 6) % 7) + 1;

function servingDto(id: string, d: ServingDoc) {
  return {
    id,
    programmeId: d.programmeId,
    memberId: d.memberId,
    memberName: d.memberName,
    group: d.group,
    date: d.date,
    slotId: d.slotId,
    slotName: d.slotName,
    priceCents: d.priceCents,
    billTo: d.billTo,
    appliedAdvanceCents: d.appliedAdvanceCents,
    arrearsCents: d.arrearsCents,
    // The one exception a serving can carry, by name (MP-014).
    unpaidServed: d.arrearsCents > 0,
    status: d.status,
    servedBy: d.servedBy?.name ?? '',
    servedAt: iso(d.servedAt),
    reversedBy: d.reversal?.by?.name ?? null,
    reversalReason: d.reversal?.reason ?? null,
  };
}

const balanceOf = (d: FirebaseFirestore.DocumentData | undefined): Balance => ({
  advanceCents: Number(d?.advanceCents ?? 0),
  arrearsCents: Number(d?.arrearsCents ?? 0),
});

async function loadProgramme(id: string) {
  const snap = await programmes().doc(id).get();
  if (!snap.exists) throw new AppError(404, 'Programme not found');
  return snap.data() as any;
}

function rulesOf(programme: any) {
  return { allowAdvance: programme.allowAdvance !== false, allowArrears: programme.allowArrears !== false };
}

/** The slot and its price on [date], or a refusal a person can act on. */
function slotOn(programme: any, slotId: string, date: string) {
  const slot = (programme.slots ?? []).find((s: any) => s.id === slotId);
  if (!slot) throw new AppError(400, 'That meal slot is not on this programme');
  const priceCents = slotPriceOn(slot, date);
  if (priceCents === null) {
    throw new AppError(409, `"${slot.name}" has no price for ${date}. Set one in Meals and rules.`, true, 'NO_PRICE');
  }
  return { slot, priceCents };
}

function assertServingDay(programme: any, date: string, today: string) {
  if (!DATE.test(date)) throw new AppError(400, 'The date is not valid');
  if (programme.status !== 'ACTIVE') {
    throw new AppError(409, 'This programme is not live yet. Finish its checklist and go live first.', true, 'NOT_LIVE');
  }
  // A meal cannot be handed over tomorrow.
  if (date > today) throw new AppError(400, 'A meal cannot be recorded for a future day');
  if (date < programme.startDate) throw new AppError(400, `This programme starts on ${programme.startDate}`);
  if (programme.endDate && date > programme.endDate) throw new AppError(400, `This programme ended on ${programme.endDate}`);
  if (!(programme.weekdays ?? [1, 2, 3, 4, 5]).includes(isoWeekday(date))) {
    throw new AppError(409, 'That is not a serving day for this programme. Add the day in Meals and rules.', true, 'NOT_A_SERVING_DAY');
  }
}

export interface ServeInput {
  programmeId: string;
  memberId: string;
  date: string;
  slotId: string;
  /** Set by a device that queued the check-in offline. Kept for the trace. */
  clientEventId?: string;
  /** When the meal was actually handed over, if not now (offline). */
  servedAt?: string;
}

async function serveOne(input: ServeInput, actor: Actor, programme: any, today: string) {
  assertServingDay(programme, input.date, today);
  const { slot, priceCents } = slotOn(programme, input.slotId, input.date);
  const guardianPays = programme.payer !== 'INSTITUTION';
  const key = `${input.programmeId}__${input.memberId}__${input.date}__${input.slotId}`;
  const memberRef = members().doc(input.memberId);
  const balanceRef = balances().doc(input.memberId);

  let servedAt = Timestamp.now();
  if (input.servedAt) {
    const ms = Date.parse(input.servedAt);
    // Believe a device's clock only for the day the meal is recorded on (which
    // is already known not to be in the future), and never later than now on
    // the real current day.
    const sameDay = !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === input.date;
    const notAhead = input.date !== todayInAccra() || ms <= Date.now() + 60_000;
    if (sameDay && notAhead) {
      servedAt = Timestamp.fromMillis(ms);
    }
  }

  return appDb().runTransaction(async (t) => {
    const memberSnap = await t.get(memberRef);
    const member = memberSnap.data() as any;
    if (!memberSnap.exists || member.programmeId !== input.programmeId) {
      throw new AppError(404, 'That person is not on this programme');
    }

    // The uniqueness rule. A reversed serving frees the slot for a re-serve,
    // under the next id, so the reversed one is never overwritten.
    let ref = servings().doc(key);
    for (let i = 0; ; i++) {
      ref = servings().doc(i === 0 ? key : `${key}__r${i}`);
      const snap = await t.get(ref);
      if (!snap.exists) break;
      const existing = snap.data() as ServingDoc;
      if (existing.status === 'ACTIVE') {
        const bal = balanceOf((await t.get(balanceRef)).data());
        return { serving: servingDto(ref.id, existing), duplicate: true, balance: bal };
      }
      if (i >= 8) throw new AppError(409, 'This meal has been corrected too many times today. Ask a manager.');
    }

    if (member.status !== 'ACTIVE') {
      throw new AppError(409, `${member.name} is marked as left. Bring them back before serving.`, true, 'MEMBER_INACTIVE');
    }

    const balSnap = await t.get(balanceRef);
    const before = balanceOf(balSnap.data());
    let applied = 0;
    let arrears = 0;
    let after = before;
    if (guardianPays) {
      const outcome = applyServe(before, priceCents, rulesOf(programme));
      if (!outcome.ok) {
        throw new AppError(
          409,
          `${member.name} has no credit for this meal, and this programme does not serve on credit.`,
          true,
          'NO_FUNDS',
        );
      }
      applied = outcome.appliedAdvanceCents;
      arrears = outcome.arrearsCents;
      after = outcome.next;
    }

    const serving: ServingDoc = {
      programmeId: input.programmeId,
      memberId: input.memberId,
      memberName: member.name,
      group: member.group,
      date: input.date,
      dayKey: `${input.programmeId}__${input.date}`,
      slotId: slot.id,
      slotName: slot.name,
      priceCents,
      billTo: guardianPays ? 'GUARDIAN' : 'INSTITUTION',
      appliedAdvanceCents: applied,
      arrearsCents: arrears,
      status: 'ACTIVE',
      servedBy: actor,
      servedAt,
      clientEventId: input.clientEventId?.slice(0, 80) ?? null,
      reversal: null,
    };
    t.set(ref, { ...serving, createdAt: FieldValue.serverTimestamp() });

    const prevLast = (balSnap.data()?.lastServedDate as string | null) ?? null;
    t.set(
      balanceRef,
      {
        programmeId: input.programmeId,
        advanceCents: after.advanceCents,
        arrearsCents: after.arrearsCents,
        lastServedDate: prevLast && prevLast > input.date ? prevLast : input.date,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    t.set(movements().doc(`${ref.id}__serve`), {
      memberId: input.memberId,
      programmeId: input.programmeId,
      type: 'MEAL_SERVED',
      date: input.date,
      amountCents: priceCents,
      billTo: serving.billTo,
      advanceDeltaCents: -applied,
      arrearsDeltaCents: arrears,
      advanceAfterCents: after.advanceCents,
      arrearsAfterCents: after.arrearsCents,
      servingId: ref.id,
      slotName: slot.name,
      reason: null,
      by: actor,
      at: FieldValue.serverTimestamp(),
    });
    return { serving: servingDto(ref.id, serving), duplicate: false, balance: after };
  });
}

export const mealServingService = {
  async serve(input: ServeInput, actor: Actor, opts: { today?: string } = {}) {
    const programme = await loadProgramme(input.programmeId);
    return serveOne(input, actor, programme, opts.today ?? todayInAccra());
  },

  /**
   * Check-ins a device held while offline. Each is tried on its own: one that
   * is refused (the child was marked as left, the day is not a serving day)
   * must not block the others, and its reason goes back to the device so staff
   * SEE it. A replay of one already stored answers DUPLICATE, never a second
   * charge.
   */
  async serveBatch(
    programmeId: string,
    items: Array<Omit<ServeInput, 'programmeId'> & { clientEventId: string }>,
    actor: Actor,
    opts: { today?: string } = {},
  ) {
    const programme = await loadProgramme(programmeId);
    const today = opts.today ?? todayInAccra();
    const results: Array<{
      clientEventId: string;
      outcome: 'SERVED' | 'DUPLICATE' | 'REFUSED' | 'RETRY';
      servingId: string | null;
      message: string | null;
      code: string | null;
    }> = [];
    for (const item of items) {
      try {
        const r = await serveOne({ ...item, programmeId }, actor, programme, today);
        results.push({
          clientEventId: item.clientEventId,
          outcome: r.duplicate ? 'DUPLICATE' : 'SERVED',
          servingId: r.serving.id,
          message: null,
          code: null,
        });
      } catch (e: any) {
        const refused = e instanceof AppError;
        if (!refused) console.error('[meal-serving] batch item failed', { programmeId, error: e?.message });
        results.push({
          clientEventId: item.clientEventId,
          // Anything that is not a deliberate refusal may succeed on a retry.
          outcome: refused ? 'REFUSED' : 'RETRY',
          servingId: null,
          message: refused ? e.message : 'Could not be saved yet',
          code: refused ? e.code ?? null : null,
        });
      }
    }
    return { results };
  },

  /** Undo a serving recorded in error. The original is kept, marked REVERSED. */
  async reverse(servingId: string, reason: string, actor: Actor) {
    const why = reason.replace(/\s+/g, ' ').trim();
    if (why.length < 3) throw new AppError(400, 'Say why this meal is being reversed');
    const ref = servings().doc(servingId);
    return appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Serving not found');
      const s = snap.data() as ServingDoc;
      if (s.status === 'REVERSED') return { serving: servingDto(servingId, s), alreadyReversed: true };
      const balanceRef = balances().doc(s.memberId);
      const before = balanceOf((await t.get(balanceRef)).data());
      const r = applyServeReversal(before, s);
      const reversal = { by: actor, at: Timestamp.now(), reason: why.slice(0, 200) };
      t.set(ref, { status: 'REVERSED', reversal }, { merge: true });
      t.set(
        balanceRef,
        {
          programmeId: s.programmeId,
          advanceCents: r.next.advanceCents,
          arrearsCents: r.next.arrearsCents,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      t.set(movements().doc(`${servingId}__reverse`), {
        memberId: s.memberId,
        programmeId: s.programmeId,
        type: 'MEAL_REVERSED',
        date: s.date,
        amountCents: s.priceCents,
        billTo: s.billTo,
        advanceDeltaCents: r.restoredAdvanceCents,
        arrearsDeltaCents: -r.clearedArrearsCents,
        advanceAfterCents: r.next.advanceCents,
        arrearsAfterCents: r.next.arrearsCents,
        servingId,
        slotName: s.slotName,
        reason: reversal.reason,
        by: actor,
        at: FieldValue.serverTimestamp(),
      });
      return { serving: servingDto(servingId, { ...s, status: 'REVERSED', reversal }), alreadyReversed: false };
    });
  },

  /**
   * What a member brings into the system on day one: money already paid, or
   * meals already owed, agreed with the client before go-live (PRD section 12,
   * finance review gate G4). ONCE per member, with a reason, by a named person.
   * This is not how a payment is recorded; that is step 4, and verified.
   */
  async setOpeningBalance(
    memberId: string,
    input: { advanceCents: number; arrearsCents: number; reason: string },
    actor: Actor,
  ) {
    const why = input.reason.replace(/\s+/g, ' ').trim();
    if (why.length < 3) throw new AppError(400, 'Say where this opening balance comes from');
    for (const n of [input.advanceCents, input.arrearsCents]) {
      if (!Number.isInteger(n) || n < 0) throw new AppError(400, 'Amounts must be zero or more');
    }
    if (input.advanceCents === 0 && input.arrearsCents === 0) throw new AppError(400, 'Enter an amount');
    const memberRef = members().doc(memberId);
    const balanceRef = balances().doc(memberId);
    const openingRef = movements().doc(`${memberId}__opening`);
    return appDb().runTransaction(async (t) => {
      const [memberSnap, openingSnap, balSnap] = await Promise.all([t.get(memberRef), t.get(openingRef), t.get(balanceRef)]);
      if (!memberSnap.exists) throw new AppError(404, 'Member not found');
      if (openingSnap.exists) {
        throw new AppError(409, 'An opening balance has already been recorded for this member', true, 'OPENING_EXISTS');
      }
      const member = memberSnap.data() as any;
      const before = balanceOf(balSnap.data());
      const after: Balance = {
        advanceCents: before.advanceCents + input.advanceCents,
        arrearsCents: before.arrearsCents + input.arrearsCents,
      };
      t.set(
        balanceRef,
        { programmeId: member.programmeId, ...after, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
      t.set(openingRef, {
        memberId,
        programmeId: member.programmeId,
        type: 'OPENING_BALANCE',
        date: todayInAccra(),
        amountCents: input.advanceCents + input.arrearsCents,
        advanceDeltaCents: input.advanceCents,
        arrearsDeltaCents: input.arrearsCents,
        advanceAfterCents: after.advanceCents,
        arrearsAfterCents: after.arrearsCents,
        servingId: null,
        slotName: null,
        reason: why.slice(0, 200),
        by: actor,
        at: FieldValue.serverTimestamp(),
      });
      return after;
    });
  },

  /**
   * The serving screen for one day and slot: every active member, how they
   * stand, and whether they have been served. Three single-field reads.
   */
  async register(programmeId: string, date: string, slotId: string) {
    const programme = await loadProgramme(programmeId);
    if (!DATE.test(date)) throw new AppError(400, 'The date is not valid');
    const { slot, priceCents } = slotOn(programme, slotId, date);
    const rules = rulesOf(programme);
    const guardianPays = programme.payer !== 'INSTITUTION';
    const [memberSnap, balanceSnap, servingSnap, orderSnap] = await Promise.all([
      members().where('programmeId', '==', programmeId).get(),
      balances().where('programmeId', '==', programmeId).get(),
      servings().where('dayKey', '==', `${programmeId}__${date}`).get(),
      // What each person ordered, so the server hands over the right dish.
      programme.countBasis === 'ORDER'
        ? root().collection('mp_orders').where('dayKey', '==', `${programmeId}__${date}`).get()
        : Promise.resolve(null),
    ]);
    const orderedBy = new Map<string, string>();
    for (const d of orderSnap?.docs ?? []) {
      const o = d.data() as any;
      if (o.status === 'ORDERED' && o.slotId === slotId) orderedBy.set(o.memberId, o.dishName);
    }
    const balanceBy = new Map(balanceSnap.docs.map((d) => [d.id, balanceOf(d.data())]));
    const servedBy = new Map<string, { id: string; d: ServingDoc }>();
    for (const d of servingSnap.docs) {
      const s = d.data() as ServingDoc;
      if (s.slotId === slotId && s.status === 'ACTIVE') servedBy.set(s.memberId, { id: d.id, d: s });
    }

    const rows = memberSnap.docs
      .map((d) => ({ id: d.id, m: d.data() as any }))
      // Someone who left is not on today's list, unless they were served today
      // before leaving: a recorded meal never disappears from its own day.
      .filter((x) => x.m.status === 'ACTIVE' || servedBy.has(x.id))
      .map((x) => {
        const bal = balanceBy.get(x.id) ?? ZERO_BALANCE;
        const served = servedBy.get(x.id);
        return {
          memberId: x.id,
          name: x.m.name as string,
          group: x.m.group as string,
          externalId: (x.m.externalId as string | null) ?? null,
          advanceCents: bal.advanceCents,
          arrearsCents: bal.arrearsCents,
          funding: guardianPays ? fundingState(bal, priceCents, rules) : ('COVERED' as const),
          orderedDish: orderedBy.get(x.id) ?? null,
          // What a scan can match, so a device resolves a card or QR code against
          // the list it already holds and keeps working with no connection.
          codes: [x.m.checkInCode, x.m.cardKey].filter((c: unknown) => typeof c === 'string' && c) as string[],
          hasPhoto: !!x.m.photo?.path,
          served: served
            ? {
                id: served.id,
                at: iso(served.d.servedAt),
                by: served.d.servedBy?.name ?? '',
                appliedAdvanceCents: served.d.appliedAdvanceCents,
                arrearsCents: served.d.arrearsCents,
              }
            : null,
        };
      })
      .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));

    // The four states the finance review keeps apart (MP-016).
    const totals = { eligible: rows.length, served: 0, paidAndAte: 0, unpaidAndAte: 0, paidAndAbsent: 0, noPaymentNoMeal: 0 };
    for (const r of rows) {
      if (r.served) {
        totals.served++;
        if (r.served.arrearsCents > 0) totals.unpaidAndAte++;
        else totals.paidAndAte++;
      } else if (r.funding === 'COVERED') totals.paidAndAbsent++;
      else totals.noPaymentNoMeal++;
    }
    return {
      date,
      slot: { id: slot.id, name: slot.name, priceCents },
      guardianPays,
      servesOnCredit: rules.allowArrears,
      groups: [...new Set(rows.map((r) => r.group))],
      rows,
      totals,
    };
  },

  /** A member's balance and everything that ever changed it, newest first. */
  async statement(memberId: string) {
    const memberSnap = await members().doc(memberId).get();
    if (!memberSnap.exists) throw new AppError(404, 'Member not found');
    const [balSnap, moveSnap] = await Promise.all([
      balances().doc(memberId).get(),
      movements().where('memberId', '==', memberId).get(),
    ]);
    const items = moveSnap.docs
      .map((d) => {
        const x = d.data() as any;
        return {
          id: d.id,
          type: x.type as string,
          date: x.date as string,
          amountCents: Number(x.amountCents ?? 0),
          advanceDeltaCents: Number(x.advanceDeltaCents ?? 0),
          arrearsDeltaCents: Number(x.arrearsDeltaCents ?? 0),
          advanceAfterCents: Number(x.advanceAfterCents ?? 0),
          arrearsAfterCents: Number(x.arrearsAfterCents ?? 0),
          slotName: (x.slotName as string | null) ?? null,
          reason: (x.reason as string | null) ?? null,
          by: x.by?.name ?? '',
          at: iso(x.at),
        };
      })
      .sort((a, b) => (b.at ?? '').localeCompare(a.at ?? ''));
    const m = memberSnap.data() as any;
    return {
      member: { id: memberId, name: m.name, group: m.group, status: m.status },
      balance: balanceOf(balSnap.data()),
      lastServedDate: (balSnap.data()?.lastServedDate as string | null) ?? null,
      hasOpeningBalance: items.some((i) => i.type === 'OPENING_BALANCE'),
      movements: items.slice(0, 300),
    };
  },

  /**
   * Active members who have collected nothing for the programme's dormant
   * period. A flag for follow-up only: nobody is inactivated here (MP-020).
   */
  async dormant(programmeId: string, opts: { today?: string } = {}) {
    const programme = await loadProgramme(programmeId);
    const days = Number(programme.dormantAfterDays ?? 30);
    const today = opts.today ?? todayInAccra();
    const cutoff = new Date(Date.parse(`${today}T00:00:00Z`) - days * 86_400_000).toISOString().slice(0, 10);
    // Nobody can be dormant before the programme has run for that long.
    if (programme.status !== 'ACTIVE' || programme.startDate > cutoff) return { days, items: [] };
    const [memberSnap, balanceSnap] = await Promise.all([
      members().where('programmeId', '==', programmeId).get(),
      balances().where('programmeId', '==', programmeId).get(),
    ]);
    const bal = new Map(balanceSnap.docs.map((d) => [d.id, d.data() as BalanceDoc]));
    const items = memberSnap.docs
      .map((d) => ({ id: d.id, m: d.data() as any }))
      .filter((x) => x.m.status === 'ACTIVE')
      .map((x) => {
        const b = bal.get(x.id);
        return {
          memberId: x.id,
          name: x.m.name as string,
          group: x.m.group as string,
          lastServedDate: b?.lastServedDate ?? null,
          advanceCents: Number(b?.advanceCents ?? 0),
          joined: (x.m.createdAt as Timestamp | undefined)?.toDate().toISOString().slice(0, 10) ?? programme.startDate,
        };
      })
      // Never served counts from the day they joined, not from forever.
      .filter((x) => (x.lastServedDate ?? x.joined) < cutoff)
      .sort((a, b) => (a.lastServedDate ?? '').localeCompare(b.lastServedDate ?? '') || a.name.localeCompare(b.name));
    return { days, items };
  },

  /** Exposed for step 4: money received for one child, applied by the rules. */
  applyReceipt,
};
