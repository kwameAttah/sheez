#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES, step 6 (the company flow).
 *
 * Pins:
 *   - a company programme starts counted by order and billed to the company
 *   - one private link per employee; it shows only that employee; a rotated or
 *     unknown link is 404; a store with the module off takes no orders
 *   - an order can be changed until the cut-off, then the link is refused and
 *     staff need a reason
 *   - the kitchen ticket lists totals per dish
 *   - collection is the ordinary serving list and moves no personal balance
 *   - each charge rule bills what it says; a statement freezes it
 *   - the same day cannot be billed twice; a voided statement frees its days
 *   - payments (one reference once), credit notes, disputes and aged amounts
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-company-flow.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { KitchenStatus } from '../src/constants/enums.js';
import { mealCompanyService as co } from '../src/services/meal-company.service.js';
import { mealDashboardService as dash } from '../src/services/meal-dashboard.service.js';
import { clearMealKitchenCache, mealKitchenService as kitchen } from '../src/services/meal-kitchen.service.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc } from '../src/services/meal-serving.service.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('Refusing to run: this test writes data and is emulator-only.');
  process.exit(1);
}

const ON = 'test-meal-company-on';
const OFF = 'test-meal-company-off';
const FEATURE_ID = 'test-meal-company-feature';
const ACTOR = { id: 'u1', name: 'Akosua' };
const BOSS = { id: 'u2', name: 'Mr Boateng' };
const MON = '2027-01-11';
const TUE = '2027-01-12';
const WED = '2027-01-13';
const at = (s: string) => Date.parse(s);

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const inT = <X>(t: string, fn: () => Promise<X>) => tenantStorage.run({ tenantId: t, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>) {
  try { await fn(); return { status: 0, code: undefined as string | undefined }; }
  catch (e: any) { return { status: (e.statusCode ?? -1) as number, code: e.code as string | undefined }; }
}

async function setUp(t: string) {
  const inst = await inT(t, () => reg.saveInstitution(null, { name: 'Volta Logistics', type: 'COMPANY' }));
  const p = await inT(t, () => reg.createProgramme(inst.id, {
    name: 'Staff lunch',
    startDate: MON,
    cutoffTime: '09:30',
    slots: [{ name: 'Lunch', priceCents: 3000 }],
    dishes: [{ name: 'Jollof and chicken' }, { name: 'Waakye' }, { name: 'Banku and tilapia' }],
  }));
  await inT(t, () => reg.commitImport(p.id, {
    rows: [
      { row: 2, name: 'Kofi Asante', group: 'Ops', externalId: 'E01' },
      { row: 3, name: 'Abena Darko', group: 'Ops', externalId: 'E02' },
      { row: 4, name: 'Yaa Frimpong', group: 'Finance', externalId: 'E03' },
      { row: 5, name: 'Kwame Osei', group: 'Finance', externalId: 'E04' },
    ],
  }, ACTOR));
  return inT(t, () => reg.activate(p.id, BOSS));
}

async function run() {
  const db = appDb();
  await db.collection('platform_features').doc(FEATURE_ID).set({
    key: 'meal_programmes', name: 'Meal programmes', description: 'test', group: 'OPERATIONS', isDefault: false, sortOrder: 77,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).set({
    tenantId: ON, platformFeatureId: FEATURE_ID, enabled: true, enabledBy: 'TEST', updatedAt: FieldValue.serverTimestamp(),
  });

  const p = await setUp(ON);
  const lunch = p.slots[0].id;
  const dish = (n: string) => p.dishes.find((d) => d.name.startsWith(n))!.id;

  console.log('\nA company programme');
  check('is counted by order and billed to the company', p.countBasis === 'ORDER' && p.payer === 'INSTITUTION' && p.chargeTrigger === 'COLLECTED');
  check('holds its menu', p.dishes.length === 3 && p.dishes.every((d) => d.active));
  const renamed = await inT(ON, () => reg.updateProgramme(p.id, { dishes: [{ id: dish('Jollof'), name: 'Jollof and chicken' }, { name: 'Waakye' }] }));
  check('a dish taken off the menu is kept, switched off', renamed.dishes.length === 3 && renamed.dishes.find((d) => d.name.startsWith('Banku'))!.active === false);
  check('a kept dish keeps its id', renamed.dishes.find((d) => d.name === 'Waakye')!.id === dish('Waakye'));
  await inT(ON, () => reg.updateProgramme(p.id, { dishes: p.dishes.map((d) => ({ id: d.id, name: d.name })) }));

  console.log('\nOrdering links');
  const linkList = await inT(ON, () => co.orderLinks(p.id));
  const tok = (name: string) => linkList.find((l) => l.name === name)!.url.split('/').pop()!;
  check('one link per employee', linkList.length === 4 && new Set(linkList.map((l) => l.url)).size === 4);
  check('asking again hands out the same links', (await inT(ON, () => co.orderLinks(p.id))).every((l, i) => l.url === linkList[i].url));
  const early = at('2027-01-11T07:00:00Z');
  const page = await co.openLink(tok('Kofi Asante'), { nowMs: early });
  check('the link shows the employee their own name and the menu', page.name === 'Kofi Asante' && page.days[0].date === MON && page.days[0].dishes.length === 3);
  check('and nobody else', !JSON.stringify(page).includes('Abena'));
  check('it carries no price', !/priceCents|3000/.test(JSON.stringify(page)));
  check('an unknown link is 404', (await refused(() => co.openLink('nope-nope-nope'))).status === 404);

  console.log('\nOrdering');
  const choose = (name: string, date: string, d: string | null, nowMs = early) =>
    co.chooseByLink(tok(name), { date, slotId: lunch, dishId: d }, { nowMs });
  await choose('Kofi Asante', MON, dish('Jollof'));
  await choose('Abena Darko', MON, dish('Jollof'));
  await choose('Yaa Frimpong', MON, dish('Waakye'));
  check('a choice is kept', (await co.openLink(tok('Kofi Asante'), { nowMs: early })).days[0].slots[0].dishName === 'Jollof and chicken');
  await choose('Kofi Asante', MON, dish('Banku'));
  check('it can be changed before the cut-off', (await co.openLink(tok('Kofi Asante'), { nowMs: early })).days[0].slots[0].dishName === 'Banku and tilapia');
  await choose('Kofi Asante', MON, dish('Jollof'));
  check('a dish not on the menu is refused', (await refused(() => choose('Kofi Asante', MON, 'not-a-dish'))).code === 'NOT_ON_MENU');
  check('a day with no meals is refused', (await refused(() => choose('Kofi Asante', '2027-01-16', dish('Jollof')))).code === 'NOT_A_SERVING_DAY');
  const late = at('2027-01-11T09:31:00Z');
  check('after the cut-off the link is refused', (await refused(() => choose('Kwame Osei', MON, dish('Waakye'), late))).code === 'ORDERING_CLOSED');
  check('and it says the day has closed', (await co.openLink(tok('Kwame Osei'), { nowMs: late })).days[0].closed === true);
  check('staff need a reason after the cut-off',
    (await refused(() => inT(ON, () => co.setOrder(p.id, { memberId: linkList.find((l) => l.name === 'Kwame Osei')!.memberId, date: MON, slotId: lunch, dishId: dish('Waakye') }, ACTOR, { nowMs: late })))).code === 'REASON_REQUIRED');
  await choose('Abena Darko', TUE, dish('Waakye'));
  await inT(ON, () => co.setDayMenu(p.id, WED, [dish('Waakye')]));
  const wedPage = (await co.openLink(tok('Kofi Asante'), { nowMs: early })).days.find((d) => d.date === WED)!;
  check('a day can have its own shorter menu', wedPage.dishes.length === 1 && wedPage.dishes[0].name === 'Waakye');

  console.log('\nThe kitchen and the day sheet');
  const sheet = await inT(ON, () => co.dayOrders(p.id, MON, { nowMs: late }));
  check('totals per dish', JSON.stringify(sheet.slots[0].totals) === JSON.stringify([{ dishName: 'Jollof and chicken', count: 2 }, { dishName: 'Waakye', count: 1 }]), JSON.stringify(sheet.slots[0].totals));
  check('who has not ordered is counted', sheet.slots[0].ordered === 3 && sheet.slots[0].notOrdered === 1);
  clearMealKitchenCache();
  const ticket = (await inT(ON, () => kitchen.todaysTickets([KitchenStatus.NEW], { today: MON })))[0];
  check('the kitchen ticket lists each dish', ticket.items.length === 2 && ticket.items[0].productName === 'Jollof and chicken' && ticket.items[0].quantity === 2);

  console.log('\nCollection');
  const member = (n: string) => linkList.find((l) => l.name === n)!.memberId;
  const serve = (n: string, date = MON) => inT(ON, () => svc.serve({ programmeId: p.id, memberId: member(n), date, slotId: lunch }, ACTOR, { today: WED }));
  const s1 = await serve('Kofi Asante');
  await serve('Abena Darko');
  await serve('Kwame Osei'); // walked in without an order
  check('a company meal touches no personal balance', s1.serving.billTo === 'INSTITUTION' && s1.balance.advanceCents === 0 && s1.balance.arrearsCents === 0);
  const register = await inT(ON, () => svc.register(p.id, MON, lunch));
  check('the serving list shows what each person ordered', register.rows.find((r: any) => r.name === 'Yaa Frimpong').orderedDish === 'Waakye');

  console.log('\nWhat the company is charged');
  const now = at('2027-01-14T12:00:00Z');
  let pre = await inT(ON, () => co.previewCharges(p.id, MON, TUE, { nowMs: now }));
  check('collected only: three meals', pre.mealCount === 3 && pre.totalCents === 9000);
  check('orders, meals collected and the bill are separate numbers', pre.ordered === 4 && pre.collected === 3);
  await inT(ON, () => reg.updateProgramme(p.id, { chargeTrigger: 'ORDERED_AT_CUTOFF' }));
  pre = await inT(ON, () => co.previewCharges(p.id, MON, TUE, { nowMs: now }));
  check('ordered at cut-off: plus the two uncollected orders', pre.mealCount === 5 && pre.totalCents === 15000, `${pre.mealCount}`);
  await inT(ON, () => reg.updateProgramme(p.id, { chargeTrigger: 'GUARANTEED_MINIMUM', guaranteedMinimum: 4 }));
  pre = await inT(ON, () => co.previewCharges(p.id, MON, TUE, { nowMs: now }));
  check('guaranteed minimum of 4 a day: eight meals', pre.mealCount === 8 && pre.totalCents === 24000, `${pre.mealCount}`);
  await inT(ON, () => reg.updateProgramme(p.id, { chargeTrigger: 'COLLECTED' }));
  const school = await inT(ON, () => reg.saveInstitution(null, { name: 'Bright Future School', type: 'SCHOOL' }));
  const sp = await inT(ON, () => reg.createProgramme(school.id, { name: 'Term 1', startDate: MON, slots: [{ name: 'Lunch', priceCents: 2500 }] }));
  check('a programme paid by guardians cannot be billed to the school', (await refused(() => inT(ON, () => co.previewCharges(sp.id, MON, TUE)))).code === 'NOT_COMPANY_BILLED');

  console.log('\nStatements');
  check('a period still running cannot be billed', (await refused(() => inT(ON, () => co.issueStatement(p.id, { from: MON, to: WED }, ACTOR, { nowMs: at('2027-01-13T12:00:00Z') })))).code === 'PERIOD_NOT_OVER');
  const st = await inT(ON, () => co.issueStatement(p.id, { from: MON, to: TUE }, ACTOR, { nowMs: now }));
  check('issued with a number, by employee and day', st.number === 'MS-0001' && st.totalCents === 9000 && st.lines.length === 3 && st.lines.every((l) => l.memberName && l.date === MON));
  check('the same days cannot be billed again', (await refused(() => inT(ON, () => co.issueStatement(p.id, { from: TUE, to: WED }, ACTOR, { nowMs: at('2027-01-20T12:00:00Z') })))).code === 'PERIOD_ALREADY_BILLED');
  check('an empty period is not a statement', (await refused(() => inT(ON, () => co.issueStatement(p.id, { from: WED, to: WED }, ACTOR, { nowMs: at('2027-01-20T12:00:00Z') })))).code === 'NOTHING_TO_BILL');
  // A meal recorded late for an already billed day does not change the statement.
  await serve('Yaa Frimpong');
  check('a statement is frozen once issued', (await inT(ON, () => co.getStatement(st.id))).totalCents === 9000);

  console.log('\nThe company account');
  let acc = await inT(ON, () => co.account(p.id, { today: '2027-01-14' }));
  check('billed and all of it owed', acc.billedCents === 9000 && acc.outstandingCents === 9000 && acc.aged.current === 9000);
  const pay = (amountCents: number, reference: string) =>
    inT(ON, () => co.recordPayment(p.id, { amountCents, method: 'BANK_TRANSFER', reference, receivedDate: new Date().toISOString().slice(0, 10) }, ACTOR));
  check('a payment needs its reference', (await refused(() => pay(5000, ''))).status === 400);
  acc = await pay(5000, 'TRF 88 12');
  check('a part payment leaves the rest owed', acc.receivedCents === 5000 && acc.outstandingCents === 4000 && acc.statements[0].paidCents === 5000);
  check('the same reference is refused, however it is typed', (await refused(() => pay(5000, 'trf-8812'))).code === 'DUPLICATE_REFERENCE');
  acc = await inT(ON, () => co.raiseDispute(st.id, { amountCents: 3000, note: 'Kwame was on leave that day' }, ACTOR));
  check('a dispute changes no amount', acc.disputes[0].status === 'OPEN' && acc.outstandingCents === 4000);
  acc = await inT(ON, () => co.addCredit(st.id, { amountCents: 3000, reason: 'Agreed: not on site', disputeId: acc.disputes[0].id }, BOSS));
  check('a credit note reduces what is owed and settles the dispute', acc.outstandingCents === 1000 && acc.creditedCents === 3000 && acc.disputes[0].status === 'CREDITED');
  check('a statement cannot be credited for more than it bills', (await refused(() => inT(ON, () => co.addCredit(st.id, { amountCents: 7000, reason: 'too much' }, BOSS)))).code === 'CREDIT_TOO_LARGE');
  acc = await pay(4000, 'TRF9001');
  check('paid in full, the extra is held on account', acc.outstandingCents === 0 && acc.onAccountCents === 3000);
  acc = await inT(ON, () => co.reversePayment(acc.payments.find((x) => x.reference === 'TRF9001')!.id, 'Bounced', BOSS));
  check('a reversed payment is owed again and frees its reference', acc.outstandingCents === 1000 && acc.payments.some((x) => x.status === 'REVERSED'));
  check('so the right entry can be made', (await pay(1000, 'TRF9001')).outstandingCents === 0);
  acc = await inT(ON, () => co.account(p.id, { today: '2027-04-30' }));
  check('nothing owed, nothing aged', acc.aged.over90 === 0 && acc.aged.current === 0);

  console.log('\nWithdrawing a statement');
  const voided = await inT(ON, () => co.voidStatement(st.id, 'Wrong period', BOSS));
  check('kept, marked withdrawn', voided.status === 'VOID' && voided.voidReason === 'Wrong period');
  const again = await inT(ON, () => co.issueStatement(p.id, { from: MON, to: WED }, ACTOR, { nowMs: at('2027-01-20T12:00:00Z') }));
  check('its days can be billed again, with the late meal', again.number === 'MS-0002' && again.totalCents === 12000);

  console.log('\nThe dashboard');
  const d = await inT(ON, () => dash.get({ date: MON, from: MON, to: '2027-01-31' }));
  const row = d.programmes.find((x) => x.id === p.id)!;
  check('a draft programme is not on it', d.programmes.every((x) => x.id !== sp.id));
  check('the day: who was eligible and who was served', row.today.slots[0].eligible === 4 && row.today.slots[0].served === 4);
  check('orders, meals and money are separate numbers',
    d.companies.orderedMeals === 4 && d.companies.collectedMeals === 4 && d.companies.earnedCents === 12000 && d.companies.billedCents === 12000,
    JSON.stringify(d.companies));
  // 12,000 billed afresh less 6,000 received. The credit note went with the withdrawn statement.
  check('what the company still owes', d.companies.outstandingCents === 6000, String(d.companies.outstandingCents));
  check('a company programme holds no personal money', row.heldCents === 0 && row.owedCents === 0 && row.billedTo === 'COMPANY');
  check('what is waiting on a person is counted', d.controls.disputesOpen === 0 && d.controls.slipsWaiting === 0);
  check('a period the wrong way round is refused', (await refused(() => inT(ON, () => dash.get({ from: WED, to: MON })))).status === 400);

  console.log('\nLinks that stop working');
  const rotated = await inT(ON, () => co.rotateLink(member('Kofi Asante')));
  check('a rotated link is dead', (await refused(() => co.openLink(tok('Kofi Asante'), { nowMs: early }))).status === 404);
  check('the new one works', (await co.openLink(rotated.url.split('/').pop()!, { nowMs: early })).name === 'Kofi Asante');
  await inT(ON, () => reg.setMemberStatus(member('Abena Darko'), 'INACTIVE', 'Left the company', ACTOR));
  check('someone who has left cannot order', (await refused(() => co.openLink(tok('Abena Darko'), { nowMs: early }))).status === 404);
  const offP = await setUp(OFF);
  const offTok = (await inT(OFF, () => co.orderLinks(offP.id)))[0].url.split('/').pop()!;
  check('a store with the module off takes no orders', (await refused(() => co.openLink(offTok, { nowMs: early }))).status === 404);

  for (const t of [ON, OFF]) await db.recursiveDelete(db.collection('tenants').doc(t));
  const lk = await db.collection('mp_order_links').where('tenantId', 'in', [ON, OFF]).get();
  await Promise.all(lk.docs.map((d) => d.ref.delete()));
  await db.collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).delete().catch(() => {});

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

run().catch((e) => { console.error(e); process.exit(1); });
