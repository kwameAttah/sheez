#!/usr/bin/env tsx
/**
 * Pure test for the meal balance rules (src/lib/meal-balance.ts), using the
 * finance review's own figures (a GHS 25 meal).
 *
 *   cd server && npx tsx scripts/test-meal-balance.ts
 */
import { applyReceipt, applyReceiptReversal, applyServe, applyServeReversal, fundingState, takeFromAdvance, ZERO_BALANCE } from '../src/lib/meal-balance.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}
const RULES = { allowAdvance: true, allowArrears: true };
const MEAL = 2500;

console.log('\nServing');
const a = applyServe({ advanceCents: 5000, arrearsCents: 0 }, MEAL, RULES);
check('UAT-05: GHS 50 advance, one meal → GHS 25 left, nothing owed', a.ok && a.next.advanceCents === 2500 && a.next.arrearsCents === 0 && a.appliedAdvanceCents === 2500);
const b = applyServe(ZERO_BALANCE, MEAL, RULES);
check('UAT-06: no money, served → owes GHS 25', b.ok && b.next.arrearsCents === 2500 && b.next.advanceCents === 0 && b.arrearsCents === 2500);
const c = applyServe({ advanceCents: 1000, arrearsCents: 0 }, MEAL, RULES);
check('UAT-07: GHS 10 advance → advance to zero, owes GHS 15', c.ok && c.next.advanceCents === 0 && c.next.arrearsCents === 1500 && c.appliedAdvanceCents === 1000);
const d = applyServe({ advanceCents: 0, arrearsCents: 4000 }, MEAL, RULES);
check('what is owed adds up, meal by meal', d.ok && d.next.arrearsCents === 6500);
const e = applyServe({ advanceCents: 1000, arrearsCents: 0 }, MEAL, { allowAdvance: true, allowArrears: false });
check('a programme that does not serve on credit refuses, saying how much is short', !e.ok && e.reason === 'NO_FUNDS' && e.shortCents === 1500);
const f = applyServe({ advanceCents: 5000, arrearsCents: 0 }, MEAL, { allowAdvance: false, allowArrears: true });
check('with prepayment switched off, the advance is left alone', f.ok && f.next.advanceCents === 5000 && f.next.arrearsCents === 2500);
check('a free meal changes nothing', (() => { const z = applyServe({ advanceCents: 300, arrearsCents: 0 }, 0, RULES); return z.ok && z.next.advanceCents === 300 && z.next.arrearsCents === 0; })());
let threw = false;
try { applyServe(ZERO_BALANCE, 25.5, RULES); } catch { threw = true; }
check('a price that is not whole pesewas is rejected', threw);

console.log('\nThe worked example (finance review, Appendix C)');
let A = applyReceipt(ZERO_BALANCE, 6000, { settleArrearsFirst: true }).next;
let earned = 0;
for (let i = 0; i < 3; i++) {
  const s = applyServe(A, MEAL, RULES);
  if (s.ok) { A = s.next; earned += MEAL; }
}
const B = applyReceipt(ZERO_BALANCE, 4000, { settleArrearsFirst: true }).next;
check('child A: three lunches on GHS 60 → advance 0, owes GHS 15', A.advanceCents === 0 && A.arrearsCents === 1500);
check('child B: no lunch → GHS 40 still theirs', B.advanceCents === 4000 && B.arrearsCents === 0);
check('cash 100 + owed 15 = earned 75 + advances 40', 10000 + A.arrearsCents === earned + A.advanceCents + B.advanceCents);

console.log('\nReversing a meal');
const r1 = applyServeReversal({ advanceCents: 2500, arrearsCents: 0 }, { appliedAdvanceCents: 2500, arrearsCents: 0 });
check('a prepaid meal goes back to the advance', r1.next.advanceCents === 5000 && r1.next.arrearsCents === 0);
const r2 = applyServeReversal({ advanceCents: 0, arrearsCents: 2500 }, { appliedAdvanceCents: 0, arrearsCents: 2500 });
check('an unpaid meal comes off what is owed', r2.next.arrearsCents === 0 && r2.next.advanceCents === 0);
const r3 = applyServeReversal({ advanceCents: 0, arrearsCents: 1500 }, { appliedAdvanceCents: 1000, arrearsCents: 1500 });
check('a part-paid meal restores both parts', r3.next.advanceCents === 1000 && r3.next.arrearsCents === 0);
const r4 = applyServeReversal({ advanceCents: 0, arrearsCents: 0 }, { appliedAdvanceCents: 0, arrearsCents: 2500 });
check('UAT-14: already paid off → restored as advance, never negative owed', r4.next.advanceCents === 2500 && r4.next.arrearsCents === 0 && r4.restoredAdvanceCents === 2500);
const r5 = applyServeReversal({ advanceCents: 0, arrearsCents: 1000 }, { appliedAdvanceCents: 0, arrearsCents: 2500 });
check('part paid off → the paid part comes back as advance', r5.next.advanceCents === 1500 && r5.next.arrearsCents === 0);

console.log('\nMoney received');
const p1 = applyReceipt({ advanceCents: 0, arrearsCents: 7500 }, 7500, { settleArrearsFirst: true });
check('UAT-10: GHS 75 clears three unpaid meals, no advance', p1.next.arrearsCents === 0 && p1.next.advanceCents === 0 && p1.toArrearsCents === 7500);
const p2 = applyReceipt({ advanceCents: 0, arrearsCents: 1500 }, 5000, { settleArrearsFirst: true });
check('more than is owed: the rest becomes advance', p2.next.arrearsCents === 0 && p2.next.advanceCents === 3500);
const p3 = applyReceipt({ advanceCents: 0, arrearsCents: 1500 }, 5000, { settleArrearsFirst: false });
check('when told not to settle, what is owed is left alone', p3.next.arrearsCents === 1500 && p3.next.advanceCents === 5000);

console.log('\nHow a child stands before the meal');
check('enough advance: covered', fundingState({ advanceCents: 2500, arrearsCents: 0 }, MEAL, RULES) === 'COVERED');
check('some advance: part covered', fundingState({ advanceCents: 1000, arrearsCents: 0 }, MEAL, RULES) === 'PART_COVERED');
check('none: no funds', fundingState(ZERO_BALANCE, MEAL, RULES) === 'NO_FUNDS');

console.log('\nA payment that bounced');
const x1 = applyReceiptReversal({ advanceCents: 5000, arrearsCents: 0 }, { toAdvanceCents: 5000, toArrearsCents: 0 });
check('untouched advance is simply taken back', x1.next.advanceCents === 0 && x1.next.arrearsCents === 0);
const x2 = applyReceiptReversal({ advanceCents: 2500, arrearsCents: 0 }, { toAdvanceCents: 5000, toArrearsCents: 0 });
check('advance already eaten becomes money owed', x2.next.advanceCents === 0 && x2.next.arrearsCents === 2500);
const x3 = applyReceiptReversal({ advanceCents: 0, arrearsCents: 0 }, { toAdvanceCents: 0, toArrearsCents: 7500 });
check('what it had settled is owed again', x3.next.arrearsCents === 7500);

console.log('\nMoving money out of an advance');
const t1 = takeFromAdvance({ advanceCents: 4000, arrearsCents: 0 }, 2000);
check('UAT-13: GHS 20 of GHS 40 can move', t1.ok && t1.next.advanceCents === 2000);
const t2 = takeFromAdvance({ advanceCents: 1000, arrearsCents: 0 }, 2000);
check('more than is there cannot, and it says how much is', !t2.ok && t2.availableCents === 1000);
check('money owed can never be moved', !takeFromAdvance({ advanceCents: 0, arrearsCents: 5000 }, 1000).ok);
check('nothing is not a transfer', !takeFromAdvance({ advanceCents: 4000, arrearsCents: 0 }, 0).ok);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
