#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: the ABANDONED CHECKOUTS recovery board.
 *
 * Pay-online orders the customer never paid for are hidden from every staff
 * surface (see test-unpaid-order-visibility.ts — that contract is unchanged and
 * this module must not weaken it). This board is the shop's only window onto
 * that hidden pile, plus a follow-up pipeline over it.
 *
 * The invariants that make it safe, each pinned below:
 *
 *   - THE BOARD SHOWS THE HISTORY. It lists orders the 30-minute sweep already
 *     auto-cancelled. Showing only live ones would empty the board within half
 *     an hour of each abandonment and the shop would still be blind.
 *   - THE STAGE IS NOT THE STATUS. The sweep cancels the ORDER; only a person
 *     moves the CARD. If the sweep moved cards, every lead would sit in
 *     CANCELLED within 30 minutes and the pipeline would be decoration.
 *   - PAID ORDERS LEAVE BY THEMSELVES. Payment clears `awaitingPayment`, so a
 *     recovered order drops off the board with no extra bookkeeping.
 *   - RELEASE DOES NOT MEAN PAID. This is the money-path invariant: releasing
 *     an unpaid order to the register must leave `paymentStatus` PENDING, so
 *     the POS collects the FULL amount. Marking it paid would hand out free
 *     food and inflate takings.
 *   - RELEASE MIRRORS THE PAYSTACK PATH otherwise: revives a swept order,
 *     dispatches to the kitchen, redeems the coupon that was held at checkout.
 *   - RELEASE NEVER REVIVES A HUMAN CANCEL — only the sweep's own.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore. Run it through the emulator, which sets that var:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-abandoned-checkouts.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { abandonedCheckoutService } from '../src/services/abandoned-checkout.service.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { PaymentMethod, OrderChannel, DeliveryOrderStatus } from '../src/constants/enums.js';

const TENANT = 'test-abandoned-checkouts';
const CUSTOMER = 'cust-1';
const PRODUCT = 'prod-1';
const COUPON = 'coupon-1';
const MANAGER = { userId: 'user-manager', userName: 'Akosua' };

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
  check(name, actual === expected, `— expected ${expected}, got ${actual}`);
}

async function expectThrows(name: string, status: number, fn: () => Promise<unknown>) {
  try {
    await fn();
    check(name, false, `expected ${status}, but it resolved`);
  } catch (err) {
    const got = (err as { statusCode?: number }).statusCode;
    check(name, got === status, `got ${got} (${(err as Error).message})`);
  }
}

const root = () => getTenantRoot();
const orderDoc = async (id: string) =>
  (await root().collection('delivery_orders').doc(id).get()).data() as Record<string, any>;
const onBoard = async (id: string) =>
  (await abandonedCheckoutService.list()).orders.some((o) => o.id === id);
const cardFor = async (id: string) =>
  (await abandonedCheckoutService.list()).orders.find((o) => o.id === id);

let seq = 0;
async function makeAbandoned(over: Record<string, unknown> = {}) {
  seq++;
  return deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: 'PICKUP',
    channel: OrderChannel.ONLINE,
    paymentMethod: PaymentMethod.MOBILE_MONEY,
    items: [{ productId: PRODUCT, quantity: 1 }],
    takenById: 'PUBLIC',
    awaitingPayment: true,
    ...over,
  } as any);
}

async function seedFixtures() {
  await root().collection('settings').doc('store').set({
    taxEnabled: false,
    taxRate: 0,
    currency: 'GHS',
    stockTrackingEnabled: false,
    updatedAt: FieldValue.serverTimestamp(),
  });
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
    costPriceCents: 0,
    quantity: 0,
    minStock: 0,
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

/** Age an order past the sweep cutoff so expireAwaitingPayment() picks it up. */
async function ageOut(id: string) {
  await root()
    .collection('delivery_orders')
    .doc(id)
    .update({ createdAt: Timestamp.fromDate(new Date(Date.now() - 60 * 60_000)) });
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await seedFixtures();

    console.log('\n== The board shows the hidden pile, including what the sweep wrote off ==');
    {
      const live = await makeAbandoned();
      const swept = await makeAbandoned();
      await ageOut(swept.id);
      const r = await deliveryOrderService.expireAwaitingPayment(30);
      eq('the sweep cancelled the aged one', r.expired, 1);
      eq('…and left the fresh one alone', (await orderDoc(live.id)).status, DeliveryOrderStatus.PENDING);

      check('a live abandoned order is on the board', await onBoard(live.id));
      check(
        'an auto-cancelled one is STILL on the board — the history is the product',
        await onBoard(swept.id)
      );
      eq('…and it says so', (await cardFor(swept.id))?.autoCancelled, true);
      eq('a fresh one does not', (await cardFor(live.id))?.autoCancelled, false);

      const list = await abandonedCheckoutService.list();
      eq('both count as NEW with no field written', list.counts.NEW, 2);
      eq('open value is the money still worth chasing', list.openValue, 100);
      eq(
        'a card carries the phone number someone has to ring',
        (await cardFor(live.id))?.customer?.phone,
        '+233200000001'
      );
      eq('…and can be sent to the register', (await cardFor(live.id))?.canSendToPos, true);
    }

    console.log('\n== The stage is not the status: the sweep never moves a card ==');
    {
      const o = await makeAbandoned();
      eq('starts in NEW without the field existing', (await cardFor(o.id))?.recoveryStage, 'NEW');
      check('…and really has no field', (await orderDoc(o.id)).recoveryStage === undefined);

      await abandonedCheckoutService.setStage(o.id, { stage: 'CONTACTED', note: 'Rang, will pay at 6' }, MANAGER);
      eq('a person moved it to CONTACTED', (await cardFor(o.id))?.recoveryStage, 'CONTACTED');
      eq('the note is kept for the next shift', (await cardFor(o.id))?.recoveryNote, 'Rang, will pay at 6');

      await ageOut(o.id);
      await deliveryOrderService.expireAwaitingPayment(30);
      eq('the sweep cancelled the ORDER', (await orderDoc(o.id)).status, DeliveryOrderStatus.CANCELLED);
      eq(
        'but the CARD is still CONTACTED — otherwise every lead lands in CANCELLED',
        (await cardFor(o.id))?.recoveryStage,
        'CONTACTED'
      );

      await abandonedCheckoutService.setStage(o.id, { stage: 'CANCELLED' }, MANAGER);
      eq('a person can write it off', (await cardFor(o.id))?.recoveryStage, 'CANCELLED');
      const list = await abandonedCheckoutService.list();
      check('written-off value drops out of the chase total', list.openValue < 100 * 4);
      eq('a stage filter narrows the board', (await abandonedCheckoutService.list({ stage: 'CANCELLED' })).orders.length, 1);
      eq('…while the counts still cover everything', (await abandonedCheckoutService.list({ stage: 'CANCELLED' })).counts.CANCELLED, 1);

      await abandonedCheckoutService.setStage(o.id, { note: null }, MANAGER);
      eq('a note can be cleared without touching the stage', (await cardFor(o.id))?.recoveryNote, null);
      eq('…and the stage survived', (await cardFor(o.id))?.recoveryStage, 'CANCELLED');
      await expectThrows('an empty patch is refused', 400, () =>
        abandonedCheckoutService.setStage(o.id, {}, MANAGER)
      );
      await expectThrows('a bogus stage is refused', 400, () =>
        abandonedCheckoutService.setStage(o.id, { stage: 'DONE' as never }, MANAGER)
      );
    }

    console.log('\n== Paying leaves the board, by itself ==');
    {
      const o = await makeAbandoned();
      check('on the board while unpaid', await onBoard(o.id));
      await deliveryOrderService.markPaidByNumber((await orderDoc(o.id)).orderNumber, {
        amountPaid: 50,
        paymentMethod: PaymentMethod.MOBILE_MONEY,
      });
      check('gone the moment the money lands', !(await onBoard(o.id)));
      await expectThrows('and it can no longer be staged', 409, () =>
        abandonedCheckoutService.setStage(o.id, { stage: 'CONTACTED' }, MANAGER)
      );
      await expectThrows('nor released', 409, () => abandonedCheckoutService.release(o.id, MANAGER));
    }

    console.log('\n== Release: visible to staff, and still UNPAID ==');
    {
      const before = await couponRedemptions();
      const o = await makeAbandoned({ couponCode: 'SAVE10' });
      eq('the coupon is HELD while unpaid', await couponRedemptions(), before);

      const released = await abandonedCheckoutService.release(o.id, MANAGER);
      const doc = await orderDoc(o.id);

      eq('the veil is lifted', doc.awaitingPayment, false);
      check('gone from the board', !(await onBoard(o.id)));
      check('it now reaches the cashier', (await deliveryOrderService.listOpenOnline()).some((x: any) => x.id === o.id));
      eq('the shop is told where to look for it', released.landedOn, 'POS');

      // The money invariant. paymentStatus is what pos.service.ts reads to
      // decide how much the customer already paid.
      eq('payment status is UNTOUCHED — the register collects it all', doc.paymentStatus, 'PENDING');
      eq('nothing was credited as paid', doc.amountPaidCents, 0);
      eq('who accepted it is on the record', doc.recoveryReleasedById, MANAGER.userId);

      eq('the kitchen got it, exactly as on the paid path', doc.kitchenStatus, 'SERVED');
      eq('the held coupon is finally redeemed', await couponRedemptions(), before + 1);
    }

    console.log('\n== Release revives what the sweep wrote off — and only that ==');
    {
      const swept = await makeAbandoned();
      await ageOut(swept.id);
      await deliveryOrderService.expireAwaitingPayment(30);
      eq('the sweep wrote it off', (await orderDoc(swept.id)).status, DeliveryOrderStatus.CANCELLED);

      await abandonedCheckoutService.release(swept.id, MANAGER);
      const doc = await orderDoc(swept.id);
      eq('release brings it back to PENDING', doc.status, DeliveryOrderStatus.PENDING);
      eq('…and clears the abandonment reason', doc.cancelReason, null);
      eq('…still without marking it paid', doc.paymentStatus, 'PENDING');

      // A human cancel is not the sweep's. Reviving it would resurrect an order
      // somebody deliberately killed.
      const killed = await makeAbandoned();
      await root().collection('delivery_orders').doc(killed.id).update({
        status: DeliveryOrderStatus.CANCELLED,
        cancelReason: 'Customer changed their mind',
      });
      await abandonedCheckoutService.release(killed.id, MANAGER);
      const kdoc = await orderDoc(killed.id);
      eq('a human cancel stays cancelled', kdoc.status, DeliveryOrderStatus.CANCELLED);
      eq('…with its reason intact', kdoc.cancelReason, 'Customer changed their mind');
      eq('…though the veil still lifts', kdoc.awaitingPayment, false);
    }

    console.log('\n== Pre-orders are on the board but never go to the register ==');
    {
      // create() derives isPrivateOrder from privateLinkId — passing the flag
      // directly would be silently ignored and this block would test nothing.
      const pre = await makeAbandoned({ privateLinkId: 'link-1', deliveryDate: '2099-01-01' });
      const card = await cardFor(pre.id);
      check('an abandoned pre-order is listed', card !== undefined);
      eq('…but is not offered to the POS', card?.canSendToPos, false);

      const released = await abandonedCheckoutService.release(pre.id, MANAGER);
      eq('releasing points at the Private Orders page instead', released.landedOn, 'PRIVATE_ORDERS');
      const doc = await orderDoc(pre.id);
      eq('the veil lifted', doc.awaitingPayment, false);
      eq('…and it still never reaches the register',
        (await deliveryOrderService.listOpenOnline()).some((x: any) => x.id === pre.id), false);
      check('…nor the kitchen today (the food is for a future day)', doc.kitchenStatus == null);
    }

    console.log('\n== A cash / pay-on-delivery order is not an abandoned checkout ==');
    {
      const cash = await deliveryOrderService.create({
        customerId: CUSTOMER,
        deliveryAddress: 'PICKUP',
        channel: OrderChannel.ONLINE,
        paymentMethod: PaymentMethod.CASH,
        items: [{ productId: PRODUCT, quantity: 1 }],
        takenById: 'PUBLIC',
      } as any);
      check('it is unpaid but never lands on this board', !(await onBoard(cash.id)));
      check('it was visible to staff all along', (await deliveryOrderService.listOpenOnline()).some((x: any) => x.id === cash.id));
      await expectThrows('and it cannot be staged', 409, () =>
        abandonedCheckoutService.setStage(cash.id, { stage: 'CONTACTED' }, MANAGER)
      );
    }
  });

  // Best-effort cleanup.
  for (const col of ['delivery_orders', 'delivery_order_status_history', 'products', 'customers', 'coupons', 'settings', 'audit_logs']) {
    const docs = await appDb().collection(`tenants/${TENANT}/${col}`).get();
    await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
  }

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
