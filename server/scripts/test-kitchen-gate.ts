#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: an online order cannot reach "delivered"
 * without the kitchen ever having seen it.
 *
 * Two independent failures put a real order (Hiro-Eat-Test #466560, 2026-08-13)
 * on DELIVERED with `preparingAt`/`readyAt` still null, and either one is enough
 * on its own — so both are pinned here:
 *
 *   1. The KDS active board dropped tickets older than `startOfToday()`. An order
 *      sent to the kitchen at 19:28 was gone from the board at midnight while it
 *      was still open on the cashier's Online Orders tab: the register had an
 *      order to settle and the kitchen had no ticket to accept. The board now
 *      never evicts a ticket whose order is STILL OPEN (the same definition
 *      `listOpenOnline` uses) — the two screens must agree.
 *
 *   2. Both ways of closing an online order at the register (settle → sale, and
 *      "Mark collected" for a prepaid one) force `kitchenStatus: SERVED`, with no
 *      check that the kitchen had finished. Closing now 409s with
 *      `KITCHEN_NOT_READY` while the ticket is New/Preparing, unless the cashier
 *      passes `closeUnfinishedKitchen` — a confirm, not a ban, because taking the
 *      money before the kitchen is involved is legitimate at a counter.
 *
 * Both gates are inert for a shop with the kitchen display OFF, which is pinned
 * too: that tenant's behaviour must be byte-identical to before.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-kitchen-gate.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { kdsService } from '../src/services/kds.service.js';
import { posService } from '../src/services/pos.service.js';
import {
  PaymentMethod,
  OrderChannel,
  OrderType,
  KitchenStatus,
} from '../src/constants/enums.js';

// Two tenants rather than one with the flag toggled: the resolved flag map is
// cached per tenant for 60s inside feature.service, and there is no exported way
// to clear it. Separate tenants = separate cache keys = no cache games.
const KITCHEN_TENANT = 'test-kitchen-gate';
const NO_KITCHEN_TENANT = 'test-kitchen-gate-off';
const FEATURE_ID = 'feat-kitchen-orders';
const CUSTOMER = 'cust-1';
const SHAWARMA = 'prod-shawarma';
const USER = 'cashier-1';
const SHAWARMA_CENTS = 4000;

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

function eq(name: string, actual: unknown, expected: unknown) {
  check(name, actual === expected, `expected ${expected}, got ${actual}`);
}

/** Assert `fn` rejects with an AppError carrying `status` and (optionally) `code`. */
async function expectThrows(
  name: string,
  status: number,
  fn: () => Promise<unknown>,
  code?: string
) {
  try {
    await fn();
    check(name, false, `expected ${status}, but it resolved`);
  } catch (err) {
    const e = err as { statusCode?: number; code?: string; message?: string };
    check(
      name,
      e.statusCode === status && (code === undefined || e.code === code),
      `got ${e.statusCode}/${e.code} (${e.message})`
    );
  }
}

const root = () => getTenantRoot();

const orderDoc = async (id: string) =>
  (await root().collection('delivery_orders').doc(id).get()).data() as Record<string, any>;

const onBoard = async (orderId: string) =>
  (await kdsService.getOrders()).some((t) => t.id === orderId);

async function seedFixtures() {
  await root().collection('settings').doc('store').set({
    taxEnabled: false,
    taxRate: 0,
    modifiersEnabled: false,
    currency: 'GHS',
    stockTrackingEnabled: true,
    updatedAt: FieldValue.serverTimestamp(),
  });
  await root().collection('customers').doc(CUSTOMER).set({
    name: 'Ama Test',
    phone: '+233200000001',
    totalOrders: 0,
    totalSpentCents: 0,
    totalQuantity: 0,
    createdAt: FieldValue.serverTimestamp(),
  });
  await root().collection('products').doc(SHAWARMA).set({
    name: 'Shawarma',
    sku: 'SHA',
    isActive: true,
    giftOnly: false,
    sellingPriceCents: SHAWARMA_CENTS,
    costPriceCents: 0,
    quantity: 100,
    minStock: 0,
    trackStock: true,
    categoryId: null,
    categoryName: null,
    categoryColor: null,
    image: null,
    createdAt: FieldValue.serverTimestamp(),
  });
}

/**
 * The platform feature catalog. `kitchen_orders` ships isDefault:true, so the
 * kitchen tenant needs no override and the no-kitchen tenant gets an explicit
 * `enabled: false` — exactly the shape the super-admin Features UI writes.
 */
async function seedFeatureCatalog() {
  await appDb().collection('platform_features').doc(FEATURE_ID).set({
    key: 'kitchen_orders',
    name: 'Kitchen Display',
    description: 'Route new orders to the KDS.',
    group: 'POS',
    isDefault: true,
    sortOrder: 100,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  await appDb()
    .collection('tenant_features')
    .doc(`${NO_KITCHEN_TENANT}__${FEATURE_ID}`)
    .set({
      tenantId: NO_KITCHEN_TENANT,
      platformFeatureId: FEATURE_ID,
      enabled: false,
      enabledBy: 'TEST',
      updatedAt: FieldValue.serverTimestamp(),
    });
}

/** A public/online order for 1× Shawarma. */
function makeOrder(over: Record<string, unknown> = {}) {
  return deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: '12 Oxford Street',
    channel: OrderChannel.ONLINE,
    paymentMethod: PaymentMethod.CASH,
    items: [{ productId: SHAWARMA, quantity: 1 }],
    takenById: 'PUBLIC',
    ...over,
  } as any);
}

/** Backdate a ticket's kitchen dispatch to yesterday evening. */
async function sentYesterday(orderId: string) {
  const d = new Date();
  d.setDate(d.getDate() - 1);
  d.setHours(19, 28, 0, 0);
  await root()
    .collection('delivery_orders')
    .doc(orderId)
    .update({ kitchenSentAt: Timestamp.fromDate(d), createdAt: Timestamp.fromDate(d) });
}

/** Flag an order as prepaid online, as the Paystack verify path does. */
async function markPrepaid(id: string, amountPaidCents: number) {
  await root().collection('delivery_orders').doc(id).update({
    paymentStatus: 'COMPLETED',
    paymentMethod: PaymentMethod.MOBILE_MONEY,
    paymentReference: 'ORD-TEST-1',
    amountPaidCents,
  });
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);
  await seedFeatureCatalog();

  // ─────────────────────────────────────────── kitchen display ON (the default)
  await tenantStorage.run(
    { tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT },
    async () => {
      await seedFixtures();

      console.log('\n== An order reaches the kitchen when the display is on ==');
      {
        const order = await makeOrder();
        const doc = await orderDoc(order.id);
        eq('the ticket opens as NEW', doc.kitchenStatus, KitchenStatus.NEW);
        check('and is stamped as sent to the kitchen', doc.kitchenSentAt != null);
        check("it is on today's board", await onBoard(order.id));
      }

      console.log('\n== A ticket the kitchen never got to survives midnight ==');
      {
        const order = await makeOrder();
        await sentYesterday(order.id);
        check(
          'still on the board the next day, because the order is still open',
          await onBoard(order.id)
        );

        // The register still lists it too — that agreement IS the fix.
        const open = await deliveryOrderService.listOpenOnline();
        check(
          'and the POS Online Orders tab agrees it is open',
          open.some((o: any) => o.id === order.id)
        );
      }

      console.log('\n== …but a ticket whose order was closed elsewhere ages off ==');
      {
        const order = await makeOrder();
        await sentYesterday(order.id);
        // Marked delivered from the Delivery Orders page, which leaves
        // kitchenStatus alone — genuinely stale, so the board may drop it.
        await root()
          .collection('delivery_orders')
          .doc(order.id)
          .update({ status: 'DELIVERED' });
        check('a delivered order stops holding a ticket open', !(await onBoard(order.id)));
      }

      console.log('\n== Closing at the register asks before wiping a live ticket ==');
      {
        const order = await makeOrder();
        await expectThrows(
          'settling a NEW ticket is refused',
          409,
          () =>
            posService.settleOnlineOrder({
              deliveryOrderId: order.id,
              userId: USER,
              paymentMethod: PaymentMethod.CASH,
              amountPaid: 40,
              orderType: OrderType.DELIVERY,
            }),
          'KITCHEN_NOT_READY'
        );
        const after = await orderDoc(order.id);
        eq('the refusal wrote nothing — no sale', after.settledSaleId ?? null, null);
        eq('…and the order is still PENDING', after.status, 'PENDING');
        eq('…and the kitchen still has its ticket', after.kitchenStatus, KitchenStatus.NEW);

        await kdsService.updateStatus(order.id, KitchenStatus.PREPARING, 'online');
        await expectThrows(
          'still refused while the kitchen is PREPARING',
          409,
          () =>
            posService.settleOnlineOrder({
              deliveryOrderId: order.id,
              userId: USER,
              paymentMethod: PaymentMethod.CASH,
              amountPaid: 40,
              orderType: OrderType.DELIVERY,
            }),
          'KITCHEN_NOT_READY'
        );

        // The cashier says the food has been handed over. That is the whole
        // point of the override: it asks, it does not ban.
        const sale = await posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 40,
          orderType: OrderType.DELIVERY,
          closeUnfinishedKitchen: true,
        });
        check('an acknowledged close still settles', !!sale.id);
        const closed = await orderDoc(order.id);
        eq('the order is delivered', closed.status, 'DELIVERED');
        eq('and the ticket is cleared', closed.kitchenStatus, KitchenStatus.SERVED);
      }

      console.log('\n== A READY ticket needs no acknowledgement ==');
      {
        const order = await makeOrder();
        await kdsService.updateStatus(order.id, KitchenStatus.READY, 'online');
        const sale = await posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 40,
          orderType: OrderType.DELIVERY,
        });
        check('the food is waiting, so it settles straight through', !!sale.id);
      }

      console.log('\n== "Mark collected" is gated the same way ==');
      {
        const order = await makeOrder();
        await markPrepaid(order.id, SHAWARMA_CENTS);
        await expectThrows(
          'a prepaid order still has to be cooked',
          409,
          () => deliveryOrderService.completeOnline(order.id, USER),
          'KITCHEN_NOT_READY'
        );
        eq('nothing was closed', (await orderDoc(order.id)).status, 'PENDING');

        await deliveryOrderService.completeOnline(order.id, USER, {
          closeUnfinishedKitchen: true,
        });
        const closed = await orderDoc(order.id);
        eq('the acknowledged close goes through', closed.status, 'DELIVERED');
        eq('and clears the ticket', closed.kitchenStatus, KitchenStatus.SERVED);
      }
    }
  );

  // ─────────────────────────────── kitchen display OFF — nothing may change
  await tenantStorage.run(
    { tenantId: NO_KITCHEN_TENANT, tenantSlug: NO_KITCHEN_TENANT },
    async () => {
      await seedFixtures();

      console.log('\n== A shop with no kitchen display is untouched ==');
      {
        const order = await makeOrder();
        eq(
          'its orders are born SERVED, as before',
          (await orderDoc(order.id)).kitchenStatus,
          KitchenStatus.SERVED
        );
        const sale = await posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 40,
          orderType: OrderType.DELIVERY,
        });
        check('and settle is never gated', !!sale.id);
        eq('the order closes', (await orderDoc(order.id)).status, 'DELIVERED');
      }

      {
        const order = await makeOrder();
        await markPrepaid(order.id, SHAWARMA_CENTS);
        await deliveryOrderService.completeOnline(order.id, USER);
        eq(
          '"Mark collected" is never gated either',
          (await orderDoc(order.id)).status,
          'DELIVERED'
        );
      }
    }
  );

  // Best-effort cleanup.
  for (const tenant of [KITCHEN_TENANT, NO_KITCHEN_TENANT]) {
    for (const col of ['delivery_orders', 'sales', 'stock_adjustments']) {
      const docs = await appDb().collection(`tenants/${tenant}/${col}`).get();
      await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
    }
  }
  await appDb().collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});
  await appDb()
    .collection('tenant_features')
    .doc(`${NO_KITCHEN_TENANT}__${FEATURE_ID}`)
    .delete()
    .catch(() => {});

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
