#!/usr/bin/env tsx
/**
 * Pure unit tests for the ledger rules (no emulator, no network):
 *
 *   cd server && npx tsx scripts/test-ledger-core.ts
 *
 * Pins the invariants the Firestore ledger relies on in place of PostgreSQL
 * constraints: a journal balances to the pesewa or is refused; every builder
 * the auto-poster uses produces a balanced journal for every shape of sale
 * (split tender, change, discount + coupon, tax, a settled online order with a
 * delivery fee, a fully discounted order); a reversal is an exact mirror.
 */

import {
  validateJournalLines,
  buildSaleLines,
  buildFinanceTxnLines,
  buildTillDifferenceLines,
  expectedTillCash,
  reverseLines,
  mergeLines,
  normalBalance,
  periodOf,
  addDays,
  isValidDate,
  periodsBetween,
  fingerprintOf,
  formatCents,
  buildBillLines,
  buildBillPaymentLines,
  averageUnitCost,
  issueStock,
  receiveStock,
  pairLines,
  type JournalLineInput,
  type SaleJournalInput,
} from '../src/lib/ledger-core.js';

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

const sum = (ls: JournalLineInput[], side: 'debitCents' | 'creditCents') => ls.reduce((s, l) => s + l[side], 0);
const on = (ls: JournalLineInput[] | null, code: string) => {
  const l = (ls ?? []).filter((x) => x.accountCode === code);
  return { d: l.reduce((s, x) => s + x.debitCents, 0), c: l.reduce((s, x) => s + x.creditCents, 0) };
};
const balanced = (ls: JournalLineInput[] | null) => !!ls && validateJournalLines(ls).ok;

const accounts: SaleJournalInput['accounts'] = {
  revenue: '4000',
  discounts: '4090',
  taxOutput: '2100',
  deliveryIncome: '4020',
  rounding: '6990',
  onlineClearing: '1130',
  receiptFor: (m) => ({ CASH: '1000', MOBILE_MONEY: '1100', CARD: '1120' } as Record<string, string>)[m] ?? '1130',
};

console.log('\nvalidateJournalLines');
check('balanced journal passes', validateJournalLines([
  { accountCode: '1000', debitCents: 1000, creditCents: 0 },
  { accountCode: '4000', debitCents: 0, creditCents: 1000 },
]).ok);
const off = validateJournalLines([
  { accountCode: '1000', debitCents: 1000, creditCents: 0 },
  { accountCode: '4000', debitCents: 0, creditCents: 999 },
]);
check('a pesewa out is refused', !off.ok && /differ by 0\.01/.test(off.error ?? ''), off.error ?? '');
check('single line refused', !validateJournalLines([{ accountCode: '1000', debitCents: 1, creditCents: 0 }]).ok);
check('both sides on one line refused', !validateJournalLines([
  { accountCode: '1000', debitCents: 5, creditCents: 5 },
  { accountCode: '4000', debitCents: 0, creditCents: 0 },
]).ok);
check('fractional pesewas refused', !validateJournalLines([
  { accountCode: '1000', debitCents: 10.5, creditCents: 0 },
  { accountCode: '4000', debitCents: 0, creditCents: 10.5 },
]).ok);
check('negative refused', !validateJournalLines([
  { accountCode: '1000', debitCents: -10, creditCents: 0 },
  { accountCode: '4000', debitCents: 0, creditCents: -10 },
]).ok);

console.log('\nbuildSaleLines');
// Plain cash sale with change: 25.00 paid with 50.00.
const cash = buildSaleLines({
  subtotalCents: 2500, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 2500,
  payments: [{ method: 'CASH', amountCents: 5000, changeCents: 2500 }],
  isOnlineOrder: false, branchId: 'main', accounts,
});
check('cash sale balances', balanced(cash));
check('till gets the net, not the tendered', on(cash, '1000').d === 2500);
check('revenue credited 25.00', on(cash, '4000').c === 2500);

// Split tender + discount + coupon + tax.
// subtotal 100.00, discount 10.00, coupon 5.00 → taxable 85.00, tax 12.75 → total 97.75
const split = buildSaleLines({
  subtotalCents: 10000, discountCents: 1000, couponDiscountCents: 500, taxCents: 1275, totalCents: 9775,
  payments: [
    { method: 'MOBILE_MONEY', amountCents: 5000, changeCents: 0 },
    { method: 'CASH', amountCents: 5000, changeCents: 225 },
  ],
  isOnlineOrder: false, branchId: 'main', accounts,
});
check('split-tender sale balances', balanced(split));
check('MoMo to clearing 50.00', on(split, '1100').d === 5000);
check('cash net of change 47.75', on(split, '1000').d === 4775);
check('discount + coupon on the contra account, not netted', on(split, '4090').d === 1500);
check('revenue is the gross subtotal', on(split, '4000').c === 10000);
check('tax to output account', on(split, '2100').c === 1275);
check('no rounding line when it adds up', on(split, '6990').d === 0 && on(split, '6990').c === 0);

// Settled online order: goods 60.00 + delivery 15.00 = 75.00, prepaid online 75.00.
const online = buildSaleLines({
  subtotalCents: 6000, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 7500,
  payments: [{ method: 'MOBILE_MONEY', amountCents: 7500, changeCents: 0, paidOnline: true }],
  isOnlineOrder: true, branchId: 'main', accounts,
});
check('online settle balances', balanced(online));
check('prepaid money sits in online clearing, not the drawer', on(online, '1130').d === 7500 && on(online, '1000').d === 0);
check('remainder is delivery fee income', on(online, '4020').c === 1500);

// Same remainder on a POS sale is NOT delivery income — it is surfaced as rounding.
const odd = buildSaleLines({
  subtotalCents: 1000, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 1001,
  payments: [{ method: 'CASH', amountCents: 1001, changeCents: 0 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('unexplained pesewa on a POS sale goes to rounding (visible, balanced)', balanced(odd) && on(odd, '6990').c === 1);

const free = buildSaleLines({
  subtotalCents: 2000, discountCents: 2000, couponDiscountCents: 0, taxCents: 0, totalCents: 0,
  payments: [{ method: 'CASH', amountCents: 0, changeCents: 0 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('fully discounted order still records revenue and the discount', balanced(free) && on(free, '4090').d === 2000);
const nothing = buildSaleLines({
  subtotalCents: 0, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 0,
  payments: [], isOnlineOrder: false, branchId: null, accounts,
});
check('a sale that moved nothing posts nothing', nothing === null);

const byCat = buildSaleLines({
  subtotalCents: 3000, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 3000,
  payments: [{ method: 'CARD', amountCents: 3000, changeCents: 0 }],
  revenueSplit: [{ accountCode: '4000', amountCents: 2000 }, { accountCode: '4010', amountCents: 1000 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('revenue split by category', balanced(byCat) && on(byCat, '4010').c === 1000 && on(byCat, '4000').c === 2000);
const shortSplit = buildSaleLines({
  subtotalCents: 3000, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 3000,
  payments: [{ method: 'CARD', amountCents: 3000, changeCents: 0 }],
  revenueSplit: [{ accountCode: '4010', amountCents: 1000 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('a split short of the subtotal tops up default revenue', balanced(shortSplit) && on(shortSplit, '4000').c === 2000);

// Fuzz: random sales always balance.
let fuzzOk = true;
for (let i = 0; i < 2000; i++) {
  const sub = Math.floor(Math.random() * 100000);
  const disc = Math.floor(Math.random() * sub * 0.3);
  const tax = Math.floor(Math.random() * 2000);
  const fee = Math.random() < 0.3 ? Math.floor(Math.random() * 3000) : 0;
  const total = sub - disc + tax + fee;
  const p1 = Math.floor(Math.random() * total);
  const change = Math.floor(Math.random() * 500);
  const ls = buildSaleLines({
    subtotalCents: sub, discountCents: disc, couponDiscountCents: 0, taxCents: tax, totalCents: total,
    payments: [
      { method: 'MOBILE_MONEY', amountCents: p1, changeCents: 0 },
      { method: 'CASH', amountCents: total - p1 + change, changeCents: change },
    ],
    isOnlineOrder: fee > 0, branchId: null, accounts,
  });
  if (ls !== null && !balanced(ls)) {
    fuzzOk = false;
    console.log('    unbalanced:', JSON.stringify(ls));
    break;
  }
}
check('2,000 random sales all balance', fuzzOk);

console.log('\nexpenses, till, reversals');
const exp = buildFinanceTxnLines({ type: 'EXPENSE', amountCents: 12000, isPaid: true, categoryAccount: '6200', moneyAccount: '1110', payables: '2000', receivables: '1200' });
check('paid expense: Dr expense, Cr MoMo wallet', balanced(exp) && on(exp, '6200').d === 12000 && on(exp, '1110').c === 12000);
const unpaid = buildFinanceTxnLines({ type: 'EXPENSE', amountCents: 12000, isPaid: false, categoryAccount: '6200', moneyAccount: '1110', payables: '2000', receivables: '1200' });
check('unpaid expense sits in payables', on(unpaid, '2000').c === 12000 && on(unpaid, '1110').c === 0);
const inc = buildFinanceTxnLines({ type: 'INCOME', amountCents: 5000, isPaid: true, categoryAccount: '4030', moneyAccount: '1000', payables: '2000', receivables: '1200' });
check('income: Dr cash, Cr income', balanced(inc) && on(inc, '1000').d === 5000 && on(inc, '4030').c === 5000);
check('zero expense posts nothing', buildFinanceTxnLines({ type: 'EXPENSE', amountCents: 0, isPaid: true, categoryAccount: 'x', moneyAccount: 'y', payables: 'p', receivables: 'r' }) === null);

// T2: close a till with a GHS 10 shortage.
const short = buildTillDifferenceLines(-1000, '1000', '6800', 'main');
check('GHS 10 short: Dr over/short, Cr cash', balanced(short) && on(short, '6800').d === 1000 && on(short, '1000').c === 1000);
const over = buildTillDifferenceLines(250, '1000', '6800', 'main');
check('over: Dr cash, Cr over/short', on(over, '1000').d === 250 && on(over, '6800').c === 250);
check('exact count posts nothing', buildTillDifferenceLines(0, '1000', '6800', null) === null);
check(
  'expected till cash counts split-tender cash net of change',
  expectedTillCash(20000, [{ amountCents: 5000, changeCents: 225 }, { amountCents: 1000, changeCents: 0 }]) === 25775,
);

const rev = reverseLines(split!);
check('reversal balances', balanced(rev));
check('reversal nets every account to zero', mergeLines([...split!, ...rev]).every((l) => {
  const o = on([...split!, ...rev], l.accountCode);
  return o.d === o.c;
}));


console.log('\ntax split');
// GHS 100 taxable: VAT 15% + NHIL 2.5% + GETFund 2.5% (illustrative rates).
const taxed = buildSaleLines({
  subtotalCents: 10000, discountCents: 0, couponDiscountCents: 0, taxCents: 2000, totalCents: 12000,
  payments: [{ method: 'CASH', amountCents: 12000, changeCents: 0 }],
  taxSplit: [
    { accountCode: '2100', amountCents: 1500 },
    { accountCode: '2110', amountCents: 250 },
    { accountCode: '2120', amountCents: 250 },
  ],
  isOnlineOrder: false, branchId: null, accounts,
});
check('each levy to its own liability account', balanced(taxed) && on(taxed, '2110').c === 250 && on(taxed, '2120').c === 250 && on(taxed, '2100').c === 1500);
const partSplit = buildSaleLines({
  subtotalCents: 10000, discountCents: 0, couponDiscountCents: 0, taxCents: 2000, totalCents: 12000,
  payments: [{ method: 'CASH', amountCents: 12000, changeCents: 0 }],
  taxSplit: [{ accountCode: '2110', amountCents: 250 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('tax the split does not explain stays on output VAT', balanced(partSplit) && on(partSplit, '2100').c === 1750);
const overSplit = buildSaleLines({
  subtotalCents: 10000, discountCents: 0, couponDiscountCents: 0, taxCents: 1000, totalCents: 11000,
  payments: [{ method: 'CASH', amountCents: 11000, changeCents: 0 }],
  taxSplit: [{ accountCode: '2110', amountCents: 5000 }],
  isOnlineOrder: false, branchId: null, accounts,
});
check('a split larger than the tax is capped at the tax', balanced(overSplit) && on(overSplit, '2110').c === 1000);

console.log('\nsupplier bills');
const billAcc = { payables: '2000', vatInput: '1410', rounding: '6990' };
const bill = buildBillLines({
  lines: [{ accountCode: '5000', amountCents: 50000 }, { accountCode: '5020', amountCents: 10000 }],
  taxCents: 9000, vatRegistered: true, totalCents: 69000, accounts: billAcc,
});
check('VAT-registered bill: lines + input VAT, Cr payables', balanced(bill) && on(bill, '1410').d === 9000 && on(bill, '2000').c === 69000);
const billNoVat = buildBillLines({
  lines: [{ accountCode: '5000', amountCents: 50000 }, { accountCode: '5020', amountCents: 10000 }],
  taxCents: 9000, vatRegistered: false, totalCents: 69000, accounts: billAcc,
});
check('not VAT-registered: tax is cost, on the largest line', balanced(billNoVat) && on(billNoVat, '5000').d === 59000 && on(billNoVat, '1410').d === 0);
const frac = buildBillLines({
  lines: [{ accountCode: '5000', amountCents: 499.5 }, { accountCode: '5000', amountCents: 333.25 }],
  taxCents: 0, vatRegistered: false, totalCents: 832.75, accounts: billAcc,
});
check('fractional pesewas are rounded, and the payable still balances', balanced(frac) && on(frac, '2000').c === 833);
const pay = buildBillPaymentLines(25000, '2000', '1110');
check('supplier payment: Dr payables, Cr MoMo wallet', balanced(pay) && on(pay, '2000').d === 25000 && on(pay, '1110').c === 25000);
check('a zero bill posts nothing', buildBillLines({ lines: [], taxCents: 0, vatRegistered: false, totalCents: 0, accounts: billAcc }) === null);

console.log('\nstock at weighted average cost');
let st = { qty: 0, valueCents: 0 };
st = receiveStock(st, 10, 1000).next; // 10 @ 10.00
st = receiveStock(st, 10, 1300).next; // 10 @ 13.00 → avg 11.50
check('average after two receipts', averageUnitCost(st, 0) === 1150);
const out1 = issueStock(st, 4, 0);
check('issue at average cost', out1.valueCents === 4600);
st = out1.next;
const outAll = issueStock(st, 16, 0);
check('taking the last units takes the exact remaining value', outAll.valueCents === 23000 - 4600 && outAll.next.valueCents === 0);
check('nothing on hand: falls back to the given unit cost', issueStock({ qty: 0, valueCents: 0 }, 3, 700).valueCents === 2100);
check('pairLines balances', balanced(pairLines('5030', '1300', 999)) && pairLines('a', 'b', 0) === null);
const withCogs = buildSaleLines({
  subtotalCents: 3000, discountCents: 0, couponDiscountCents: 0, taxCents: 0, totalCents: 3000,
  payments: [{ method: 'CASH', amountCents: 3000, changeCents: 0 }],
  costOfSales: [{ costAccount: '5000', amountCents: 1200 }, { costAccount: '5010', amountCents: 300 }],
  inventoryAccount: '1300',
  isOnlineOrder: false, branchId: null, accounts,
});
check('sale journal carries cost of sales as a balanced pair', balanced(withCogs) && on(withCogs, '5000').d === 1200 && on(withCogs, '1300').c === 1500 && on(withCogs, '6990').d === 0);
check('the void of it reverses stock too', on(reverseLines(withCogs!), '1300').d === 1500);

console.log('\nbalances, dates, misc');
check('asset normal debit', normalBalance('ASSET', false, 500, 200) === 300);
check('revenue normal credit', normalBalance('REVENUE', false, 100, 900) === 800);
check('contra revenue (discounts) normal debit', normalBalance('REVENUE', true, 900, 100) === 800);
check('periodOf', periodOf('2026-11-03') === '2026-11');
check('addDays across a month end', addDays('2026-10-31', 1) === '2026-11-01');
check('back 31 days', addDays('2026-11-03', -31) === '2026-10-03');
check('invalid date rejected', !isValidDate('2026-02-30') && isValidDate('2028-02-29'));
check('periodsBetween over a year end', periodsBetween('2026-11', '2027-02').join(',') === '2026-11,2026-12,2027-01,2027-02');
check('fingerprint ignores key order', fingerprintOf({ a: 1, b: [1, { y: 2, x: 1 }] }) === fingerprintOf({ b: [1, { x: 1, y: 2 }], a: 1 }));
check('formatCents', formatCents(123456789) === '1,234,567.89' && formatCents(-5) === '-0.05');

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
