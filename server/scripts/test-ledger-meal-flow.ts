#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES IN THE BOOKS (CR-1).
 * Drives the real serving, payment, refund and company paths, runs the real
 * ledger sweep, and checks the books against the programme's own records.
 *
 * Pins:
 *   - nothing posts until a Finance Manager switches it on
 *   - switching on brings every child's position in against opening equity
 *   - after each event: deposits = money held, receivables = money owed (by
 *     children and by the company), refunds payable = refunds waiting
 *   - paying off a meal owed is not income a second time
 *   - a sibling transfer posts nothing
 *   - a reversed payment, a withdrawn statement and a reversed company payment
 *     are reversed in the books
 *   - a second sweep posts nothing
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-ledger-meal-flow.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { ledgerAutoPostService } from '../src/services/accounting/ledger-autopost.service.js';
import { ledgerMealService as lm } from '../src/services/accounting/ledger-meal.service.js';
import { ledgerService } from '../src/services/accounting/ledger.service.js';
import { mealCompanyService as co } from '../src/services/meal-company.service.js';
import { mealPaymentsService as pay } from '../src/services/meal-payments.service.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc } from '../src/services/meal-serving.service.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('Refusing to run: this test writes data and is emulator-only.');
  process.exit(1);
}

const T = 'test-ledger-meal';
const F1 = 'test-ledger-meal-f-acc';
const F2 = 'test-ledger-meal-f-mp';
const ACTOR = { id: 'u1', name: 'Akosua' };
const BOSS = { id: 'u2', name: 'Mr Boateng' };
const day = (n: number) => new Date(Date.now() + n * 86_400_000).toISOString().slice(0, 10);
const TODAY = day(0);
const YESTERDAY = day(-1);
const ALL_DAYS = [1, 2, 3, 4, 5, 6, 7];

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const inT = <X>(fn: () => Promise<X>) => tenantStorage.run({ tenantId: T, tenantSlug: '' }, fn);
const tenant = () => appDb().collection('tenants').doc(T);

/** An account's balance, debit-positive, over every period. */
async function books() {
  const snap = await tenant().collection('ledger_balances').get();
  const by = new Map<string, number>();
  let debits = 0;
  let credits = 0;
  for (const d of snap.docs) {
    const b = d.data() as any;
    by.set(b.accountCode, (by.get(b.accountCode) ?? 0) + Number(b.debitCents ?? 0) - Number(b.creditCents ?? 0));
    debits += Number(b.debitCents ?? 0);
    credits += Number(b.creditCents ?? 0);
  }
  return { of: (code: string) => by.get(code) ?? 0, balanced: debits === credits };
}
/** The programme's own records, to hold the books against. */
async function positions() {
  const snap = await tenant().collection('mp_balances').get();
  const t = { held: 0, owed: 0, refunds: 0 };
  for (const d of snap.docs) {
    const b = d.data() as any;
    t.held += Number(b.advanceCents ?? 0);
    t.owed += Number(b.arrearsCents ?? 0);
    t.refunds += Number(b.refundHeldCents ?? 0);
  }
  return t;
}
const sweep = () => inT(() => ledgerAutoPostService.syncTenant()) as Promise<any>;
const journals = async () => (await tenant().collection('ledger_journals').get()).size;

async function run() {
  const db = appDb();
  for (const [id, key] of [[F1, 'finance_accounting'], [F2, 'meal_programmes']]) {
    await db.collection('platform_features').doc(id).set({ key, name: key, group: 'FINANCE', isDefault: false, sortOrder: 70, createdAt: FieldValue.serverTimestamp() });
    await db.collection('tenant_features').doc(`${T}__${id}`).set({ tenantId: T, platformFeatureId: id, enabled: true, enabledBy: 'TEST' });
  }
  await tenant().set({ name: T, slug: T, status: 'ACTIVE' });
  await inT(() => ledgerService.setup({ startDate: day(-20) }, BOSS));

  // A school, with money and a meal already on record before the switch.
  const school = await inT(() => reg.saveInstitution(null, { name: 'Bright Future School', type: 'SCHOOL' }));
  let sp = await inT(() => reg.createProgramme(school.id, { name: 'Term 1', startDate: day(-5), weekdays: ALL_DAYS, slots: [{ name: 'Lunch', priceCents: 2500 }] }));
  await inT(() => reg.commitImport(sp.id, {
    rows: [
      { row: 2, name: 'Ama Owusu', group: 'Class 4', guardianPhone: '0241234567' },
      { row: 3, name: 'Kojo Owusu', group: 'Class 2', guardianPhone: '0241234567' },
      { row: 4, name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' },
    ],
  }, ACTOR));
  sp = await inT(() => reg.activate(sp.id, BOSS));
  const lunch = sp.slots[0].id;
  const kids = (await inT(() => reg.listMembers(sp.id))).items;
  const kid = (n: string) => kids.find((m) => m.name.startsWith(n))!.id;
  const serve = (n: string, date = TODAY) => inT(() => svc.serve({ programmeId: sp.id, memberId: kid(n), date, slotId: lunch }, ACTOR));
  const receive = (amountCents: number, reference: string, allocations: Array<{ memberId: string; amountCents: number }>, method: any = 'MOBILE_MONEY') =>
    inT(() => pay.verify({ amountCents, method, reference, paidOn: TODAY, allocations }, ACTOR));

  await inT(() => svc.setOpeningBalance(kid('Ama'), { advanceCents: 10000, arrearsCents: 0, reason: 'Paid before go-live' }, BOSS));
  await serve('Efua', YESTERDAY); // owes 2,500 before the switch

  console.log('\nBefore it is switched on');
  await sweep();
  check('nothing reaches the books', (await journals()) === 0);
  check('status says so', (await inT(() => lm.status())).enabled === false);

  console.log('\nSwitching on');
  const on = await inT(() => lm.enable(BOSS));
  let b = await books();
  check('positions are brought in', on.opening.advanceCents === 10000 && on.opening.arrearsCents === 2500);
  check('deposits hold the money paid ahead', b.of('2320') === -10000);
  check('receivables hold the money owed', b.of('1200') === 2500);
  check('against opening equity, not income', b.of('3900') === 7500 && b.of('4050') === 0);
  check('twice is refused', await inT(() => lm.enable(BOSS)).then(() => false, (e) => e.statusCode === 409));
  await sweep();
  check('what happened before the switch is not posted again', (await journals()) === 1);

  console.log('\nMeals and payments');
  await serve('Ama'); // from money paid ahead
  await serve('Kojo'); // on credit
  await sweep();
  b = await books();
  let p = await positions();
  check('two meals earned', b.of('4050') === -5000, String(b.of('4050')));
  check('deposits match money held', b.of('2320') === -p.held && p.held === 7500);
  check('receivables match money owed', b.of('1200') === p.owed && p.owed === 5000);
  // One payment for the household: clears Kojo's meal and tops both up.
  const r1 = await receive(10000, 'MM 5551 01', [{ memberId: kid('Ama'), amountCents: 4000 }, { memberId: kid('Kojo'), amountCents: 6000 }]);
  await sweep();
  b = await books();
  p = await positions();
  check('the money lands in the MoMo wallet', b.of('1110') === 10000);
  check('paying off a meal owed is not income again', b.of('4050') === -5000);
  check('deposits and receivables still match', b.of('2320') === -p.held && b.of('1200') === p.owed, `${b.of('2320')} ${p.held} ${b.of('1200')} ${p.owed}`);

  console.log('\nTransfers and refunds');
  const before = await journals();
  const tr = await inT(() => pay.requestTransfer({ fromMemberId: kid('Ama'), toMemberId: kid('Kojo'), amountCents: 2000, reason: 'Even them out' }, ACTOR));
  await inT(() => pay.decideTransfer(tr.id, true, BOSS));
  await sweep();
  check('a sibling transfer posts nothing', (await journals()) === before);
  b = await books();
  p = await positions();
  check('and the books still match', b.of('2320') === -p.held);
  const rf = await inT(() => pay.requestRefund({ memberId: kid('Ama'), amountCents: 3000, reason: 'Leaving the school' }, ACTOR));
  await inT(() => pay.decideRefund(rf.id, true, BOSS));
  await sweep();
  b = await books();
  p = await positions();
  check('an approved refund moves to refunds payable', b.of('2330') === -3000 && p.refunds === 3000 && b.of('2320') === -p.held);
  check('no money has left yet', b.of('1110') === 10000);
  await inT(() => pay.disburseRefund(rf.id, { paidOn: TODAY, method: 'MOBILE_MONEY', reference: 'MM OUT 77' }, ACTOR));
  await sweep();
  b = await books();
  check('paid out: the wallet goes down and refunds payable clears', b.of('1110') === 7000 && b.of('2330') === 0);

  console.log('\nCorrections');
  const sv = await serve('Efua');
  await sweep();
  await inT(() => svc.reverse(sv.serving.id, 'Served by mistake', BOSS));
  await sweep();
  b = await books();
  p = await positions();
  check('a reversed meal comes out of income', b.of('4050') === -5000, String(b.of('4050')));
  check('and out of what is owed', b.of('1200') === p.owed);
  await inT(() => pay.reverseReceipt(r1.id, 'Bounced', BOSS));
  await sweep();
  b = await books();
  p = await positions();
  check('a bounced payment leaves the wallet', b.of('1110') === -3000, String(b.of('1110')));
  check('what was eaten on it is owed again', b.of('1200') === p.owed && b.of('2320') === -p.held, `${b.of('1200')} ${p.owed} ${b.of('2320')} ${p.held}`);

  console.log('\nA company');
  const inst = await inT(() => reg.saveInstitution(null, { name: 'Volta Logistics', type: 'COMPANY' }));
  let cp = await inT(() => reg.createProgramme(inst.id, {
    name: 'Staff lunch', startDate: day(-5), weekdays: ALL_DAYS, cutoffTime: '00:01',
    slots: [{ name: 'Lunch', priceCents: 3000 }], dishes: [{ name: 'Jollof' }], chargeTrigger: 'GUARANTEED_MINIMUM', guaranteedMinimum: 3,
  }));
  await inT(() => reg.commitImport(cp.id, { rows: [{ row: 2, name: 'Kofi Asante', group: 'Ops' }, { row: 3, name: 'Abena Darko', group: 'Ops' }] }, ACTOR));
  cp = await inT(() => reg.activate(cp.id, BOSS));
  const staff = (await inT(() => reg.listMembers(cp.id))).items;
  const childOwed = (await positions()).owed;
  for (const m of staff) await inT(() => svc.serve({ programmeId: cp.id, memberId: m.id, date: YESTERDAY, slotId: cp.slots[0].id }, ACTOR));
  await sweep();
  b = await books();
  const incomeBefore = -5000;
  check('a company meal is income when handed over, owed by the company', b.of('4050') === incomeBefore - 6000 && b.of('1200') === childOwed + 6000);
  const st = await inT(() => co.issueStatement(cp.id, { from: YESTERDAY, to: YESTERDAY }, ACTOR));
  await sweep();
  b = await books();
  check('the statement adds only the minimum shortfall', st.totalCents === 9000 && b.of('4050') === incomeBefore - 9000, String(b.of('4050')));
  check('the company now owes the whole statement', b.of('1200') === childOwed + 9000);
  await inT(() => co.addCredit(st.id, { amountCents: 1000, reason: 'Agreed discount' }, BOSS));
  let acc = await inT(() => co.recordPayment(cp.id, { amountCents: 5000, method: 'BANK_TRANSFER', reference: 'TRF 4400', receivedDate: TODAY }, ACTOR));
  await sweep();
  b = await books();
  check('a credit note takes income back', b.of('4050') === incomeBefore - 8000);
  check('the payment lands in the bank', b.of('1020') === 5000);
  check('the books agree with the company account', b.of('1200') === childOwed + acc.outstandingCents && acc.outstandingCents === 3000);
  acc = await inT(() => co.reversePayment(acc.payments[0].id, 'Bounced', BOSS));
  await sweep();
  b = await books();
  check('a reversed company payment leaves the bank', b.of('1020') === 0 && b.of('1200') === childOwed + acc.outstandingCents);
  await inT(() => co.voidStatement(st.id, 'Wrong period', BOSS));
  await sweep();
  b = await books();
  check('a withdrawn statement takes its extras and its credit note back out', b.of('4050') === incomeBefore - 6000, String(b.of('4050')));
  check('leaving the company owing for the meals it ate', b.of('1200') === childOwed + 6000);

  console.log('\nThe books as a whole');
  check('debits equal credits', (await books()).balanced);
  const n = await journals();
  const again = await sweep();
  check('a second sweep posts nothing', (await journals()) === n);
  check('and reports no failures', (await tenant().collection('ledger_exceptions').get()).size === 0 && again.status === 'ok');
  const one = (await tenant().collection('ledger_journals').where('source', '==', 'MEAL_PROGRAMME').limit(1).get()).docs[0].data() as any;
  check('every entry is marked as a meal programme entry', one.sourceType.startsWith('meal_') && one.createdByName.length > 0);

  await db.recursiveDelete(tenant());
  for (const id of [F1, F2]) {
    await db.collection('platform_features').doc(id).delete().catch(() => {});
    await db.collection('tenant_features').doc(`${T}__${id}`).delete().catch(() => {});
  }
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

run().catch((e) => { console.error(e); process.exit(1); });
