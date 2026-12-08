#!/usr/bin/env tsx
/** Pure test of the meal-programme posting map: `npx tsx scripts/test-ledger-meal.ts` */
import { DEFAULT_MEAL_ACCOUNTS as A, movementLines, openingLines, pair, statementExtrasCents } from '../src/lib/ledger-meal.js';
import { validateJournalLines } from '../src/lib/ledger-core.js';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
type L = { accountCode: string; debitCents: number; creditCents: number };
const show = (l: L[] | null) => (l ?? []).map((x) => `${x.debitCents ? 'Dr' : 'Cr'} ${x.accountCode} ${x.debitCents || x.creditCents}`).sort().join(', ');
const is = (l: L[] | null, want: string) => show(l) === want.split(', ').sort().join(', ');
const balanced = (l: L[] | null) => !!l && validateJournalLines(l as any).ok;

console.log('\nA guardian pays');
let l = movementLines({ type: 'PAYMENT_VERIFIED', amountCents: 10000, advanceDeltaCents: 10000, method: 'MOBILE_MONEY' }, A);
check('all of it ahead: MoMo to deposits', is(l, 'Dr 1110 10000, Cr 2320 10000') && balanced(l), show(l));
l = movementLines({ type: 'PAYMENT_VERIFIED', amountCents: 10000, advanceDeltaCents: 7500, arrearsDeltaCents: -2500, method: 'BANK_TRANSFER' }, A);
check('part settles meals owed: bank to receivables and deposits', is(l, 'Dr 1020 10000, Cr 1200 2500, Cr 2320 7500') && balanced(l), show(l));
check('no income line on a payment', !(l ?? []).some((x) => x.accountCode === A.income));
l = movementLines({ type: 'PAYMENT_VERIFIED', amountCents: 5000, advanceDeltaCents: 5000, method: 'CASH' }, A);
check('cash goes to cash on hand', is(l, 'Dr 1000 5000, Cr 2320 5000'));

console.log('\nA meal is served');
l = movementLines({ type: 'MEAL_SERVED', amountCents: 2500, advanceDeltaCents: -2500, billTo: 'GUARDIAN' }, A);
check('from money paid ahead: deposits become income', is(l, 'Dr 2320 2500, Cr 4050 2500') && balanced(l), show(l));
l = movementLines({ type: 'MEAL_SERVED', amountCents: 2500, arrearsDeltaCents: 2500, billTo: 'GUARDIAN' }, A);
check('on credit: a receivable and income', is(l, 'Dr 1200 2500, Cr 4050 2500'));
l = movementLines({ type: 'MEAL_SERVED', amountCents: 2500, advanceDeltaCents: -1000, arrearsDeltaCents: 1500, billTo: 'GUARDIAN' }, A);
check('part of each', is(l, 'Dr 2320 1000, Dr 1200 1500, Cr 4050 2500') && balanced(l), show(l));
l = movementLines({ type: 'MEAL_SERVED', amountCents: 3000, billTo: 'INSTITUTION' }, A);
check('a company meal: the company owes, income is earned', is(l, 'Dr 1200 3000, Cr 4050 3000'));

console.log('\nCorrections are the opposite');
l = movementLines({ type: 'MEAL_REVERSED', amountCents: 2500, advanceDeltaCents: 2500, billTo: 'GUARDIAN' }, A);
check('a reversed meal gives the money back and takes the income back', is(l, 'Dr 4050 2500, Cr 2320 2500'));
l = movementLines({ type: 'MEAL_REVERSED', amountCents: 3000, billTo: 'INSTITUTION' }, A);
check('a reversed company meal', is(l, 'Dr 4050 3000, Cr 1200 3000'));
l = movementLines({ type: 'PAYMENT_REVERSED', amountCents: 10000, advanceDeltaCents: -4000, arrearsDeltaCents: 6000, method: 'MOBILE_MONEY' }, A);
check('a bounced payment: what was eaten is owed again', is(l, 'Dr 2320 4000, Dr 1200 6000, Cr 1110 10000') && balanced(l), show(l));

console.log('\nTransfers and refunds');
check('a transfer out posts nothing', movementLines({ type: 'ADVANCE_TRANSFER_OUT', amountCents: 2000, advanceDeltaCents: -2000 }, A) === null);
check('a transfer in posts nothing', movementLines({ type: 'ADVANCE_TRANSFER_IN', amountCents: 2000, advanceDeltaCents: 2000 }, A) === null);
l = movementLines({ type: 'REFUND_APPROVED', amountCents: 4000, advanceDeltaCents: -4000, heldDeltaCents: 4000 }, A);
check('approved: deposits to refunds payable, no money yet', is(l, 'Dr 2320 4000, Cr 2330 4000'));
l = movementLines({ type: 'REFUND_CANCELLED', amountCents: 4000, advanceDeltaCents: 4000, heldDeltaCents: -4000 }, A);
check('cancelled: back again', is(l, 'Dr 2330 4000, Cr 2320 4000'));
l = movementLines({ type: 'REFUND_DISBURSED', amountCents: 4000, heldDeltaCents: -4000, method: 'MOBILE_MONEY' }, A);
check('paid out: refunds payable to MoMo', is(l, 'Dr 2330 4000, Cr 1110 4000'));

console.log('\nCutover and the company side');
l = movementLines({ type: 'OPENING_BALANCE', amountCents: 0, advanceDeltaCents: 5000 }, A);
check('money brought in at cutover is against opening equity, not income', is(l, 'Dr 3900 5000, Cr 2320 5000'));
l = openingLines({ advanceCents: 50000, arrearsCents: 20000, heldCents: 4000 }, A);
check('the opening entry balances', balanced(l) && is(l, 'Cr 2320 50000, Dr 1200 20000, Cr 2330 4000, Dr 3900 34000'), show(l));
check('nothing to open is no entry', openingLines({ advanceCents: 0, arrearsCents: 0, heldCents: 0 }, A) === null);
check('only the extras on a statement are new income',
  statementExtrasCents([{ kind: 'COLLECTED', amountCents: 9000 }, { kind: 'ORDERED_NOT_COLLECTED', amountCents: 3000 }, { kind: 'MINIMUM_SHORTFALL', amountCents: 6000 }]) === 9000);
check('a zero amount is no entry', pair('1200', '4050', 0) === null && movementLines({ type: 'MEAL_SERVED', amountCents: 0, billTo: 'GUARDIAN' }, A) === null);
check('an unknown event posts nothing', movementLines({ type: 'SOMETHING_NEW', amountCents: 100, advanceDeltaCents: 100 }, A) === null);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
