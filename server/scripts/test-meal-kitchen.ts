#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for MEAL PROGRAMMES ON THE KITCHEN DISPLAY
 * (PRD section 9, change CR-3).
 *
 * Pins:
 *   - a live programme serving today puts one ticket per meal slot on the board
 *   - the ticket says how many to cook for, how many have paid ahead and how
 *     many have been served so far
 *   - no ticket before go-live, on a non-serving day, with nobody on the list,
 *     or for a store without the feature
 *   - the kitchen can start it, mark it ready and finish it, by id alone (an
 *     older app sends no `source`)
 *   - it is NOT a sale: no sales doc, no delivery order, no balance movement
 *   - it rides the real board (kdsService.getOrders) next to ordinary tickets,
 *     and stays out of history and out of an order-type filter
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-meal-kitchen.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { KitchenStatus, OrderType } from '../src/constants/enums.js';
import { kdsService } from '../src/services/kds.service.js';
import { clearMealKitchenCache, isProgrammeTicketId, mealKitchenService as kitchen } from '../src/services/meal-kitchen.service.js';
import { mealProgrammeService as reg } from '../src/services/meal-programme.service.js';
import { mealServingService as svc, todayInAccra } from '../src/services/meal-serving.service.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('Refusing to run: this test writes data and is emulator-only.');
  process.exit(1);
}

const ON = 'test-meal-kitchen-on';
const OFF = 'test-meal-kitchen-off';
const FEATURE_ID = 'test-meal-programmes-feature';
const ACTOR = { id: 'u1', name: 'Akosua' };
const MON = '2027-01-11';
const SAT = '2027-01-16';
const ACTIVE = [KitchenStatus.NEW, KitchenStatus.PREPARING, KitchenStatus.READY];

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
const inT = <X>(t: string, fn: () => Promise<X>) => tenantStorage.run({ tenantId: t, tenantSlug: '' }, fn);
const count = async (t: string, col: string) =>
  (await appDb().collection('tenants').doc(t).collection(col).get()).size;

async function setUp(t: string, startDate: string, weekdays?: number[], schoolName = 'Bright Future School') {
  const school = await inT(t, () => reg.saveInstitution(null, { name: schoolName, type: 'SCHOOL' }));
  const p = await inT(t, () => reg.createProgramme(school.id, {
    name: 'Term 1',
    startDate,
    weekdays,
    slots: [{ name: 'Lunch', priceCents: 2500 }, { name: 'Snack', priceCents: 800 }],
  }));
  await inT(t, () => reg.commitImport(p.id, {
    rows: [
      { row: 2, name: 'Ama Owusu', group: 'Class 4', guardianPhone: '0241234567' },
      { row: 3, name: 'Kojo Owusu', group: 'Class 2', guardianPhone: '0241234567' },
      { row: 4, name: 'Efua Mensah', group: 'Class 4', guardianPhone: '0209998877' },
    ],
  }, ACTOR));
  return p;
}

async function run() {
  const db = appDb();
  await db.collection('platform_features').doc(FEATURE_ID).set({
    key: 'meal_programmes',
    name: 'Meal programmes',
    description: 'test',
    group: 'OPERATIONS',
    isDefault: false,
    sortOrder: 77,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).set({
    tenantId: ON,
    platformFeatureId: FEATURE_ID,
    enabled: true,
    enabledBy: 'TEST',
    updatedAt: FieldValue.serverTimestamp(),
  });

  let p = await setUp(ON, MON);
  const lunch = p.slots[0].id;
  const tickets = (today: string, statuses = ACTIVE) => inT(ON, () => kitchen.todaysTickets(statuses, { today }));

  console.log('\nWhen there is a ticket');
  check('none before the programme is live', (await tickets(MON)).length === 0);
  p = await inT(ON, () => reg.activate(p.id, ACTOR));
  const list = (await inT(ON, () => reg.listMembers(p.id))).items;
  const ama = list.find((m) => m.name === 'Ama Owusu')!.id;
  const kojo = list.find((m) => m.name === 'Kojo Owusu')!.id;
  await inT(ON, () => svc.setOpeningBalance(ama, { advanceCents: 5000, arrearsCents: 0, reason: 'Paid before go-live' }, ACTOR));
  clearMealKitchenCache();
  let t = await tickets(MON);
  check('one ticket per meal slot', t.length === 2 && t.every((x) => x.source === 'programme' && isProgrammeTicketId(x.id)));
  check('none on a day the programme does not serve', (await tickets(SAT)).length === 0);
  check('none before the start date', (await tickets('2027-01-08')).length === 0);

  console.log('\nWhat the ticket says');
  const lunchTicket = t.find((x) => x.programme.slotName === 'Lunch')!;
  check('who it is for', lunchTicket.orderNumber === 'Bright Future School' && lunchTicket.customerName === 'Term 1');
  check('how many to cook for', lunchTicket.items[0].quantity === 3 && lunchTicket.items[0].productName === 'Lunch');
  check('how many have paid ahead', lunchTicket.programme.paidAhead === 1, String(lunchTicket.programme.paidAhead));
  check('it says it is a forecast, not a sale', /not a sale/i.test(lunchTicket.kitchenNotes));
  check('it carries no price', lunchTicket.items[0].unitPrice === 0);
  await inT(ON, () => svc.serve({ programmeId: p.id, memberId: kojo, date: MON, slotId: lunch }, ACTOR, { today: MON }));
  clearMealKitchenCache();
  t = await tickets(MON);
  check('served so far follows the serving list', t.find((x) => x.programme.slotName === 'Lunch')!.programme.servedSoFar === 1
    && t.find((x) => x.programme.slotName === 'Snack')!.programme.servedSoFar === 0);

  console.log('\nThe kitchen works it');
  const id = lunchTicket.id;
  const movementsBefore = await count(ON, 'mp_movements');
  // By id alone: an older app sends no `source`.
  let moved = await inT(ON, () => kdsService.updateStatus(id, KitchenStatus.PREPARING));
  check('start preparing', moved.kitchenStatus === KitchenStatus.PREPARING && moved.source === 'programme');
  moved = await inT(ON, () => kdsService.updateStatus(id, KitchenStatus.READY, 'programme'));
  check('mark ready stamps the time', moved.kitchenStatus === KitchenStatus.READY && moved.kitchenReadyAt instanceof Date);
  check('only the ready ones when asked', (await tickets(MON, [KitchenStatus.READY])).length === 1);
  moved = await inT(ON, () => kdsService.clearOrder(id, 'programme', ACTOR));
  check('done for today takes it off the board', moved.kitchenStatus === KitchenStatus.SERVED && (await tickets(MON)).length === 1);
  check('the other slot is untouched', (await tickets(MON))[0].programme.slotName === 'Snack');
  check('an unknown ticket is 404', await inT(ON, () => kdsService.updateStatus('mpk__nope__2027-01-11__x', KitchenStatus.READY)).then(() => false, (e) => e.statusCode === 404));

  console.log('\nIt is not a sale');
  check('no sale was created', (await count(ON, 'sales')) === 0);
  check('no online order was created', (await count(ON, 'delivery_orders')) === 0);
  check('no balance moved', (await count(ON, 'mp_movements')) === movementsBefore);
  check('serving still works after the kitchen is done',
    (await inT(ON, () => svc.serve({ programmeId: p.id, memberId: ama, date: MON, slotId: lunch }, ACTOR, { today: MON }))).serving.status === 'ACTIVE');

  console.log('\nOn the real board');
  // A programme that serves every day from today, so the board's own "today" finds it.
  const today = todayInAccra();
  const live = await setUp(ON, today, [1, 2, 3, 4, 5, 6, 7], 'Hilltop Academy');
  await inT(ON, () => reg.activate(live.id, ACTOR));
  clearMealKitchenCache();
  const board = await inT(ON, () => kdsService.getOrders());
  check('the board shows the programme tickets', board.filter((o) => o.source === 'programme').length === 2);
  const history = await inT(ON, () => kdsService.getOrders({ since: new Date(Date.now() - 86_400_000), until: new Date() } as any));
  check('they are not in history', history.every((o) => o.source !== 'programme'));
  const filtered = await inT(ON, () => kdsService.getOrders({ orderType: OrderType.DELIVERY } as any));
  check('they are not under an order-type filter', filtered.every((o) => o.source !== 'programme'));
  const one = await inT(ON, () => kdsService.getOrderById(board.find((o) => o.source === 'programme')!.id));
  check('a single ticket can be read back', one.source === 'programme');

  console.log('\nA store without meal programmes');
  const off = await setUp(OFF, today, [1, 2, 3, 4, 5, 6, 7]);
  await inT(OFF, () => reg.activate(off.id, ACTOR));
  check('gets no programme ticket', (await inT(OFF, () => kitchen.todaysTickets(ACTIVE))).length === 0);
  check('and its board is as before', (await inT(OFF, () => kdsService.getOrders())).length === 0);

  for (const tnt of [ON, OFF]) await db.recursiveDelete(db.collection('tenants').doc(tnt));
  await db.collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await db.collection('tenant_features').doc(`${ON}__${FEATURE_ID}`).delete().catch(() => {});

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

run().catch((e) => {
  console.error(e);
  process.exit(1);
});
