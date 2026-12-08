#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: a customer who picks "pay online" must not
 * reach ANY staff surface until Paystack confirms the money.
 *
 * Covers the `awaitingPayment` flag end-to-end:
 *   - set at creation for PAYSTACK orders (storefront, pre-order, batch, gift)
 *     and, critically, NOT set for cash / pay-on-delivery / pay-later orders,
 *     which are legitimately unpaid and must stay visible
 *   - excluded from every staff read: POS Online Orders (which drives the
 *     cashier's alarm), POS pending-to-settle, Delivery Orders, delivery stats,
 *     the driver pool, a driver's own work, and the pre-order day calendar
 *   - cleared by BOTH payment choke points — markPaidByNumber (single) and
 *     markBatchPaid (multi-day batches, which never route through the former)
 *   - coupons held until payment, so an abandoned checkout can't burn one
 *   - abandoned orders auto-cancelled by the sweep, and a LATE payment revives a
 *     swept order (never take money and show staff nothing)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-unpaid-order-visibility.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { salesService } from '../src/services/sales.service.js';
import { PaymentMethod, OrderChannel, DeliveryOrderStatus } from '../src/constants/enums.js';

const TENANT = 'test-unpaid-visibility';
const CUSTOMER = 'cust-1';
const PRODUCT = 'prod-1';
const COUPON = 'coupon-1';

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

const root = () => getTenantRoot();

/** Every staff-facing read, asked whether it can see this order. */
async function staffSurfacesSeeing(orderId: string): Promise<string[]> {
  const seen: string[] = [];
  const has = (rows: Array<{ id: string }>) => rows.some((o) => o.id === orderId);

  if (has((await deliveryOrderService.listOpenOnline()) as any)) seen.push('POS Online Orders');
  if (has(((await deliveryOrderService.list({ limit: 200 })) as any).data)) seen.push('Delivery Orders');
  if (has((await deliveryOrderService.getActiveOrders()) as any)) seen.push('driver pool');
  if (has((await deliveryOrderService.getDriverActiveOrders('driver-1')) as any)) {
    seen.push("driver's own work");
  }
  if (
    has(
      (await deliveryOrderService.listPrivateOrders({ from: '2000-01-01', to: '2099-12-31' })) as any,
    )
  ) {
    seen.push('pre-order calendar');
  }
  // No arg on purpose: getPendingOrders takes an OrderType enum, not an options
  // object. Passing `{}` is truthy and !== DELIVERY, which silently SKIPS the
  // delivery block — every "is it hidden?" check would then pass vacuously.
  const pending = (await salesService.getPendingOrders()) as any;
  const pendingRows: any[] = Array.isArray(pending) ? pending : (pending?.data ?? []);
  if (pendingRows.some((o) => o.id === orderId)) seen.push('POS pending-to-settle');

  return seen;
}

/** Seed a delivery order straight through the service. */
function makeOrder(over: Record<string, unknown> = {}) {
  return deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: 'PICKUP',
    channel: OrderChannel.ONLINE,
    paymentMethod: PaymentMethod.MOBILE_MONEY,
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

    // ---------------------------------------------------------------- storefront
    console.log('\n== Storefront: PAYSTACK order is invisible until paid ==');

    const online = await makeOrder({ awaitingPayment: true });
    const hidden = await staffSurfacesSeeing(online.id);
    check('hidden from EVERY staff surface', hidden.length === 0, `leaked to: ${hidden.join(', ')}`);

    const doc = await root().collection('delivery_orders').doc(online.id).get();
    check(
      'kitchenStatus is null in the SAME write (no KDS window)',
      doc.data()?.kitchenStatus === null,
      `got ${doc.data()?.kitchenStatus}`,
    );
    check('awaitingPayment flag is set', doc.data()?.awaitingPayment === true);

    // Pay it → it must now appear everywhere it belongs.
    await deliveryOrderService.markPaidByNumber(online.orderNumber, {
      amountPaid: 50,
      paymentMethod: PaymentMethod.MOBILE_MONEY,
    });
    const visible = await staffSurfacesSeeing(online.id);
    check(
      'appears on the POS the moment payment lands',
      visible.includes('POS Online Orders'),
      `saw: ${visible.join(', ') || 'nothing'}`,
    );
    const paidDoc = await root().collection('delivery_orders').doc(online.id).get();
    check('awaitingPayment cleared on payment', paidDoc.data()?.awaitingPayment === false);
    check('kitchen re-armed on payment', paidDoc.data()?.kitchenStatus != null);

    // ------------------------------------------------------- regression: cash
    console.log('\n== Regression: cash / pay-on-delivery is UNAFFECTED ==');

    const cash = await makeOrder({ paymentMethod: PaymentMethod.CASH });
    await root().collection('delivery_orders').doc(cash.id).update({ driverId: 'driver-1' });
    const cashSeen = await staffSurfacesSeeing(cash.id);
    check(
      'cash order is visible immediately (unpaid, as before)',
      cashSeen.includes('POS Online Orders'),
      `saw: ${cashSeen.join(', ') || 'nothing'}`,
    );
    // Guard against a vacuous suite: if a surface always returned [], every
    // "hidden" assertion above would pass for the wrong reason. Prove each of the
    // non-pre-order surfaces can actually see a visible order.
    for (const surface of [
      'POS Online Orders',
      'Delivery Orders',
      'driver pool',
      "driver's own work",
      'POS pending-to-settle',
    ]) {
      check(`  surface "${surface}" is live (sees the cash order)`, cashSeen.includes(surface));
    }

    // ------------------------------------------------------------ multi-day batch
    console.log('\n== Pre-orders: multi-day batch (markBatchPaid, not markPaidByNumber) ==');

    const batchId = 'batch-1';
    const day1 = await makeOrder({
      awaitingPayment: true,
      privateLinkId: 'link-1',
      deliveryDate: '2099-01-01',
      batchId,
    });
    const day2 = await makeOrder({
      awaitingPayment: true,
      privateLinkId: 'link-1',
      deliveryDate: '2099-01-02',
      batchId,
    });
    const b1 = await staffSurfacesSeeing(day1.id);
    const b2 = await staffSurfacesSeeing(day2.id);
    check('batch day 1 hidden', b1.length === 0, `leaked to: ${b1.join(', ')}`);
    check('batch day 2 hidden', b2.length === 0, `leaked to: ${b2.join(', ')}`);

    await deliveryOrderService.markBatchPaid(batchId);
    const cal = await deliveryOrderService.listPrivateOrders({ from: '2000-01-01', to: '2099-12-31' });
    const calIds = (cal as any[]).map((o) => o.id);
    check(
      'BOTH batch days revealed by markBatchPaid',
      calIds.includes(day1.id) && calIds.includes(day2.id),
      `calendar has: ${calIds.join(', ')}`,
    );

    // ---------------------------------------------------------------- pay-later
    const payLater = await makeOrder({
      paymentMethod: PaymentMethod.CASH,
      privateLinkId: 'link-1',
      deliveryDate: '2099-03-03',
    });
    const laterCal = await deliveryOrderService.listPrivateOrders({
      from: '2000-01-01',
      to: '2099-12-31',
    });
    check(
      'pay-later pre-order is visible immediately (legitimately unpaid)',
      (laterCal as any[]).some((o) => o.id === payLater.id),
    );

    // -------------------------------------------------------------------- gifts
    console.log('\n== Gift orders ==');

    const gift = await deliveryOrderService.createGiftOrder({
      customerId: CUSTOMER,
      customerName: 'Ama Test',
      customerPhone: '+233200000001',
      deliveryAddress: 'PICKUP',
      paymentMethod: PaymentMethod.MOBILE_MONEY,
      items: [{ giftPackageId: 'gp-1', productName: 'Hamper', quantity: 1, unitPrice: 100, total: 100 }],
      giftDetail: {
        senderName: 'Ama',
        senderPhone: '+233200000001',
        receiverName: 'Kofi',
        receiverPhone: '+233200000002',
      },
    } as any);
    const giftSeen = await staffSurfacesSeeing(gift.id);
    check('unpaid PAYSTACK gift order hidden', giftSeen.length === 0, `leaked to: ${giftSeen.join(', ')}`);

    const cashGift = await deliveryOrderService.createGiftOrder({
      customerId: CUSTOMER,
      customerName: 'Ama Test',
      customerPhone: '+233200000001',
      deliveryAddress: 'PICKUP',
      paymentMethod: PaymentMethod.CASH,
      items: [{ giftPackageId: 'gp-1', productName: 'Hamper', quantity: 1, unitPrice: 100, total: 100 }],
      giftDetail: {
        senderName: 'Ama',
        senderPhone: '+233200000001',
        receiverName: 'Kofi',
        receiverPhone: '+233200000002',
      },
    } as any);
    const cashGiftSeen = await staffSurfacesSeeing(cashGift.id);
    check('CASH gift order still visible', cashGiftSeen.includes('POS Online Orders'));

    // ------------------------------------------------------------------ coupons
    console.log('\n== Coupons are not burned by an abandoned checkout ==');

    check('coupon starts at 0 redemptions', (await couponRedemptions()) === 0);

    const withCoupon = await makeOrder({ awaitingPayment: true, couponCode: 'SAVE10' });
    check(
      'coupon NOT redeemed while awaiting payment',
      (await couponRedemptions()) === 0,
      `got ${await couponRedemptions()}`,
    );

    await deliveryOrderService.markPaidByNumber(withCoupon.orderNumber, {
      amountPaid: 40,
      paymentMethod: PaymentMethod.MOBILE_MONEY,
    });
    check(
      'coupon redeemed exactly once on payment',
      (await couponRedemptions()) === 1,
      `got ${await couponRedemptions()}`,
    );

    // Idempotency: verify + webhook both fire. Must not double-redeem.
    await deliveryOrderService.markPaidByNumber(withCoupon.orderNumber, {
      amountPaid: 40,
      paymentMethod: PaymentMethod.MOBILE_MONEY,
    });
    check(
      'a second markPaid (webhook after verify) does NOT double-redeem',
      (await couponRedemptions()) === 1,
      `got ${await couponRedemptions()}`,
    );

    // A CASH order redeems its coupon at CREATE. If markPaid were ever called on
    // it, the pay-time redeem must not fire again — hence the awaitingPayment
    // guard in redeemCouponForOrder.
    const cashCoupon = await makeOrder({ paymentMethod: PaymentMethod.CASH, couponCode: 'SAVE10' });
    check(
      'cash order redeems its coupon at create',
      (await couponRedemptions()) === 2,
      `got ${await couponRedemptions()}`,
    );
    await deliveryOrderService.markPaidByNumber(cashCoupon.orderNumber, {
      amountPaid: 40,
      paymentMethod: PaymentMethod.CASH,
    });
    check(
      'marking a CASH order paid does NOT re-redeem its coupon',
      (await couponRedemptions()) === 2,
      `got ${await couponRedemptions()}`,
    );

    // Regression: redeeming inside the order transaction reads-after-write, which
    // Firestore rejects — it made ANY coupon-bearing order throw. Creating one
    // here is the whole assertion; it used to blow up before it could return.
    const cashCoupon2 = await makeOrder({
      paymentMethod: PaymentMethod.CASH,
      couponCode: 'SAVE10',
    });
    check(
      'a coupon-bearing order can be created at all (read-before-write fix)',
      !!cashCoupon2.id && (await couponRedemptions()) === 3,
      `got ${await couponRedemptions()}`,
    );

    // -------------------------------------------------------------------- sweep
    console.log('\n== Abandoned-order sweep ==');

    const abandoned = await makeOrder({ awaitingPayment: true });
    const fresh = await makeOrder({ awaitingPayment: true });

    // Age the abandoned one past the cutoff.
    await root()
      .collection('delivery_orders')
      .doc(abandoned.id)
      .update({ createdAt: Timestamp.fromDate(new Date(Date.now() - 45 * 60_000)) });

    const swept = await deliveryOrderService.expireAwaitingPayment(30);
    const abandonedDoc = await root().collection('delivery_orders').doc(abandoned.id).get();
    const freshDoc = await root().collection('delivery_orders').doc(fresh.id).get();

    check(
      'stale unpaid order is cancelled',
      abandonedDoc.data()?.status === DeliveryOrderStatus.CANCELLED,
      `got ${abandonedDoc.data()?.status} (swept ${swept.expired})`,
    );
    check(
      'a fresh unpaid order is left alone',
      freshDoc.data()?.status === DeliveryOrderStatus.PENDING,
      `got ${freshDoc.data()?.status}`,
    );
    const sweptSeen = await staffSurfacesSeeing(abandoned.id);
    check('cancelled order still never shown to staff', sweptSeen.length === 0);

    // ------------------------------------------------------- late payment revives
    console.log('\n== Money safety: a LATE payment revives a swept order ==');

    await deliveryOrderService.markPaidByNumber(abandoned.orderNumber, {
      amountPaid: 50,
      paymentMethod: PaymentMethod.MOBILE_MONEY,
    });
    const revived = await root().collection('delivery_orders').doc(abandoned.id).get();
    check(
      'revived out of CANCELLED (we took their money — staff MUST see it)',
      revived.data()?.status === DeliveryOrderStatus.PENDING,
      `got ${revived.data()?.status}`,
    );
    check('revived order is no longer awaiting payment', revived.data()?.awaitingPayment === false);
    const revivedSeen = await staffSurfacesSeeing(abandoned.id);
    check(
      'revived order appears on the POS',
      revivedSeen.includes('POS Online Orders'),
      `saw: ${revivedSeen.join(', ') || 'nothing'}`,
    );

    // -------------------------------------------------------------------- totals
    console.log('\n== Counts and money totals hide it too (a moving number is a tell) ==');

    const before = await deliveryOrderService.getStats();
    const ghost = await makeOrder({ awaitingPayment: true });
    const after = await deliveryOrderService.getStats();
    check(
      'getStats totalOrders unchanged by an unpaid order',
      after.totalOrders === before.totalOrders,
      `${before.totalOrders} → ${after.totalOrders}`,
    );
    check(
      'getStats totalRevenue unchanged by an unpaid order',
      after.totalRevenue === before.totalRevenue,
      `${before.totalRevenue} → ${after.totalRevenue}`,
    );
    check('getStats active count unchanged', after.active === before.active);
    void ghost;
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
