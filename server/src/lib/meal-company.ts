/**
 * Company (pre-order) meal programmes: the rules, with no clock and no
 * database, so they can be tested alone.
 *
 *   - when ordering for a day closes (the cut-off)
 *   - what the company is charged for a period, under each contract rule
 *   - how old each unpaid statement is
 *
 * Money is whole pesewas. Ghana is UTC all year, so a store's day is the UTC
 * day (same assumption as meal-serving's `todayInAccra`).
 */

export type ChargeRule = 'COLLECTED' | 'ORDERED_AT_CUTOFF' | 'GUARANTEED_MINIMUM';

/**
 * The instant ordering closes for `date`. `cutoffTime` is HH:MM on the day
 * `daysBefore` days ahead of the serving day. No time set means ordering closes
 * as the serving day starts.
 */
export function cutoffAtMs(date: string, cutoffTime: string | null, daysBefore = 0): number {
  const dayStart = Date.parse(`${date}T00:00:00Z`);
  const days = Math.max(0, Math.min(14, Math.floor(daysBefore || 0)));
  if (!cutoffTime || !/^([01]\d|2[0-3]):[0-5]\d$/.test(cutoffTime)) return dayStart - days * 86_400_000;
  const [h, m] = cutoffTime.split(':').map(Number);
  return dayStart - days * 86_400_000 + (h * 60 + m) * 60_000;
}

export const orderingClosed = (date: string, cutoffTime: string | null, daysBefore: number, nowMs: number) =>
  nowMs >= cutoffAtMs(date, cutoffTime, daysBefore);

export interface OrderFact {
  memberId: string;
  memberName: string;
  group: string;
  date: string;
  slotId: string;
  dishName: string;
}
export interface CollectionFact {
  memberId: string;
  memberName: string;
  group: string;
  date: string;
  slotId: string;
  slotName: string;
  priceCents: number;
}
export interface SlotDay {
  date: string;
  slotId: string;
  slotName: string;
  /** null = no price on that day, so nothing can be charged for it. */
  priceCents: number | null;
  /** Ordering for this day and slot has closed. */
  closed: boolean;
}

export type ChargeKind = 'COLLECTED' | 'ORDERED_NOT_COLLECTED' | 'MINIMUM_SHORTFALL';
export interface ChargeLine {
  kind: ChargeKind;
  /** null for a shortfall line: it belongs to the day, not to a person. */
  memberId: string | null;
  memberName: string;
  group: string;
  date: string;
  slotId: string;
  slotName: string;
  dishName: string;
  quantity: number;
  amountCents: number;
}

/**
 * What the company owes for the given days, under its contract rule.
 *
 *   COLLECTED            every meal handed over, and nothing else.
 *   ORDERED_AT_CUTOFF    every meal handed over, plus every order that stood
 *                        at the cut-off and was not collected.
 *   GUARANTEED_MINIMUM   every meal handed over, plus, per day and slot, the
 *                        gap up to the agreed minimum.
 *
 * A meal handed over is always charged, ordered or not: it was eaten. One
 * person, day and slot is charged at most once.
 */
export function computeCharges(input: {
  rule: ChargeRule;
  guaranteedMinimum: number;
  slotDays: SlotDay[];
  orders: OrderFact[];
  collections: CollectionFact[];
}): ChargeLine[] {
  const lines: ChargeLine[] = [];
  const key = (m: string, d: string, s: string) => `${m}|${d}|${s}`;
  const dishOf = new Map(input.orders.map((o) => [key(o.memberId, o.date, o.slotId), o.dishName]));
  const collected = new Set<string>();
  const perSlotDay = new Map<string, number>();

  for (const c of input.collections) {
    const k = key(c.memberId, c.date, c.slotId);
    if (collected.has(k)) continue;
    collected.add(k);
    perSlotDay.set(`${c.date}|${c.slotId}`, (perSlotDay.get(`${c.date}|${c.slotId}`) ?? 0) + 1);
    lines.push({
      kind: 'COLLECTED',
      memberId: c.memberId,
      memberName: c.memberName,
      group: c.group,
      date: c.date,
      slotId: c.slotId,
      slotName: c.slotName,
      dishName: dishOf.get(k) ?? '',
      quantity: 1,
      amountCents: c.priceCents,
    });
  }

  const slotDay = new Map(input.slotDays.map((s) => [`${s.date}|${s.slotId}`, s]));
  if (input.rule === 'ORDERED_AT_CUTOFF') {
    const seen = new Set<string>();
    for (const o of input.orders) {
      const k = key(o.memberId, o.date, o.slotId);
      const sd = slotDay.get(`${o.date}|${o.slotId}`);
      // Still open to change, or no price that day: not chargeable.
      if (!sd || !sd.closed || sd.priceCents === null) continue;
      if (collected.has(k) || seen.has(k)) continue;
      seen.add(k);
      lines.push({
        kind: 'ORDERED_NOT_COLLECTED',
        memberId: o.memberId,
        memberName: o.memberName,
        group: o.group,
        date: o.date,
        slotId: o.slotId,
        slotName: sd.slotName,
        dishName: o.dishName,
        quantity: 1,
        amountCents: sd.priceCents,
      });
    }
  }
  if (input.rule === 'GUARANTEED_MINIMUM' && input.guaranteedMinimum > 0) {
    for (const sd of input.slotDays) {
      if (sd.priceCents === null || !sd.closed) continue;
      const gap = input.guaranteedMinimum - (perSlotDay.get(`${sd.date}|${sd.slotId}`) ?? 0);
      if (gap <= 0) continue;
      lines.push({
        kind: 'MINIMUM_SHORTFALL',
        memberId: null,
        memberName: 'Guaranteed minimum',
        group: '',
        date: sd.date,
        slotId: sd.slotId,
        slotName: sd.slotName,
        dishName: '',
        quantity: gap,
        amountCents: gap * sd.priceCents,
      });
    }
  }
  return lines.sort(
    (a, b) => a.date.localeCompare(b.date) || a.slotName.localeCompare(b.slotName) || a.memberName.localeCompare(b.memberName),
  );
}

export interface StatementFact {
  id: string;
  /** YYYY-MM-DD the statement was issued. */
  issuedDate: string;
  totalCents: number;
  creditedCents: number;
}
export interface AgedStatement extends StatementFact {
  paidCents: number;
  outstandingCents: number;
  daysOld: number;
}

/**
 * Money received is set against the oldest statement first. Nothing is stored
 * per statement: this is worked out each time from the statements and the total
 * received, so the two can never disagree.
 */
export function ageReceivables(statements: StatementFact[], receivedCents: number, today: string) {
  let left = Math.max(0, receivedCents);
  const rows: AgedStatement[] = [...statements]
    .sort((a, b) => a.issuedDate.localeCompare(b.issuedDate) || a.id.localeCompare(b.id))
    .map((s) => {
      const due = Math.max(0, s.totalCents - s.creditedCents);
      const paid = Math.min(due, left);
      left -= paid;
      const daysOld = Math.max(0, Math.round((Date.parse(`${today}T00:00:00Z`) - Date.parse(`${s.issuedDate}T00:00:00Z`)) / 86_400_000));
      return { ...s, paidCents: paid, outstandingCents: due - paid, daysOld };
    });
  const buckets = { current: 0, days31to60: 0, days61to90: 0, over90: 0 };
  for (const r of rows) {
    if (r.daysOld <= 30) buckets.current += r.outstandingCents;
    else if (r.daysOld <= 60) buckets.days31to60 += r.outstandingCents;
    else if (r.daysOld <= 90) buckets.days61to90 += r.outstandingCents;
    else buckets.over90 += r.outstandingCents;
  }
  return {
    statements: rows,
    buckets,
    outstandingCents: rows.reduce((n, r) => n + r.outstandingCents, 0),
    /** Paid ahead of any statement: held for the company, not income. */
    onAccountCents: left,
  };
}
