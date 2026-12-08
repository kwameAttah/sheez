import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantId, getTenantRoot } from '../lib/tenant-context.js';
import { KitchenStatus, OrderType } from '../constants/enums.js';
import { fundingState } from '../lib/meal-balance.js';
import { cutoffAtMs } from '../lib/meal-company.js';
import { AppError } from '../middleware/errorHandler.js';
import { featureFlagService } from './feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY, slotPriceOn } from './meal-programme.service.js';
import { todayInAccra } from './meal-serving.service.js';

/**
 * Meal programmes on the Kitchen Display (PRD section 9, change CR-3; finance
 * review INT-STK-01).
 *
 * For every live programme that serves today, and every meal slot it has, the
 * kitchen gets ONE ticket: how many to cook for. It is a FORECAST. It is not a
 * sale, not an order, and it charges nobody: a child is only ever charged when
 * a meal is handed over at the serving list.
 *
 * The ticket is worked out when the board asks for it; nothing is written until
 * the kitchen moves it (Start, Ready, Done), and then only its own small state
 * doc `mp_kitchen_days/{id}`. No `sales` or `delivery_orders` doc is created, so
 * nothing here can reach revenue, stock or the till's reports.
 *
 * The kitchen board polls every few seconds, so the headcount is cached for a
 * minute per programme and day rather than re-reading every member each time.
 */

const PREFIX = 'mpk__';
export const isProgrammeTicketId = (id: string) => id.startsWith(PREFIX);

const root = () => getTenantRoot();
const programmes = () => root().collection('mp_programmes');
const members = () => root().collection('mp_members');
const balances = () => root().collection('mp_balances');
const servings = () => root().collection('mp_servings');
const kitchenDays = () => root().collection('mp_kitchen_days');
const orders = () => root().collection('mp_orders');

const isoWeekday = (date: string) => ((new Date(`${date}T00:00:00Z`).getUTCDay() + 6) % 7) + 1;

interface Headcount {
  expected: number;
  /** slotId → members whose advance covers that slot's price today. */
  covered: Record<string, number>;
  /** slotId → meals handed over so far today. */
  served: Record<string, number>;
  /** slotId → dish name → orders standing (programmes counted by order). */
  ordered: Record<string, Record<string, number>>;
}

const cache = new Map<string, { at: number; value: Headcount }>();
const CACHE_MS = 60_000;

/** Test seam: forget every cached headcount. */
export function clearMealKitchenCache() {
  cache.clear();
}

async function headcount(programmeId: string, programme: any, date: string): Promise<Headcount> {
  const key = `${getTenantId()}|${programmeId}|${date}`;
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < CACHE_MS) return hit.value;

  const byOrder = programme.countBasis === 'ORDER';
  const [memberSnap, balanceSnap, servingSnap, orderSnap] = await Promise.all([
    members().where('programmeId', '==', programmeId).get(),
    balances().where('programmeId', '==', programmeId).get(),
    servings().where('dayKey', '==', `${programmeId}__${date}`).get(),
    byOrder ? orders().where('dayKey', '==', `${programmeId}__${date}`).get() : Promise.resolve(null),
  ]);
  const ordered: Record<string, Record<string, number>> = {};
  for (const d of orderSnap?.docs ?? []) {
    const o = d.data() as any;
    if (o.status !== 'ORDERED') continue;
    ordered[o.slotId] = ordered[o.slotId] ?? {};
    ordered[o.slotId][o.dishName] = (ordered[o.slotId][o.dishName] ?? 0) + 1;
  }
  const active = memberSnap.docs.filter((d) => (d.data() as any).status === 'ACTIVE').map((d) => d.id);
  const bal = new Map(balanceSnap.docs.map((d) => [d.id, d.data() as any]));
  const rules = { allowAdvance: programme.allowAdvance !== false, allowArrears: programme.allowArrears !== false };
  const guardianPays = programme.payer !== 'INSTITUTION';
  const covered: Record<string, number> = {};
  const served: Record<string, number> = {};
  for (const slot of programme.slots ?? []) {
    const price = slotPriceOn(slot, date);
    covered[slot.id] =
      price === null
        ? 0
        : !guardianPays
          ? active.length
          : active.filter((id) => {
              const b = bal.get(id);
              return fundingState({ advanceCents: Number(b?.advanceCents ?? 0), arrearsCents: Number(b?.arrearsCents ?? 0) }, price, rules) === 'COVERED';
            }).length;
    served[slot.id] = servingSnap.docs.filter((d) => (d.data() as any).slotId === slot.id && (d.data() as any).status === 'ACTIVE').length;
  }
  const value = { expected: active.length, covered, served, ordered };
  cache.set(key, { at: Date.now(), value });
  return value;
}

function ticketId(programmeId: string, date: string, slotId: string) {
  return `${PREFIX}${programmeId}__${date}__${slotId}`;
}

function parseTicketId(id: string) {
  const parts = id.slice(PREFIX.length).split('__');
  if (!isProgrammeTicketId(id) || parts.length !== 3) throw new AppError(404, 'Order not found');
  return { programmeId: parts[0], date: parts[1], slotId: parts[2] };
}

function shape(id: string, programme: any, slot: any, date: string, count: Headcount, state: any) {
  const guardianPays = programme.payer !== 'INSTITUTION';
  const served = count.served[slot.id] ?? 0;
  const dayStart = new Date(`${date}T00:00:00Z`);
  // A programme counted by order cooks what was ordered, dish by dish (finance
  // review MP-035). One counted at the queue cooks for everyone on the list.
  const byOrder = programme.countBasis === 'ORDER';
  const dishTotals = Object.entries(count.ordered[slot.id] ?? {}).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  const orderedTotal = dishTotals.reduce((n, [, c]) => n + c, 0);
  const closesAt = cutoffAtMs(date, programme.cutoffTime ?? null, programme.cutoffDaysBefore ?? 0);
  const open = byOrder && Date.now() < closesAt;
  return {
    id,
    source: 'programme' as const,
    // What the kitchen reads first: who it is for.
    orderNumber: programme.institutionName || programme.name,
    orderType: OrderType.DINE_IN,
    kitchenStatus: (state?.kitchenStatus as KitchenStatus | undefined) ?? KitchenStatus.NEW,
    kitchenSentAt: dayStart,
    kitchenReadyAt: (state?.kitchenReadyAt as Timestamp | undefined)?.toDate() ?? null,
    kitchenClearedAt: null,
    kitchenNotes: byOrder
      ? `${orderedTotal} of ${count.expected} have ordered. ${open ? `Orders can still change until ${new Date(closesAt).toISOString().slice(11, 16)}.` : 'Ordering has closed.'} Not a sale.`
      : 'Forecast only, not a sale. A meal is charged when it is served.',
    createdAt: dayStart,
    customerName: programme.name,
    table: null,
    user: null,
    isProgramme: true,
    programme: {
      id: id.slice(PREFIX.length).split('__')[0],
      name: programme.name,
      institutionName: programme.institutionName ?? '',
      slotName: slot.name,
      date,
      expected: count.expected,
      byOrder,
      ordered: byOrder ? orderedTotal : null,
      orderingOpen: open,
      paidAhead: guardianPays ? (count.covered[slot.id] ?? 0) : null,
      servedSoFar: served,
    },
    items: byOrder
      ? dishTotals.length
        ? dishTotals.map(([dishName, n], i) => ({
            id: `${id}__dish${i}`,
            quantity: n,
            productName: dishName,
            unitPrice: 0,
            modifiers: null,
            notes: i === 0 ? `${slot.name} · ${served} served so far` : '',
            product: null,
          }))
        : [{ id: `${id}__line`, quantity: 0, productName: `${slot.name}: no orders yet`, unitPrice: 0, modifiers: null, notes: '', product: null }]
      : [
      {
        id: `${id}__line`,
        quantity: count.expected,
        productName: slot.name,
        unitPrice: 0,
        modifiers: null,
        notes: [
          guardianPays ? `${count.covered[slot.id] ?? 0} paid ahead` : null,
          `${served} served so far`,
        ]
          .filter(Boolean)
          .join(' · '),
        product: null,
      },
    ],
  };
}

export const mealKitchenService = {
  /**
   * Today's programme tickets in the given kitchen statuses. Empty (and one
   * cheap flag read) for a store without meal programmes.
   */
  async todaysTickets(statuses: KitchenStatus[], opts: { today?: string } = {}) {
    if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) return [];
    const date = opts.today ?? todayInAccra();
    const snap = await programmes().where('status', '==', 'ACTIVE').get();
    const out = [];
    for (const d of snap.docs) {
      const p = d.data() as any;
      if (date < p.startDate || (p.endDate && date > p.endDate)) continue;
      if (!(p.weekdays ?? [1, 2, 3, 4, 5]).includes(isoWeekday(date))) continue;
      const slots = (p.slots ?? []).filter((s: any) => slotPriceOn(s, date) !== null);
      if (slots.length === 0) continue;
      const count = await headcount(d.id, p, date);
      // Nobody to cook for is not a ticket.
      if (count.expected === 0) continue;
      const states = await root()
        .firestore.getAll(...slots.map((s: any) => kitchenDays().doc(ticketId(d.id, date, s.id))));
      slots.forEach((s: any, i: number) => {
        const ticket = shape(ticketId(d.id, date, s.id), p, s, date, count, states[i].data());
        if (statuses.includes(ticket.kitchenStatus)) out.push(ticket);
      });
    }
    return out;
  },

  async get(id: string) {
    const { programmeId, date, slotId } = parseTicketId(id);
    const pSnap = await programmes().doc(programmeId).get();
    const p = pSnap.data() as any;
    const slot = (p?.slots ?? []).find((s: any) => s.id === slotId);
    if (!pSnap.exists || !slot) throw new AppError(404, 'Order not found');
    const [count, state] = await Promise.all([headcount(programmeId, p, date), kitchenDays().doc(id).get()]);
    return shape(id, p, slot, date, count, state.data());
  },

  /** The kitchen moving its ticket. Writes the ticket's own state and nothing else. */
  async updateStatus(id: string, status: KitchenStatus, user?: { id: string; name: string }) {
    const { programmeId, date, slotId } = parseTicketId(id);
    const pSnap = await programmes().doc(programmeId).get();
    if (!pSnap.exists || !((pSnap.data() as any).slots ?? []).some((s: any) => s.id === slotId)) {
      throw new AppError(404, 'Order not found');
    }
    const patch: Record<string, unknown> = {
      programmeId,
      date,
      slotId,
      kitchenStatus: status,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (status === KitchenStatus.READY) patch.kitchenReadyAt = FieldValue.serverTimestamp();
    if (user) patch.updatedBy = user;
    await kitchenDays().doc(id).set(patch, { merge: true });
    return this.get(id);
  },
};
