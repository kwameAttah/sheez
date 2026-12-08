import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { getTenantId, getTenantRoot, tenantStorage } from '../lib/tenant-context.js';
import {
  ageReceivables,
  computeCharges,
  cutoffAtMs,
  orderingClosed,
  type ChargeLine,
  type ChargeRule,
  type SlotDay,
} from '../lib/meal-company.js';
import { AppError } from '../middleware/errorHandler.js';
import { featureFlagService } from './feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY, slotPriceOn, type Actor } from './meal-programme.service.js';
import { referenceKey, type PayMethod } from './meal-payments.service.js';
import { todayInAccra } from './meal-serving.service.js';
import { platformAppUrl } from './renewal-link.service.js';

/**
 * Meal programmes, step 6: the company flow (PRD section 6; finance review
 * MP-033 to MP-039).
 *
 *   menu      the dishes staff choose from, and which are on for a given day
 *   links     one private ordering link per employee
 *   orders    one choice per employee, day and meal, open until the cut-off
 *   charges   what the company owes, under its contract rule
 *   statements, payments, credit notes, disputes and aged amounts owed
 *
 * Collection is NOT here: handing a meal over is the ordinary serving list
 * (meal-serving.service), which already records a company-paid meal with
 * `billTo: 'INSTITUTION'` and touches no personal balance.
 *
 * An order is not a charge and not a sale. What is charged is worked out from
 * orders and servings by `computeCharges` (lib/meal-company.ts). Issuing a
 * statement FREEZES those lines for a period; it never charges a second time,
 * because no two statements of a programme may cover the same day.
 *
 *   mp_order_links/{token}   TOP-LEVEL: token → store, programme, employee
 *   mp_orders/{programme}__{member}__{date}__{slot}
 *   mp_menu_days/{programme}__{date}
 *   mp_statements/{id}       mp_company_payments/{id}
 *   mp_company_credits/{id}  mp_company_disputes/{id}
 */

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const LINKS = 'mp_order_links';
/** How many serving days ahead an employee may order for. */
const DAYS_AHEAD = 10;
const MAX_STATEMENT_DAYS = 62;

const root = () => getTenantRoot();
const programmes = () => root().collection('mp_programmes');
const members = () => root().collection('mp_members');
const servings = () => root().collection('mp_servings');
const orders = () => root().collection('mp_orders');
const menuDays = () => root().collection('mp_menu_days');
const statements = () => root().collection('mp_statements');
const payments = () => root().collection('mp_company_payments');
const credits = () => root().collection('mp_company_credits');
const disputes = () => root().collection('mp_company_disputes');
const receiptRefs = () => root().collection('mp_receipt_refs');
const links = () => appDb().collection(LINKS);

const iso = (t?: Timestamp | null) => (t ? t.toDate().toISOString() : null);
const clean = (v: unknown, max = 200) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const isoWeekday = (date: string) => ((new Date(`${date}T00:00:00Z`).getUTCDay() + 6) % 7) + 1;
const addDays = (date: string, n: number) => new Date(Date.parse(`${date}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
const orderId = (programmeId: string, memberId: string, date: string, slotId: string) => `${programmeId}__${memberId}__${date}__${slotId}`;

async function loadProgramme(id: string) {
  const snap = await programmes().doc(id).get();
  if (!snap.exists) throw new AppError(404, 'Programme not found');
  return snap.data() as any;
}

const servesOn = (p: any, date: string) =>
  date >= p.startDate && !(p.endDate && date > p.endDate) && (p.weekdays ?? [1, 2, 3, 4, 5]).includes(isoWeekday(date));

const activeDishes = (p: any) => ((p.dishes ?? []) as any[]).filter((d) => d.active !== false);

/** The dishes on offer on a day: that day's own menu if one was set, else the standing menu. */
async function dishesOn(programmeId: string, p: any, date: string) {
  const all = activeDishes(p);
  const day = (await menuDays().doc(`${programmeId}__${date}`).get()).data() as any;
  const ids: string[] | undefined = day?.dishIds;
  if (!ids || ids.length === 0) return all;
  const chosen = all.filter((d) => ids.includes(d.id));
  return chosen.length ? chosen : all;
}

function orderDto(id: string, d: any) {
  return {
    id,
    programmeId: d.programmeId as string,
    memberId: d.memberId as string,
    memberName: d.memberName as string,
    group: (d.group as string) ?? '',
    date: d.date as string,
    slotId: d.slotId as string,
    dishId: d.dishId as string,
    dishName: d.dishName as string,
    status: d.status as 'ORDERED' | 'CANCELLED',
    source: d.source as 'LINK' | 'STAFF',
    updatedAt: iso(d.updatedAt),
  };
}

/**
 * Place, change or withdraw one choice. `dishId: null` withdraws it. The one
 * writer of `mp_orders`, used by the employee's link and by staff.
 */
async function writeOrder(
  programmeId: string,
  p: any,
  member: { id: string; name: string; group: string; status: string },
  input: { date: string; slotId: string; dishId: string | null },
  by: { source: 'LINK' | 'STAFF'; actor: Actor | null; reason?: string },
  nowMs: number,
) {
  if (!DATE.test(input.date)) throw new AppError(400, 'The date is not valid');
  if (p.status !== 'ACTIVE') throw new AppError(409, 'This programme is not live', true, 'NOT_LIVE');
  if (!servesOn(p, input.date)) throw new AppError(409, 'No meals are served on that day', true, 'NOT_A_SERVING_DAY');
  const slot = (p.slots ?? []).find((s: any) => s.id === input.slotId);
  if (!slot) throw new AppError(400, 'That meal is not on this programme');
  if (member.status !== 'ACTIVE') throw new AppError(409, `${member.name} is marked as left`, true, 'MEMBER_INACTIVE');

  const closed = orderingClosed(input.date, p.cutoffTime ?? null, p.cutoffDaysBefore ?? 0, nowMs);
  if (closed) {
    // The employee's link stops at the cut-off. Staff may still correct an
    // order afterwards, but only with a reason, and it is kept.
    if (by.source === 'LINK') throw new AppError(409, 'Ordering for that day has closed', true, 'ORDERING_CLOSED');
    if (!clean(by.reason)) throw new AppError(400, 'Ordering has closed for that day. Say why this order is being changed.', true, 'REASON_REQUIRED');
  }

  let dish: any = null;
  if (input.dishId !== null) {
    dish = (await dishesOn(programmeId, p, input.date)).find((d) => d.id === input.dishId);
    if (!dish) throw new AppError(400, 'That dish is not on the menu for that day', true, 'NOT_ON_MENU');
  }
  const ref = orders().doc(orderId(programmeId, member.id, input.date, input.slotId));
  const entry = {
    dishName: dish?.name ?? null,
    source: by.source,
    by: by.actor?.name ?? member.name,
    reason: clean(by.reason) || null,
    afterCutoff: closed,
    at: Timestamp.fromMillis(nowMs),
  };
  await ref.set(
    {
      programmeId,
      memberId: member.id,
      memberName: member.name,
      group: member.group ?? '',
      date: input.date,
      dayKey: `${programmeId}__${input.date}`,
      slotId: input.slotId,
      ...(dish ? { dishId: dish.id, dishName: dish.name } : {}),
      status: dish ? 'ORDERED' : 'CANCELLED',
      source: by.source,
      history: FieldValue.arrayUnion(entry),
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  return orderDto(ref.id, (await ref.get()).data());
}

/** Orders, collections and the chargeable days of a period, as plain facts. */
async function facts(programmeId: string, p: any, from: string, to: string, nowMs: number) {
  const [orderSnap, servingSnap] = await Promise.all([
    orders().where('programmeId', '==', programmeId).get(),
    servings().where('programmeId', '==', programmeId).get(),
  ]);
  const inRange = (d: string) => d >= from && d <= to;
  const orderFacts = orderSnap.docs
    .map((d) => d.data() as any)
    .filter((o) => o.status === 'ORDERED' && inRange(o.date))
    .map((o) => ({ memberId: o.memberId, memberName: o.memberName, group: o.group ?? '', date: o.date, slotId: o.slotId, dishName: o.dishName ?? '' }));
  const collections = servingSnap.docs
    .map((d) => d.data() as any)
    .filter((s) => s.status === 'ACTIVE' && s.billTo === 'INSTITUTION' && inRange(s.date))
    .map((s) => ({ memberId: s.memberId, memberName: s.memberName, group: s.group ?? '', date: s.date, slotId: s.slotId, slotName: s.slotName, priceCents: Number(s.priceCents) }));
  const slotDays: SlotDay[] = [];
  for (let d = from; d <= to; d = addDays(d, 1)) {
    if (!servesOn(p, d)) continue;
    for (const s of p.slots ?? []) {
      slotDays.push({
        date: d,
        slotId: s.id,
        slotName: s.name,
        priceCents: slotPriceOn(s, d),
        // A day counts once it is over, and never before its own cut-off.
        closed: orderingClosed(d, p.cutoffTime ?? null, p.cutoffDaysBefore ?? 0, nowMs) && d <= todayInAccra(new Date(nowMs)),
      });
    }
  }
  return { orderFacts, collections, slotDays };
}

function statementDto(id: string, d: any, lines = false) {
  return {
    id,
    number: d.number as string,
    programmeId: d.programmeId as string,
    programmeName: (d.programmeName as string) ?? '',
    institutionName: (d.institutionName as string) ?? '',
    from: d.from as string,
    to: d.to as string,
    issuedDate: d.issuedDate as string,
    status: d.status as 'ISSUED' | 'VOID',
    chargeRule: d.chargeRule as ChargeRule,
    mealCount: Number(d.mealCount ?? 0),
    totalCents: Number(d.totalCents ?? 0),
    issuedBy: d.issuedBy?.name ?? '',
    voidReason: (d.voidReason as string | null) ?? null,
    ...(lines ? { lines: (d.lines ?? []) as ChargeLine[] } : {}),
  };
}

async function requireCompanyProgramme(programmeId: string) {
  const p = await loadProgramme(programmeId);
  if (p.payer !== 'INSTITUTION') {
    throw new AppError(409, 'This programme is paid for by guardians, not billed to the organisation', true, 'NOT_COMPANY_BILLED');
  }
  return p;
}

export const mealCompanyService = {
  // ── Menu ──────────────────────────────────────────────────────────────────

  /** Which standing dishes are on for one day. An empty list means all of them. */
  async setDayMenu(programmeId: string, date: string, dishIds: string[]) {
    const p = await loadProgramme(programmeId);
    if (!DATE.test(date)) throw new AppError(400, 'The date is not valid');
    const known = new Set(activeDishes(p).map((d) => d.id));
    const ids = [...new Set(dishIds)].filter((id) => known.has(id));
    await menuDays().doc(`${programmeId}__${date}`).set({ programmeId, date, dishIds: ids, updatedAt: FieldValue.serverTimestamp() });
    return { date, dishes: await dishesOn(programmeId, p, date) };
  },

  // ── Ordering links ────────────────────────────────────────────────────────

  /**
   * One private link per active employee, minted on first ask and reused after.
   * A link names its employee, so nobody picks from a list of colleagues
   * (finance review MP-036).
   */
  async orderLinks(programmeId: string) {
    await loadProgramme(programmeId);
    const tenantId = getTenantId();
    const snap = await members().where('programmeId', '==', programmeId).get();
    const active = snap.docs.filter((d) => (d.data() as any).status === 'ACTIVE');
    const out = [];
    for (const d of active) {
      const m = d.data() as any;
      let token = m.orderToken as string | undefined;
      if (!token) {
        token = crypto.randomBytes(12).toString('base64url');
        await links().doc(token).set({ tenantId, programmeId, memberId: d.id, revokedAt: null, createdAt: FieldValue.serverTimestamp() });
        await d.ref.set({ orderToken: token }, { merge: true });
      }
      out.push({
        memberId: d.id,
        name: m.name as string,
        group: (m.group as string) ?? '',
        externalId: (m.externalId as string | null) ?? null,
        phone: ((m.guardianPhones ?? [])[0] as string | undefined) ?? null,
        url: `${platformAppUrl()}/meal-order/${token}`,
      });
    }
    return out.sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.name.localeCompare(b.name));
  },

  /** Retire an employee's link (it was forwarded, or they asked) and mint a new one. */
  async rotateLink(memberId: string) {
    const ref = members().doc(memberId);
    const m = (await ref.get()).data() as any;
    if (!m) throw new AppError(404, 'That person is not on a programme');
    if (m.orderToken) await links().doc(m.orderToken).set({ revokedAt: FieldValue.serverTimestamp() }, { merge: true });
    const token = crypto.randomBytes(12).toString('base64url');
    await links().doc(token).set({ tenantId: getTenantId(), programmeId: m.programmeId, memberId, revokedAt: null, createdAt: FieldValue.serverTimestamp() });
    await ref.set({ orderToken: token }, { merge: true });
    return { memberId, url: `${platformAppUrl()}/meal-order/${token}` };
  },

  // ── The employee's own page (public: the token is the whole gate) ─────────

  async _resolve<X>(token: string, fn: (ctx: { programmeId: string; memberId: string }) => Promise<X>): Promise<X> {
    const snap = await links().doc(token).get();
    const link = snap.data() as any;
    if (!snap.exists || link.revokedAt) throw new AppError(404, 'This link is no longer valid. Ask for a new one.');
    return tenantStorage.run({ tenantId: link.tenantId, tenantSlug: '' }, async () => {
      // A store that has had the module switched off takes no orders.
      if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) {
        throw new AppError(404, 'This link is no longer valid. Ask for a new one.');
      }
      return fn({ programmeId: link.programmeId, memberId: link.memberId });
    });
  },

  /** What the employee sees: their own name, the coming days, and their choices. Nobody else's. */
  async openLink(token: string, opts: { nowMs?: number } = {}) {
    const nowMs = opts.nowMs ?? Date.now();
    return this._resolve(token, async ({ programmeId, memberId }) => {
      const [p, mSnap] = await Promise.all([loadProgramme(programmeId), members().doc(memberId).get()]);
      const m = mSnap.data() as any;
      if (!m || m.programmeId !== programmeId || m.status !== 'ACTIVE' || p.status !== 'ACTIVE') {
        throw new AppError(404, 'This link is no longer valid. Ask for a new one.');
      }
      const today = todayInAccra(new Date(nowMs));
      const dates: string[] = [];
      for (let d = today, i = 0; dates.length < DAYS_AHEAD && i < 45; d = addDays(d, 1), i++) if (servesOn(p, d)) dates.push(d);
      const mine = await Promise.all(
        dates.flatMap((d) => (p.slots ?? []).map((s: any) => orders().doc(orderId(programmeId, memberId, d, s.id)).get())),
      );
      const choice = new Map(mine.filter((x) => x.exists && (x.data() as any).status === 'ORDERED').map((x) => [x.id, x.data() as any]));
      const days = [];
      for (const d of dates) {
        const dishes = (await dishesOn(programmeId, p, d)).map((x) => ({ id: x.id, name: x.name }));
        const closesAt = cutoffAtMs(d, p.cutoffTime ?? null, p.cutoffDaysBefore ?? 0);
        days.push({
          date: d,
          closesAt: new Date(closesAt).toISOString(),
          closed: nowMs >= closesAt,
          dishes,
          slots: (p.slots ?? [])
            .filter((s: any) => slotPriceOn(s, d) !== null)
            .map((s: any) => {
              const o = choice.get(orderId(programmeId, memberId, d, s.id));
              return { slotId: s.id, name: s.name, dishId: o?.dishId ?? null, dishName: o?.dishName ?? null };
            }),
        });
      }
      return { name: m.name as string, programmeName: p.name as string, institutionName: (p.institutionName as string) ?? '', days };
    });
  },

  async chooseByLink(token: string, input: { date: string; slotId: string; dishId: string | null }, opts: { nowMs?: number } = {}) {
    const nowMs = opts.nowMs ?? Date.now();
    return this._resolve(token, async ({ programmeId, memberId }) => {
      const [p, mSnap] = await Promise.all([loadProgramme(programmeId), members().doc(memberId).get()]);
      const m = mSnap.data() as any;
      if (!m || m.programmeId !== programmeId) throw new AppError(404, 'This link is no longer valid. Ask for a new one.');
      const o = await writeOrder(programmeId, p, { id: memberId, name: m.name, group: m.group, status: m.status }, input, { source: 'LINK', actor: null }, nowMs);
      return { date: o.date, slotId: o.slotId, dishId: o.status === 'ORDERED' ? o.dishId : null, dishName: o.status === 'ORDERED' ? o.dishName : null };
    });
  },

  // ── Staff ─────────────────────────────────────────────────────────────────

  async setOrder(
    programmeId: string,
    input: { memberId: string; date: string; slotId: string; dishId: string | null; reason?: string },
    actor: Actor,
    opts: { nowMs?: number } = {},
  ) {
    const [p, mSnap] = await Promise.all([loadProgramme(programmeId), members().doc(input.memberId).get()]);
    const m = mSnap.data() as any;
    if (!m || m.programmeId !== programmeId) throw new AppError(404, 'That person is not on this programme');
    return writeOrder(programmeId, p, { id: input.memberId, name: m.name, group: m.group, status: m.status }, input, { source: 'STAFF', actor, reason: input.reason }, opts.nowMs ?? Date.now());
  },

  /** One day's orders: totals per meal and dish for the kitchen, and who chose what. */
  async dayOrders(programmeId: string, date: string, opts: { nowMs?: number } = {}) {
    const p = await loadProgramme(programmeId);
    if (!DATE.test(date)) throw new AppError(400, 'The date is not valid');
    const nowMs = opts.nowMs ?? Date.now();
    const [orderSnap, memberSnap, servingSnap, dishes] = await Promise.all([
      orders().where('dayKey', '==', `${programmeId}__${date}`).get(),
      members().where('programmeId', '==', programmeId).get(),
      servings().where('dayKey', '==', `${programmeId}__${date}`).get(),
      dishesOn(programmeId, p, date),
    ]);
    const rows = orderSnap.docs.map((d) => orderDto(d.id, d.data())).filter((o) => o.status === 'ORDERED');
    const collected = new Set(servingSnap.docs.map((d) => d.data() as any).filter((s) => s.status === 'ACTIVE').map((s) => `${s.memberId}|${s.slotId}`));
    const active = memberSnap.docs.filter((d) => (d.data() as any).status === 'ACTIVE').length;
    const closesAt = cutoffAtMs(date, p.cutoffTime ?? null, p.cutoffDaysBefore ?? 0);
    return {
      date,
      servesToday: servesOn(p, date),
      closesAt: new Date(closesAt).toISOString(),
      closed: nowMs >= closesAt,
      eligible: active,
      dishes: dishes.map((d) => ({ id: d.id, name: d.name })),
      slots: ((p.slots ?? []) as any[]).map((s) => {
        const mine = rows.filter((o) => o.slotId === s.id);
        const byDish = new Map<string, number>();
        for (const o of mine) byDish.set(o.dishName, (byDish.get(o.dishName) ?? 0) + 1);
        return {
          slotId: s.id,
          name: s.name as string,
          ordered: mine.length,
          notOrdered: Math.max(0, active - mine.length),
          collected: mine.filter((o) => collected.has(`${o.memberId}|${s.id}`)).length,
          totals: [...byDish.entries()].map(([dishName, count]) => ({ dishName, count })).sort((a, b) => b.count - a.count || a.dishName.localeCompare(b.dishName)),
        };
      }),
      orders: rows
        .map((o) => ({ ...o, collected: collected.has(`${o.memberId}|${o.slotId}`) }))
        .sort((a, b) => a.group.localeCompare(b.group, undefined, { numeric: true }) || a.memberName.localeCompare(b.memberName)),
    };
  },

  // ── Charges and statements ────────────────────────────────────────────────

  /** What a period comes to, without issuing anything. */
  async previewCharges(programmeId: string, from: string, to: string, opts: { nowMs?: number } = {}) {
    const p = await requireCompanyProgramme(programmeId);
    if (!DATE.test(from) || !DATE.test(to) || to < from) throw new AppError(400, 'Choose a valid period');
    if ((Date.parse(to) - Date.parse(from)) / 86_400_000 > MAX_STATEMENT_DAYS) throw new AppError(400, `A statement can cover up to ${MAX_STATEMENT_DAYS} days`);
    const f = await facts(programmeId, p, from, to, opts.nowMs ?? Date.now());
    const lines = computeCharges({
      rule: (p.chargeTrigger ?? 'COLLECTED') as ChargeRule,
      guaranteedMinimum: Number(p.guaranteedMinimum ?? 0),
      slotDays: f.slotDays,
      orders: f.orderFacts,
      collections: f.collections,
    });
    return {
      from,
      to,
      chargeRule: (p.chargeTrigger ?? 'COLLECTED') as ChargeRule,
      ordered: f.orderFacts.length,
      collected: f.collections.length,
      mealCount: lines.reduce((n, l) => n + l.quantity, 0),
      totalCents: lines.reduce((n, l) => n + l.amountCents, 0),
      lines,
    };
  },

  /**
   * Freeze a period's charges as a statement. No two statements of a programme
   * may share a day, which is what makes it impossible to bill a meal twice
   * (MP-038). The period must be over.
   */
  async issueStatement(programmeId: string, input: { from: string; to: string }, actor: Actor, opts: { nowMs?: number } = {}) {
    const nowMs = opts.nowMs ?? Date.now();
    const p = await requireCompanyProgramme(programmeId);
    const today = todayInAccra(new Date(nowMs));
    if (input.to >= today) throw new AppError(409, 'A statement can only cover days that are over', true, 'PERIOD_NOT_OVER');
    const lockRef = root().collection('mp_statement_locks').doc(programmeId);
    const clashOf = (lock: any) =>
      ((lock?.periods ?? []) as Array<{ id: string; from: string; to: string }>).find((x) => !(input.to < x.from || input.from > x.to));
    const billed = (c: { from: string; to: string }) =>
      new AppError(409, `Those days are already on a statement (${c.from} to ${c.to})`, true, 'PERIOD_ALREADY_BILLED');
    // Said first, before "nothing to bill": it is the more useful answer.
    const early = clashOf((await lockRef.get()).data());
    if (early) throw billed(early);
    const preview = await this.previewCharges(programmeId, input.from, input.to, { nowMs });
    if (preview.lines.length === 0) throw new AppError(409, 'There is nothing to bill in that period', true, 'NOTHING_TO_BILL');
    // Firestore's 1 MB document: a line is about 200 bytes.
    if (preview.lines.length > 4000) throw new AppError(400, 'That period is too large for one statement. Use a shorter one.');

    const ref = statements().doc();
    await appDb().runTransaction(async (t) => {
      const lock = (await t.get(lockRef)).data() as any;
      const periods: Array<{ id: string; from: string; to: string }> = lock?.periods ?? [];
      // Checked again inside the transaction: this is the read that counts.
      const clash = clashOf(lock);
      if (clash) throw billed(clash);
      const seq = Number(lock?.seq ?? 0) + 1;
      t.set(lockRef, { seq, periods: [...periods, { id: ref.id, from: input.from, to: input.to }] }, { merge: true });
      t.set(ref, {
        number: `MS-${String(seq).padStart(4, '0')}`,
        programmeId,
        programmeName: p.name,
        institutionId: p.institutionId,
        institutionName: p.institutionName ?? '',
        from: input.from,
        to: input.to,
        issuedDate: today,
        status: 'ISSUED',
        chargeRule: preview.chargeRule,
        mealCount: preview.mealCount,
        totalCents: preview.totalCents,
        lines: preview.lines,
        issuedBy: actor,
        voidReason: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return statementDto(ref.id, (await ref.get()).data(), true);
  },

  /** Withdraw a statement issued in error. Its days become billable again. */
  async voidStatement(statementId: string, reason: string, actor: Actor) {
    const ref = statements().doc(statementId);
    const why = clean(reason);
    if (!why) throw new AppError(400, 'Say why this statement is being withdrawn');
    await appDb().runTransaction(async (t) => {
      const s = (await t.get(ref)).data() as any;
      if (!s) throw new AppError(404, 'Statement not found');
      if (s.status === 'VOID') return;
      const lockRef = root().collection('mp_statement_locks').doc(s.programmeId);
      const lock = (await t.get(lockRef)).data() as any;
      t.set(lockRef, { periods: (lock?.periods ?? []).filter((x: any) => x.id !== statementId) }, { merge: true });
      t.set(ref, { status: 'VOID', voidReason: why, voidedBy: actor, voidedAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    });
    return statementDto(statementId, (await ref.get()).data(), true);
  },

  async getStatement(statementId: string) {
    const snap = await statements().doc(statementId).get();
    if (!snap.exists) throw new AppError(404, 'Statement not found');
    return statementDto(snap.id, snap.data(), true);
  },

  // ── Money ─────────────────────────────────────────────────────────────────

  /** A payment from the company, checked against the bank or MoMo statement. */
  async recordPayment(
    programmeId: string,
    input: { amountCents: number; method: PayMethod; reference?: string; receivedDate: string; note?: string },
    actor: Actor,
  ) {
    const p = await requireCompanyProgramme(programmeId);
    if (!Number.isInteger(input.amountCents) || input.amountCents <= 0) throw new AppError(400, 'Enter the amount received');
    if (!DATE.test(input.receivedDate) || input.receivedDate > todayInAccra()) throw new AppError(400, 'The date received is not valid');
    const reference = clean(input.reference, 80);
    const refKey = referenceKey(reference);
    if (input.method !== 'CASH' && refKey.length < 4) throw new AppError(400, 'Enter the transaction reference');
    const guardRef = refKey ? receiptRefs().doc(`${input.method}__${refKey}`) : null;
    const ref = payments().doc();
    await appDb().runTransaction(async (t) => {
      // The same guard parents' receipts use: one reference is one payment.
      if (guardRef && (await t.get(guardRef)).exists) {
        throw new AppError(409, 'A payment with that reference has already been recorded', true, 'DUPLICATE_REFERENCE');
      }
      if (guardRef) t.set(guardRef, { companyPaymentId: ref.id, at: FieldValue.serverTimestamp() });
      t.set(ref, {
        programmeId,
        institutionId: p.institutionId,
        amountCents: input.amountCents,
        method: input.method,
        reference,
        referenceKey: refKey,
        receivedDate: input.receivedDate,
        note: clean(input.note),
        status: 'RECORDED',
        recordedBy: actor,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return this.account(programmeId);
  },

  /** A payment entered wrongly, or one that bounced. Kept, marked, and its reference freed. */
  async reversePayment(paymentId: string, reason: string, actor: Actor) {
    const ref = payments().doc(paymentId);
    const why = clean(reason);
    if (!why) throw new AppError(400, 'Say why this payment is being reversed');
    let programmeId = '';
    await appDb().runTransaction(async (t) => {
      const d = (await t.get(ref)).data() as any;
      if (!d) throw new AppError(404, 'Payment not found');
      programmeId = d.programmeId;
      if (d.status === 'REVERSED') return;
      if (d.referenceKey) t.delete(receiptRefs().doc(`${d.method}__${d.referenceKey}`));
      t.set(ref, { status: 'REVERSED', reversal: { reason: why, by: actor, at: FieldValue.serverTimestamp() }, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    });
    return this.account(programmeId);
  },

  /** A credit note against one statement: a price agreed down, a meal that should not have been billed. */
  async addCredit(statementId: string, input: { amountCents: number; reason: string; disputeId?: string }, actor: Actor) {
    const why = clean(input.reason);
    if (!why) throw new AppError(400, 'Say what this credit is for');
    if (!Number.isInteger(input.amountCents) || input.amountCents <= 0) throw new AppError(400, 'Enter the amount to credit');
    const sRef = statements().doc(statementId);
    const ref = credits().doc();
    let programmeId = '';
    await appDb().runTransaction(async (t) => {
      const s = (await t.get(sRef)).data() as any;
      if (!s || s.status !== 'ISSUED') throw new AppError(404, 'Statement not found');
      programmeId = s.programmeId;
      const credited = Number(s.creditedCents ?? 0);
      if (credited + input.amountCents > Number(s.totalCents)) {
        throw new AppError(409, 'A statement cannot be credited for more than it bills', true, 'CREDIT_TOO_LARGE');
      }
      t.set(sRef, { creditedCents: credited + input.amountCents }, { merge: true });
      t.set(ref, { programmeId, statementId, statementNumber: s.number, amountCents: input.amountCents, reason: why, by: actor, createdAt: FieldValue.serverTimestamp() });
      if (input.disputeId) {
        t.set(disputes().doc(input.disputeId), { status: 'CREDITED', creditId: ref.id, resolvedBy: actor, resolvedAt: FieldValue.serverTimestamp() }, { merge: true });
      }
    });
    return this.account(programmeId);
  },

  /** The company questions something on a statement. Changes no amount until it is credited. */
  async raiseDispute(statementId: string, input: { amountCents: number; note: string }, actor: Actor) {
    const s = (await statements().doc(statementId).get()).data() as any;
    if (!s || s.status !== 'ISSUED') throw new AppError(404, 'Statement not found');
    const note = clean(input.note, 400);
    if (!note) throw new AppError(400, 'Say what is being questioned');
    if (!Number.isInteger(input.amountCents) || input.amountCents <= 0 || input.amountCents > Number(s.totalCents)) {
      throw new AppError(400, 'Enter the amount in question');
    }
    await disputes().doc().set({
      programmeId: s.programmeId,
      statementId,
      statementNumber: s.number,
      amountCents: input.amountCents,
      note,
      status: 'OPEN',
      raisedBy: actor,
      createdAt: FieldValue.serverTimestamp(),
    });
    return this.account(s.programmeId);
  },

  async rejectDispute(disputeId: string, reason: string, actor: Actor) {
    const ref = disputes().doc(disputeId);
    const d = (await ref.get()).data() as any;
    if (!d) throw new AppError(404, 'Not found');
    const why = clean(reason);
    if (!why) throw new AppError(400, 'Say why the charge stands');
    if (d.status === 'OPEN') {
      await ref.set({ status: 'REJECTED', resolution: why, resolvedBy: actor, resolvedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
    return this.account(d.programmeId);
  },

  /** Everything the company owes and has paid, and how old the unpaid part is. */
  async account(programmeId: string, opts: { today?: string } = {}) {
    const p = await requireCompanyProgramme(programmeId);
    const [sSnap, pSnap, cSnap, dSnap] = await Promise.all([
      statements().where('programmeId', '==', programmeId).get(),
      payments().where('programmeId', '==', programmeId).get(),
      credits().where('programmeId', '==', programmeId).get(),
      disputes().where('programmeId', '==', programmeId).get(),
    ]);
    const all = sSnap.docs.map((d) => ({ id: d.id, d: d.data() as any }));
    const issued = all.filter((s) => s.d.status === 'ISSUED');
    const paid = pSnap.docs.map((d) => ({ id: d.id, d: d.data() as any }));
    const received = paid.filter((x) => x.d.status !== 'REVERSED').reduce((n, x) => n + Number(x.d.amountCents), 0);
    const aged = ageReceivables(
      issued.map((s) => ({ id: s.id, issuedDate: s.d.issuedDate, totalCents: Number(s.d.totalCents), creditedCents: Number(s.d.creditedCents ?? 0) })),
      received,
      opts.today ?? todayInAccra(),
    );
    const agedBy = new Map(aged.statements.map((a) => [a.id, a]));
    return {
      programmeId,
      programmeName: p.name as string,
      institutionName: (p.institutionName as string) ?? '',
      billedCents: issued.reduce((n, s) => n + Number(s.d.totalCents), 0),
      creditedCents: issued.reduce((n, s) => n + Number(s.d.creditedCents ?? 0), 0),
      receivedCents: received,
      outstandingCents: aged.outstandingCents,
      onAccountCents: aged.onAccountCents,
      aged: aged.buckets,
      statements: all
        .map((s) => ({
          ...statementDto(s.id, s.d),
          creditedCents: Number(s.d.creditedCents ?? 0),
          paidCents: agedBy.get(s.id)?.paidCents ?? 0,
          outstandingCents: agedBy.get(s.id)?.outstandingCents ?? 0,
          daysOld: agedBy.get(s.id)?.daysOld ?? 0,
        }))
        .sort((a, b) => b.from.localeCompare(a.from)),
      payments: paid
        .map((x) => ({
          id: x.id,
          amountCents: Number(x.d.amountCents),
          method: x.d.method as PayMethod,
          reference: (x.d.reference as string) ?? '',
          receivedDate: x.d.receivedDate as string,
          note: (x.d.note as string) ?? '',
          status: x.d.status as 'RECORDED' | 'REVERSED',
          recordedBy: x.d.recordedBy?.name ?? '',
          reversalReason: x.d.reversal?.reason ?? null,
        }))
        .sort((a, b) => b.receivedDate.localeCompare(a.receivedDate)),
      credits: cSnap.docs
        .map((d) => {
          const c = d.data() as any;
          return { id: d.id, statementId: c.statementId as string, statementNumber: c.statementNumber as string, amountCents: Number(c.amountCents), reason: c.reason as string, by: c.by?.name ?? '', at: iso(c.createdAt) };
        })
        .sort((a, b) => (b.at ?? '').localeCompare(a.at ?? '')),
      disputes: dSnap.docs
        .map((d) => {
          const x = d.data() as any;
          return { id: d.id, statementId: x.statementId as string, statementNumber: x.statementNumber as string, amountCents: Number(x.amountCents), note: x.note as string, status: x.status as 'OPEN' | 'CREDITED' | 'REJECTED', resolution: (x.resolution as string | null) ?? null, raisedBy: x.raisedBy?.name ?? '', at: iso(x.createdAt) };
        })
        .sort((a, b) => (b.at ?? '').localeCompare(a.at ?? '')),
    };
  },
};
