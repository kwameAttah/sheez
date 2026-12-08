#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: A BRANCH CAN SKIP THE KITCHEN DISPLAY.
 *
 * A store's restaurant sends orders to the kitchen; its pastry counter sells
 * straight over the counter. Settings → Branches → edit → "Send orders to the
 * kitchen display" (services/kitchen-routing.ts).
 *
 * Pins:
 *   - a single-branch store is untouched: a sale goes to the kitchen
 *   - a branch that never set the switch sends to the kitchen (absent = on)
 *   - switched off: that branch's sale is written as a kitchen-off store writes
 *     it (SERVED, never sent), is not on the kitchen board, and the other
 *     branch's sale still is
 *   - the same for a delivery order taken at each branch
 *   - switching it back on sends the next sale to the kitchen again
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-branch-kitchen.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot, setBranchContext } from '../src/lib/tenant-context.js';
import { branchService } from '../src/services/branch.service.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { kdsService } from '../src/services/kds.service.js';
import { posService } from '../src/services/pos.service.js';
import { OrderChannel, PaymentMethod } from '../src/constants/enums.js';

const SINGLE = 'test-branch-kitchen-single';
const MULTI = 'test-branch-kitchen-multi';
const USER = 'cashier-1';
const PIE = 'prod-pie';
const CUSTOMER = 'cust-1';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  if (cond) { pass++; console.log(`  ✅ ${name}`); } else { fail++; console.log(`  ❌ ${name} ${detail}`); }
}
const root = () => getTenantRoot();
const actAs = (branchId: string) => setBranchContext({ branchId, branchIds: [], allBranches: true });

async function seed() {
  await root().collection('settings').doc('store').set({
    taxEnabled: false, taxRate: 0, modifiersEnabled: false, currency: 'GHS',
    stockTrackingEnabled: false, updatedAt: FieldValue.serverTimestamp(),
  });
  await root().collection('users').doc(USER).set({ name: 'Cashier', email: 'c@example.com', role: 'CASHIER', isActive: true });
  await root().collection('customers').doc(CUSTOMER).set({
    name: 'Ama Test', phone: '+233200000001', totalOrders: 0, totalSpentCents: 0, totalQuantity: 0,
    createdAt: FieldValue.serverTimestamp(),
  });
  await root().collection('products').doc(PIE).set({
    name: 'Meat Pie', nameLower: 'meat pie', sku: null, isActive: true, giftOnly: false,
    sellingPriceCents: 1500, costPriceCents: 0, quantity: 0, minStock: 0, trackStock: false,
    categoryId: null, categoryName: null, categoryColor: null, image: null,
    createdAt: FieldValue.serverTimestamp(),
  });
}

const sessions = new Map<string, string>();
async function sell(branchId: string) {
  actAs(branchId);
  if (!sessions.has(branchId)) {
    sessions.set(branchId, (await posService.openSession({ openingCash: 0, userId: USER })).id);
  }
  const sale = (await posService.createSale({
    items: [{ productId: PIE, quantity: 1 }],
    userId: USER,
    sessionId: sessions.get(branchId)!,
    paymentMethod: PaymentMethod.CASH,
    amountPaid: 15,
  } as any)) as any;
  const doc = (await root().collection('sales').doc(sale.id).get()).data() as any;
  const onBoard = (await kdsService.getOrders()).some((t: any) => t.id === sale.id);
  return { status: doc.kitchenStatus, sent: doc.kitchenSentAt != null, onBoard, branchId: doc.branchId };
}

async function order(branchId: string) {
  actAs(branchId);
  const o = (await deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: '12 Oxford Street',
    channel: OrderChannel.PHONE,
    paymentMethod: PaymentMethod.CASH,
    items: [{ productId: PIE, quantity: 1 }],
    takenById: USER,
  } as any)) as any;
  const doc = (await root().collection('delivery_orders').doc(o.id).get()).data() as any;
  return { status: doc.kitchenStatus, sent: doc.kitchenSentAt != null };
}

async function single() {
  await seed();
  const s = await sell('main');
  check('single branch: a sale goes to the kitchen', s.status === 'NEW' && s.sent && s.onBoard, JSON.stringify(s));
  check('single branch: the switch reads as on, with no branch record', await branchService.sendsToKitchen('main'));
}

async function multi() {
  await seed();
  const pastry = await branchService.create({ name: 'Pastries', code: 'PAS' });
  await branchService.updateConfig({ multiBranchEnabled: true });
  branchService.invalidateConfigCache();
  sessions.clear();

  let p = await sell(pastry.id);
  check('a branch that never set it sends to the kitchen', p.status === 'NEW' && p.sent && p.onBoard && p.branchId === pastry.id, JSON.stringify(p));
  check('and reads as on', (await branchService.getById(pastry.id)).kitchenDisplay === true);

  await branchService.update(pastry.id, { kitchenDisplay: false });
  check('switched off, it reads as off', (await branchService.getById(pastry.id)).kitchenDisplay === false);
  check('the other branch still reads as on', (await branchService.getById('main')).kitchenDisplay === true);

  p = await sell(pastry.id);
  check('pastry sale: served at once, never sent', p.status === 'SERVED' && !p.sent, JSON.stringify(p));
  check('pastry sale: not on the kitchen board', !p.onBoard);

  const m = await sell('main');
  check('restaurant sale: still goes to the kitchen', m.status === 'NEW' && m.sent, JSON.stringify(m));
  actAs('main');

  const po = await order(pastry.id);
  check('an order taken at the pastry branch skips the kitchen', po.status === 'SERVED' && !po.sent, JSON.stringify(po));
  const mo = await order('main');
  check('an order taken at the restaurant goes to the kitchen', mo.status === 'NEW' && mo.sent, JSON.stringify(mo));

  await branchService.update(pastry.id, { kitchenDisplay: true });
  p = await sell(pastry.id);
  check('switched back on, the next sale goes to the kitchen', p.status === 'NEW' && p.sent, JSON.stringify(p));
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nA branch can skip the kitchen display\n');
  await appDb().collection('platform_features').doc('feat-kitchen-orders').set({
    key: 'kitchen_orders', name: 'Kitchen Display', description: 'Route new orders to the KDS.',
    group: 'POS', isDefault: true, sortOrder: 100,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  await tenantStorage.run({ tenantId: SINGLE, tenantSlug: SINGLE }, single);
  await tenantStorage.run({ tenantId: MULTI, tenantSlug: MULTI }, multi);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}
main().catch((err) => { console.error(err); process.exit(1); });
