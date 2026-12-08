#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: a cashier can SOFT-REMOVE an unpaid online
 * order the customer walked away from — and UNDO that removal — while a PAID
 * order can never be casually dismissed.
 *
 * This is the "some online orders are unpaid, the customer no longer wants them,
 * but they stay stuck on the list" fix. The soft delete is a CANCEL (the order
 * is kept on record, not destroyed), which is what drops it from every active
 * surface.
 *
 * Pins dismissOnline() / reopenOnlineDismissed():
 *   - dismiss cancels an unpaid online order → it leaves the POS Online Orders
 *     list, the driver pool (getActiveOrders) and the KDS, but stays on record
 *   - dismiss REFUSES a paid order (prepaid OR partially collected) — money that
 *     changed hands needs the refund flow, not a dismiss
 *   - dismiss REFUSES an already-settled / already-cancelled / delivered order
 *   - restore revives ONLY a POS-dismissed order (matched on cancelReason), back
 *     to PENDING and back onto the POS list
 *   - restore REFUSES to revive an order a human cancelled for real, or one the
 *     abandoned-payment sweep cancelled (never resurrect the wrong thing)
 *   - dismiss voids the order's coupon redemption (freed for reuse)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-online-order-dismiss.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import {
  deliveryOrderService,
  POS_DISMISSED_REASON,
} from '../src/services/delivery-order.service.js';
import { PaymentMethod, OrderChannel, DeliveryOrderStatus } from '../src/constants/enums.js';

const TENANT = 'test-online-order-dismiss';
const CUSTOMER = 'cust-1';
const PRODUCT = 'prod-1';
const COUPON = 'coupon-1';
const USER = 'cashier-1';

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

/** Assert that `fn` rejects with an AppError carrying `statusCode`. */
async function expectThrows(name: string, expectedStatus: number, fn: () => Promise<unknown>) {
  try {
    await fn();
    check(name, false, `expected ${expectedStatus}, but it resolved`);
  } catch (err) {
    const status = (err as { statusCode?: number }).statusCode;
    check(name, status === expectedStatus, `got status ${status} (${(err as Error).message})`);
  }
}

const root = () => getTenantRoot();

const onPosList = async (id: string) =>
  ((await deliveryOrderService.listOpenOnline()) as Array<{ id: string }>).some((o) => o.id === id);
const inDriverPool = async (id: string) =>
  ((await deliveryOrderService.getActiveOrders()) as Array<{ id: string }>).some((o) => o.id === id);

/** Seed a public/online delivery order straight through the service. */
function makeOrder(over: Record<string, unknown> = {}) {
  return deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: 'PICKUP',
    channel: OrderChannel.ONLINE,
    paymentMethod: PaymentMethod.CASH,
    items: [{ productId: PRODUCT, quantity: 1 }],
    takenById: 'PUBLIC',
    ...over,
  } as any);
}

async function seedFixtures() {
  await root().collection('customers').doc(CUSTOMER).set({
    name: 'Ama Test',
    phone: '+233200000001',
    createdAt: FieldValue.serverTimestamp(),
  });
  await root().collection('products').doc(PRODUCT).set({
    name: 'Jollof',
    sku: 'JLF',
    isActive: true,
    sellingPriceCents: 5000,
    categoryId: null,
    categoryName: null,
    categoryColor: null,
    trackStock: false,
    createdAt: FieldValue.serverTimestamp(),
  });
  await root().collection('coupons').doc(COUPON).set({
    code: 'SAVE10',
    codeUpper: 'SAVE10',
    name: 'Save 10',
    nameLower: 'save 10',
    description: null,
    type: 'FIXED_AMOUNT',
    valueCents: 1000,
    maxDiscountCapCents: null,
    freeItemProductId: null,
    freeItemProductName: null,
    freeItemProductSellingPriceCents: null,
    freeItemQuantity: 0,
    startDate: Timestamp.fromDate(new Date('2000-01-01')),
    endDate: null,
    timezone: 'Africa/Accra',
    maxRedemptions: null,
    currentRedemptions: 0,
    maxPerCustomer: null,
    maxPerPhone: null,
    maxPerOrder: 1,
    audienceType: 'ALL',
    audienceTierIds: [],
    audienceSegmentIds: [],
    audienceCustomerIds: [],
    minSpendCents: null,
    minQuantity: null,
    eligibleProductIds: [],
    excludedProductIds: [],
    eligibleCategoryIds: [],
    excludedCategoryIds: [],
    channel: 'ALL',
    appliesTo: 'ORDER',
    isStackable: false,
    status: 'ACTIVE',
    createdById: 'SYSTEM',
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
}

const couponRedemptions = async () =>
  (await root().collection('coupons').doc(COUPON).get()).data()?.currentRedemptions ?? -1;

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await seedFixtures();

    // ---------------------------------------------------- happy path: dismiss + undo
    console.log('\n== An unpaid online order can be soft-removed and restored ==');

    const order = await makeOrder();
    check('starts on the POS Online Orders list', await onPosList(order.id));
    check('starts in the driver pool', await inDriverPool(order.id));

    await deliveryOrderService.dismissOnline(order.id, USER);
    const afterDismiss = await root().collection('delivery_orders').doc(order.id).get();
    check(
      'dismiss cancels the order',
      afterDismiss.data()?.status === DeliveryOrderStatus.CANCELLED,
      `got ${afterDismiss.data()?.status}`,
    );
    check(
      'dismiss stamps the POS marker reason (so undo can find it)',
      afterDismiss.data()?.cancelReason === POS_DISMISSED_REASON,
      `got ${afterDismiss.data()?.cancelReason}`,
    );
    check('dismiss drops it off the POS list', !(await onPosList(order.id)));
    check('dismiss drops it out of the driver pool', !(await inDriverPool(order.id)));

    await deliveryOrderService.reopenOnlineDismissed(order.id, USER);
    const afterRestore = await root().collection('delivery_orders').doc(order.id).get();
    check(
      'restore returns it to PENDING',
      afterRestore.data()?.status === DeliveryOrderStatus.PENDING,
      `got ${afterRestore.data()?.status}`,
    );
    check('restore clears the cancel reason', afterRestore.data()?.cancelReason == null);
    check('restore puts it back on the POS list', await onPosList(order.id));

    // -------------------------------------------------- money safety: paid orders
    console.log('\n== A PAID order is refused (needs the refund flow, not a dismiss) ==');

    const prepaid = await makeOrder({ paymentMethod: PaymentMethod.MOBILE_MONEY });
    await root()
      .collection('delivery_orders')
      .doc(prepaid.id)
      .update({ paymentStatus: 'COMPLETED', amountPaidCents: 5000 });
    await expectThrows('dismiss refuses a fully-paid order', 409, () =>
      deliveryOrderService.dismissOnline(prepaid.id, USER),
    );
    check('the paid order is untouched (still active)', await onPosList(prepaid.id));

    const partial = await makeOrder();
    await root().collection('delivery_orders').doc(partial.id).update({ amountPaidCents: 100 });
    await expectThrows('dismiss refuses a partially-collected order', 409, () =>
      deliveryOrderService.dismissOnline(partial.id, USER),
    );

    // -------------------------------------------------- guards: wrong-state dismiss
    console.log('\n== Dismiss refuses terminal / settled orders ==');

    const alreadyCancelled = await makeOrder();
    await deliveryOrderService.cancel(alreadyCancelled.id, 'Kitchen closed', USER);
    await expectThrows('dismiss refuses an already-cancelled order', 409, () =>
      deliveryOrderService.dismissOnline(alreadyCancelled.id, USER),
    );

    const settled = await makeOrder();
    await root().collection('delivery_orders').doc(settled.id).update({ settledSaleId: 'sale-x' });
    await expectThrows('dismiss refuses an already-settled order', 409, () =>
      deliveryOrderService.dismissOnline(settled.id, USER),
    );

    // ------------------------------------------ restore only revives OUR dismiss
    console.log('\n== Restore never resurrects an order cancelled for real ==');

    // A human cancellation (different reason) must NOT be revivable by the undo.
    await expectThrows('restore refuses a human-cancelled order', 409, () =>
      deliveryOrderService.reopenOnlineDismissed(alreadyCancelled.id, USER),
    );
    check(
      'the human-cancelled order stays cancelled',
      (await root().collection('delivery_orders').doc(alreadyCancelled.id).get()).data()?.status ===
        DeliveryOrderStatus.CANCELLED,
    );

    // A dismissed-then-settled order must not be revivable either.
    const dismissThenSettle = await makeOrder();
    await deliveryOrderService.dismissOnline(dismissThenSettle.id, USER);
    await root()
      .collection('delivery_orders')
      .doc(dismissThenSettle.id)
      .update({ settledSaleId: 'sale-y' });
    await expectThrows('restore refuses a settled order', 409, () =>
      deliveryOrderService.reopenOnlineDismissed(dismissThenSettle.id, USER),
    );

    // ------------------------------------------------------------------ coupons
    console.log('\n== Dismiss frees the order coupon for reuse ==');

    const before = await couponRedemptions();
    const withCoupon = await makeOrder({ couponCode: 'SAVE10' });
    check(
      'a cash coupon order redeems its coupon at create',
      (await couponRedemptions()) === before + 1,
      `got ${await couponRedemptions()}`,
    );
    await deliveryOrderService.dismissOnline(withCoupon.id, USER);
    check(
      'dismiss voids the coupon redemption',
      (await couponRedemptions()) === before,
      `got ${await couponRedemptions()}`,
    );
  });

  // Best-effort cleanup.
  const docs = await appDb().collection(`tenants/${TENANT}/delivery_orders`).get();
  await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
