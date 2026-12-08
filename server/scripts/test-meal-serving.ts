#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES, step 3 (serving and
 * balances). Figures follow the finance review's tests (a GHS 25 lunch).
 *
 * Pins:
 *   - a meal is refused before the programme is live, on a future day, on a
 *     non-serving day, and for someone who has left
 *   - one serving per child, day and slot: a second tap returns the first and
 *     charges nothing (UAT-03); snack and lunch are separate (UAT-04)
 *   - advance first, then owed; advance never negative (UAT-05, 06, 07)
 *   - a child not served is charged nothing (UAT-11)
 *   - a reversal restores the money, keeps the original, and frees the slot
 *   - reversing an already-paid-off meal restores advance, not negative owed
 *   - an offline batch replayed twice has one effect, and a refusal in it is
 *     reported without blocking the rest (UAT-18)
 *   - the register's four states and the dormant list
 *   - the sum of balances always equals the sum of movements
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-serving.ts'
 */
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc } from '../src/services/meal-serving.service.js';

const T = 'test-meal-serving';
const ACTOR = { id: 'u1', name: 'Akosua' };
const MANAGER = { id: 'u2', name: 'Mr Boateng' };
// A Monday, and the Wednesday after: fixed so the test is the same every day.
const MON = '2027-01-11';
const TUE = '2027-01-12';
const WED = '2027-01-13';
const SAT = '2027-01-16';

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
const inT = <X>(fn: () => Promise<X>) => tenantStorage.run({ tenantId: T, tenantSlug: '' }, fn);
async function refused(fn: () => Promise<unknown>) {
  try {
    await fn();
    return { status: 0, code: undefined as string | undefined, message: '' };
  } catch (e: any) {
    return { status: (e.statusCode ?? -1) as number, code: e.code as string | undefined, message: String(e.message) };
  }
}
const bal = async (memberId: string) => (await inT(() => svc.statement(memberId))).balance;

async function run() {
  const school = await inT(() => reg.saveInstitution(null, { name: 'Bright Future School', type: 'SCHOOL' }));
  let p = await inT(() => reg.createProgramme(school.id, {
    name: 'Term 1',
    startDate: MON,
    slots: [{ name: 'Lunch', priceCents: 2500 }, { name: 'Snack', priceCents: 800 }],
  }));
  const lunch = p.slots[0].id;
  const snack = p.slots[1].id;
  await inT(() => reg.commitImport(p.id, {
    rows: [
      { row: 2, name: 'Ama Owusu', group: 'Class 4', guardianPhone: '0241234567' },
      { row: 3, name: 'Kojo Owusu', group: 'Class 2', guardianPhone: '0241234567' },
      { row: 4, name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' },
      { row: 5, name: 'Yaw Boateng', group: 'Class 1', guardianPhone: '0277000111' },
    ],
  }, ACTOR));
  const list = (await inT(() => reg.listMembers(p.id))).items;
  const id = (n: string) => list.find((m) => m.name === n)!.id;
  const ama = id('Ama Owusu');
  const kojo = id('Kojo Owusu');
  const efua = id('Efua Mensah');
  const yaw = id('Yaw Boateng');
  const serve = (memberId: string, date = MON, slotId = lunch, today = WED) =>
    inT(() => svc.serve({ programmeId: p.id, memberId, date, slotId }, ACTOR, { today }));

  console.log('\nWhen a meal may be recorded');
  check('not before the programme is live', (await refused(() => serve(ama))).code === 'NOT_LIVE');
  p = await inT(() => reg.activate(p.id, MANAGER));
  check('not for a future day', (await refused(() => serve(ama, WED, lunch, TUE))).status === 400);
  check('not on a day the programme does not serve', (await refused(() => serve(ama, SAT, lunch, '2027-01-18'))).code === 'NOT_A_SERVING_DAY');
  check('not for a slot that is not on the programme', (await refused(() => serve(ama, MON, 'nope'))).status === 400);
  check('not for someone on another programme', (await refused(() => serve('not-a-member'))).status === 404);

  console.log('\nOpening balances');
  await inT(() => svc.setOpeningBalance(ama, { advanceCents: 5000, arrearsCents: 0, reason: 'Paid before go-live, per sheet' }, MANAGER));
  await inT(() => svc.setOpeningBalance(efua, { advanceCents: 1000, arrearsCents: 0, reason: 'Paid before go-live, per sheet' }, MANAGER));
  check('recorded once, with a reason', (await bal(ama)).advanceCents === 5000);
  check('a second one is refused', (await refused(() => inT(() => svc.setOpeningBalance(ama, { advanceCents: 100, arrearsCents: 0, reason: 'again' }, MANAGER)))).code === 'OPENING_EXISTS');
  check('a reason is required', (await refused(() => inT(() => svc.setOpeningBalance(kojo, { advanceCents: 100, arrearsCents: 0, reason: '' }, MANAGER)))).status === 400);

  console.log('\nServing');
  const s1 = await serve(ama);
  check('UAT-05: GHS 50 advance, one lunch → GHS 25 left, nothing owed', s1.balance.advanceCents === 2500 && s1.balance.arrearsCents === 0 && !s1.serving.unpaidServed);
  check('the serving records who, what and the price of the day', s1.serving.servedBy === 'Akosua' && s1.serving.priceCents === 2500 && s1.serving.slotName === 'Lunch');
  const s2 = await serve(kojo);
  check('UAT-06: no money, served → owes GHS 25, flagged unpaid', s2.balance.arrearsCents === 2500 && s2.balance.advanceCents === 0 && s2.serving.unpaidServed);
  const s3 = await serve(efua);
  check('UAT-07: GHS 10 advance → advance zero, owes GHS 15', s3.balance.advanceCents === 0 && s3.balance.arrearsCents === 1500 && s3.serving.appliedAdvanceCents === 1000);

  console.log('\nNo double serving (UAT-03, UAT-04)');
  const again = await serve(ama);
  check('a second tap returns the first serving', again.duplicate === true && again.serving.id === s1.serving.id);
  check('…and charges nothing', (await bal(ama)).advanceCents === 2500);
  const both = await Promise.all([serve(yaw), serve(yaw), serve(yaw)]);
  check('three taps at once make one serving', both.filter((r) => !r.duplicate).length === 1 && (await bal(yaw)).arrearsCents === 2500);
  const sn = await serve(ama, MON, snack);
  check('snack and lunch on one day are separate, each at its price', !sn.duplicate && sn.serving.priceCents === 800 && sn.balance.advanceCents === 1700);
  const tue = await serve(ama, TUE);
  check('the next day is a new meal', !tue.duplicate && tue.balance.advanceCents === 0 && tue.balance.arrearsCents === 800);

  console.log('\nThe register (MP-016)');
  const day = await inT(() => svc.register(p.id, MON, lunch));
  check('everyone active is listed, by class', day.rows.length === 4 && day.rows[0].group === 'Class 1');
  check('all four were served on Monday', day.totals.served === 4);
  check('paid and ate: 1; unpaid and ate: 3', day.totals.paidAndAte === 1 && day.totals.unpaidAndAte === 3);
  const wed = await inT(() => svc.register(p.id, WED, lunch));
  check('UAT-11: nobody served on Wednesday is charged anything', wed.totals.served === 0 && (await bal(kojo)).arrearsCents === 2500);
  check('with no advance left, all four are "no payment, no meal"', wed.totals.noPaymentNoMeal === 4 && wed.totals.paidAndAbsent === 0);
  check('each row shows how the child stands', wed.rows.find((r) => r.memberId === kojo)?.funding === 'NO_FUNDS' && wed.rows.find((r) => r.memberId === kojo)?.arrearsCents === 2500);

  console.log('\nReversing a meal (MP-017)');
  check('a reason is required', (await refused(() => inT(() => svc.reverse(s2.serving.id, ' ', MANAGER)))).status === 400);
  const rev = await inT(() => svc.reverse(s2.serving.id, 'Tapped the wrong child', MANAGER));
  check('reversed, by name, with the reason', rev.serving.status === 'REVERSED' && rev.serving.reversedBy === 'Mr Boateng' && rev.serving.reversalReason === 'Tapped the wrong child');
  check('the child owes nothing again', (await bal(kojo)).arrearsCents === 0);
  check('reversing it twice does nothing more', (await inT(() => svc.reverse(s2.serving.id, 'again please', MANAGER))).alreadyReversed === true && (await bal(kojo)).arrearsCents === 0);
  const st = await inT(() => svc.statement(kojo));
  check('both the meal and its reversal stay on the statement', st.movements.length === 2 && st.movements.some((m) => m.type === 'MEAL_REVERSED') && st.movements.some((m) => m.type === 'MEAL_SERVED'));
  check('the register no longer shows the child as served', (await inT(() => svc.register(p.id, MON, lunch))).rows.find((r) => r.memberId === kojo)?.served === null);
  const re = await serve(kojo);
  check('the child can be served that slot again, as a new record', !re.duplicate && re.serving.id !== s2.serving.id && (await bal(kojo)).arrearsCents === 2500);

  // UAT-14: the guardian pays off the meal, THEN it is found to be an error.
  const paid = svc.applyReceipt(await bal(kojo), 2500, { settleArrearsFirst: true }).next;
  await appDb().collection('tenants').doc(T).collection('mp_balances').doc(kojo).set(paid, { merge: true });
  await inT(() => svc.reverse(re.serving.id, 'Was absent that day', MANAGER));
  const after = await bal(kojo);
  check('UAT-14: reversing a paid-off meal restores GHS 25 as advance, never negative owed', after.advanceCents === 2500 && after.arrearsCents === 0);

  console.log('\nRules a programme can set');
  await inT(() => reg.updateProgramme(p.id, { allowArrears: false }));
  const noCredit = await refused(() => serve(yaw, TUE));
  check('with serving on credit switched off, an unfunded child is refused', noCredit.code === 'NO_FUNDS');
  check('…and nothing was written', (await bal(yaw)).arrearsCents === 2500);
  check('a child with enough advance is still served', !(await serve(kojo, TUE)).duplicate && (await bal(kojo)).advanceCents === 0);
  await inT(() => reg.updateProgramme(p.id, { allowArrears: true }));

  await inT(() => reg.setMemberStatus(yaw, 'INACTIVE', 'Left the school', MANAGER));
  check('someone who has left cannot be served', (await refused(() => serve(yaw, TUE))).code === 'MEMBER_INACTIVE');
  check('…but their Monday meal stays on Monday\'s list', (await inT(() => svc.register(p.id, MON, lunch))).rows.some((r) => r.memberId === yaw));
  check('…and they are off Wednesday\'s', !(await inT(() => svc.register(p.id, WED, lunch))).rows.some((r) => r.memberId === yaw));

  console.log('\nOffline check-ins (UAT-18)');
  const items = [
    { memberId: ama, date: WED, slotId: lunch, clientEventId: 'evt-00000001', servedAt: `${WED}T12:05:00.000Z` },
    { memberId: efua, date: WED, slotId: lunch, clientEventId: 'evt-00000002', servedAt: `${WED}T12:06:00.000Z` },
    { memberId: yaw, date: WED, slotId: lunch, clientEventId: 'evt-00000003', servedAt: `${WED}T12:07:00.000Z` },
  ];
  const b1 = await inT(() => svc.serveBatch(p.id, items, ACTOR, { today: WED }));
  check('two saved; the one who left is refused, with the reason', b1.results.map((r) => r.outcome).join(',') === 'SERVED,SERVED,REFUSED' && b1.results[2].code === 'MEMBER_INACTIVE');
  const amaAfter = await bal(ama);
  const b2 = await inT(() => svc.serveBatch(p.id, items, ACTOR, { today: WED }));
  check('the same batch again: duplicates, not second meals', b2.results.map((r) => r.outcome).join(',') === 'DUPLICATE,DUPLICATE,REFUSED');
  check('…and no second charge', (await bal(ama)).arrearsCents === amaAfter.arrearsCents);
  const wedReg = await inT(() => svc.register(p.id, WED, lunch));
  check('the time the meal was actually handed over is kept', wedReg.rows.find((r) => r.memberId === ama)?.served?.at === `${WED}T12:05:00.000Z`);

  console.log('\nBooks that add up');
  const moves = await appDb().collection('tenants').doc(T).collection('mp_movements').get();
  const sum = { adv: 0, arr: 0 };
  moves.docs.forEach((d) => {
    sum.adv += d.data().advanceDeltaCents;
    sum.arr += d.data().arrearsDeltaCents;
  });
  const balDocs = await appDb().collection('tenants').doc(T).collection('mp_balances').get();
  const held = { adv: 0, arr: 0 };
  balDocs.docs.forEach((d) => {
    held.adv += d.data().advanceCents;
    held.arr += d.data().arrearsCents;
  });
  // Kojo's GHS 25 was paid in above without a movement (payments are step 4).
  check('balances equal the sum of every movement (plus the one test payment)', held.adv - held.arr === sum.adv - sum.arr + 2500, `${JSON.stringify(held)} vs ${JSON.stringify(sum)}`);
  check('no balance is ever negative', balDocs.docs.every((d) => d.data().advanceCents >= 0 && d.data().arrearsCents >= 0));

  console.log('\nDormant members (MP-020)');
  const quiet = await inT(() => svc.dormant(p.id, { today: '2027-01-20' }));
  check('nobody is dormant before the programme has run that long', quiet.items.length === 0 && quiet.days === 30);
  const later = await inT(() => svc.dormant(p.id, { today: '2027-03-15' }));
  check('after 30 quiet days the active members are flagged', later.items.length === 3 && later.items.every((i) => i.memberId !== yaw));
  check('flagging changes nobody\'s status', (await inT(() => reg.listMembers(p.id))).counts.active === 3);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  const db = appDb();
  const wipe = () => db.recursiveDelete(db.collection('tenants').doc(T));
  await wipe();
  try {
    await run();
  } finally {
    await wipe();
  }
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}
main().catch((e) => {
  console.error(e);
  process.exit(1);
});
