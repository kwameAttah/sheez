#!/usr/bin/env tsx
/** Pure test of the company meal rules: `npx tsx scripts/test-meal-company.ts` */
import { ageReceivables, computeCharges, cutoffAtMs, orderingClosed, type SlotDay } from '../src/lib/meal-company.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const at = (s: string) => Date.parse(s);

console.log('\nCut-off');
check('same day at 09:30', cutoffAtMs('2027-01-11', '09:30', 0) === at('2027-01-11T09:30:00Z'));
check('the day before at 16:00', cutoffAtMs('2027-01-11', '16:00', 1) === at('2027-01-10T16:00:00Z'));
check('no time set closes as the day starts', cutoffAtMs('2027-01-11', null, 0) === at('2027-01-11T00:00:00Z'));
check('open a minute before', !orderingClosed('2027-01-11', '09:30', 0, at('2027-01-11T09:29:00Z')));
check('closed on the minute', orderingClosed('2027-01-11', '09:30', 0, at('2027-01-11T09:30:00Z')));

const sd = (date: string, closed = true, priceCents: number | null = 3000): SlotDay => ({ date, slotId: 'l', slotName: 'Lunch', priceCents, closed });
const person = (id: string) => ({ memberId: id, memberName: id.toUpperCase(), group: 'Ops' });
const order = (id: string, date: string, dish = 'Jollof') => ({ ...person(id), date, slotId: 'l', dishName: dish });
const coll = (id: string, date: string) => ({ ...person(id), date, slotId: 'l', slotName: 'Lunch', priceCents: 3000 });
const total = (l: { amountCents: number }[]) => l.reduce((n, x) => n + x.amountCents, 0);

console.log('\nCharged for what was collected');
const base = {
  guaranteedMinimum: 0,
  slotDays: [sd('2027-01-11'), sd('2027-01-12')],
  orders: [order('a', '2027-01-11'), order('b', '2027-01-11', 'Waakye'), order('c', '2027-01-11')],
  collections: [coll('a', '2027-01-11'), coll('b', '2027-01-11'), coll('d', '2027-01-11')],
};
let l = computeCharges({ ...base, rule: 'COLLECTED' });
check('three collected, three charged', l.length === 3 && total(l) === 9000);
check('the order that was not collected is free', !l.some((x) => x.memberId === 'c'));
check('a walk-in with no order is charged', l.some((x) => x.memberId === 'd' && x.dishName === ''));
check('the dish ordered is carried onto the line', l.find((x) => x.memberId === 'b')!.dishName === 'Waakye');
check('the same person, day and slot is charged once', computeCharges({ ...base, rule: 'COLLECTED', collections: [coll('a', '2027-01-11'), coll('a', '2027-01-11')] }).length === 1);

console.log('\nCharged for what was ordered at the cut-off');
l = computeCharges({ ...base, rule: 'ORDERED_AT_CUTOFF' });
check('collected meals plus the uncollected order', l.length === 4 && total(l) === 12000);
check('the uncollected order is marked as such', l.find((x) => x.memberId === 'c')!.kind === 'ORDERED_NOT_COLLECTED');
check('an order still open to change is not charged',
  computeCharges({ ...base, rule: 'ORDERED_AT_CUTOFF', slotDays: [sd('2027-01-11', false)], collections: [] }).length === 0);
check('no price that day, no charge',
  computeCharges({ ...base, rule: 'ORDERED_AT_CUTOFF', slotDays: [sd('2027-01-11', true, null)], collections: [] }).length === 0);

console.log('\nGuaranteed minimum');
l = computeCharges({ ...base, rule: 'GUARANTEED_MINIMUM', guaranteedMinimum: 5 });
check('day one: 3 collected plus a gap of 2', l.filter((x) => x.date === '2027-01-11').reduce((n, x) => n + x.quantity, 0) === 5);
check('day two: nobody came, the full minimum', l.find((x) => x.date === '2027-01-12')!.quantity === 5);
check('total is the minimum on both days', total(l) === 10 * 3000);
check('above the minimum there is no gap line',
  computeCharges({ ...base, rule: 'GUARANTEED_MINIMUM', guaranteedMinimum: 2, slotDays: [sd('2027-01-11')] }).every((x) => x.kind === 'COLLECTED'));
check('a minimum of zero behaves like collected only', total(computeCharges({ ...base, rule: 'GUARANTEED_MINIMUM' })) === 9000);

console.log('\nAged amounts owed');
const st = [
  { id: 's1', issuedDate: '2026-12-01', totalCents: 100000, creditedCents: 10000 },
  { id: 's2', issuedDate: '2027-01-05', totalCents: 50000, creditedCents: 0 },
  { id: 's3', issuedDate: '2027-02-20', totalCents: 20000, creditedCents: 0 },
];
let a = ageReceivables(st, 100000, '2027-03-01');
check('money goes to the oldest statement first', a.statements[0].outstandingCents === 0 && a.statements[1].paidCents === 10000);
check('what is still owed', a.outstandingCents === 60000);
check('aged by days since issue', a.buckets.current === 20000 && a.buckets.days31to60 === 40000 && a.buckets.over90 === 0, JSON.stringify(a.buckets));
check('a credit note reduces what is owed, not what was paid', a.statements[0].paidCents === 90000);
a = ageReceivables(st, 200000, '2027-03-01');
check('money beyond every statement is held on account', a.outstandingCents === 0 && a.onAccountCents === 40000);
a = ageReceivables([], 5000, '2027-03-01');
check('money before any statement is on account', a.onAccountCents === 5000);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
