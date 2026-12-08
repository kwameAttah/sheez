#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: an online order accepted into the POS register
 * is served like a walk-in sale — the cashier can change the line-up — and the
 * money still lands correctly.
 *
 * This is the "operate an online order like an offline one" change. The register
 * charges through `settleOnlineOrder`, NOT `/pos/sales`, because that is the
 * only path that links the sale to the order (`settledSaleId`), which is what
 * keeps revenue counted once and stock decremented once.
 *
 * Pins settleOnlineOrder():
 *   - NO items sent → settles verbatim, at exactly the quoted totals (unchanged)
 *   - items sent → re-priced HERE, never from a client price:
 *       • a product that was on the order keeps the price the customer was
 *         quoted, even after the catalog price moves
 *       • a product added at the counter is priced from the live catalog
 *   - the order's tax rate, delivery fee and coupon ride along; the coupon is
 *     preserved (already redeemed) and capped so a total can't go negative
 *   - stock decrements the SOLD quantities, exactly once, and the order is
 *     linked + closed
 *   - PREPAID orders credit only the GOODS portion of what was charged (never
 *     the platform's online processing fee), collect just the balance, need no
 *     payment info when nothing is due, and 409 rather than settle below what
 *     the customer already paid (that needs a refund)
 *   - the cash drawer is never credited with money that went to Paystack
 *   - garbage item lists (duplicate product, zero quantity, unknown/inactive
 *     product) are refused, and a settled order can't be settled twice
 *   - the same dish ordered twice with different options: the register sends
 *     one line per ORDER line (`orderItemId`), and each keeps its own options,
 *     note and quoted price through an edit; stock is checked and moved once
 *     per product, for both lines (an untouched order too)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-online-order-settle-edit.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { posService } from '../src/services/pos.service.js';
import {
  PaymentMethod,
  OrderChannel,
  DeliveryOrderStatus,
  OrderType,
} from '../src/constants/enums.js';

const TENANT = 'test-online-order-settle-edit';
const CUSTOMER = 'cust-1';
const SHAWARMA = 'prod-shawarma';
const COKE = 'prod-coke';
const RETIRED = 'prod-retired';
const ZONE = 'zone-1';
const COUPON = 'coupon-1';
const USER = 'cashier-1';
const EXTRAS = 'grp-extras';
const EXTRA_CHICKEN = 'mod-extra-chicken';
const EXTRA_CENTS = 1500;

// 5% tax, ₵5.00 delivery fee — so an edit has something to carry.
const TAX_RATE = 5;
const DELIVERY_FEE_CENTS = 500;
const SHAWARMA_CENTS = 4000;
const COKE_CENTS = 800;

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

const orderDoc = async (id: string) =>
  (await root().collection('delivery_orders').doc(id).get()).data() as Record<string, any>;

const stockOf = async (productId: string) =>
  ((await root().collection('products').doc(productId).get()).data() as { quantity: number })
    .quantity;

const salePayments = async (saleId: string) =>
  (await root().collection('sales').doc(saleId).collection('payments').get()).docs.map(
    (d) => d.data() as { paymentMethod: PaymentMethod; amountCents: number; changeCents: number }
  );

const saleItems = async (saleId: string) =>
  (await root().collection('sales').doc(saleId).collection('items').get()).docs
    .map((d) => d.data() as { productId: string; quantity: number; unitPriceCents: number })
    .sort((a, b) => a.productId.localeCompare(b.productId));

type FullSaleItem = {
  productId: string;
  quantity: number;
  unitPriceCents: number;
  modifiers: Array<{ modifierName: string }> | null;
  notes: string | null;
};
const saleItemsFull = async (saleId: string) =>
  (await root().collection('sales').doc(saleId).collection('items').get()).docs.map(
    (d) => d.data() as FullSaleItem
  );

const stockMoves = async (receiptNumber: string) =>
  (await root().collection('stock_adjustments').where('reference', '==', receiptNumber).get()).docs
    .map((d) => d.data() as { productId: string; quantity: number });

function product(name: string, sellingPriceCents: number, over: Record<string, unknown> = {}) {
  return {
    name,
    sku: name.toUpperCase().slice(0, 3),
    isActive: true,
    giftOnly: false,
    sellingPriceCents,
    costPriceCents: 0,
    quantity: 100,
    minStock: 0,
    trackStock: true,
    categoryId: null,
    categoryName: null,
    categoryColor: null,
    image: null,
    createdAt: FieldValue.serverTimestamp(),
    ...over,
  };
}

async function seedFixtures() {
  await root()
    .collection('settings')
    .doc('store')
    .set({
      taxEnabled: true,
      taxRate: TAX_RATE,
      modifiersEnabled: false,
      currency: 'GHS',
      stockTrackingEnabled: true,
      // settings.service's DTO dereferences this — a settings doc without it
      // makes every downstream read (e.g. ingredient consumption) throw.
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
  await root().collection('products').doc(SHAWARMA).set(product('Shawarma', SHAWARMA_CENTS));
  await root().collection('products').doc(COKE).set(product('Coke', COKE_CENTS));
  await root()
    .collection('products')
    .doc(RETIRED)
    .set(product('Retired dish', 1000, { isActive: false }));
  await root()
    .collection('modifier_groups')
    .doc(EXTRAS)
    .set({
      name: 'Extras',
      modifiers: [
        { id: EXTRA_CHICKEN, name: 'Extra chicken', priceAdjustmentCents: EXTRA_CENTS, isActive: true },
      ],
      createdAt: FieldValue.serverTimestamp(),
    });
  await root().collection('delivery_zones').doc(ZONE).set({
    name: 'Osu',
    deliveryFeeCents: DELIVERY_FEE_CENTS,
    minOrderAmountCents: 0,
    isActive: true,
    createdAt: FieldValue.serverTimestamp(),
  });
  await root()
    .collection('coupons')
    .doc(COUPON)
    .set({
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

/** A public/online order for 1× Shawarma, delivered (so it carries a fee). */
function makeOrder(over: Record<string, unknown> = {}) {
  return deliveryOrderService.create({
    customerId: CUSTOMER,
    deliveryAddress: '12 Oxford Street',
    deliveryZoneId: ZONE,
    channel: OrderChannel.ONLINE,
    paymentMethod: PaymentMethod.CASH,
    items: [{ productId: SHAWARMA, quantity: 1 }],
    takenById: 'PUBLIC',
    ...over,
  } as any);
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

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await seedFixtures();

    // 1× Shawarma ₵40 + 5% tax ₵2 + ₵5 delivery = ₵47.00
    const QUOTED_TOTAL_CENTS = SHAWARMA_CENTS + 200 + DELIVERY_FEE_CENTS;

    // ------------------------------------------------ verbatim (unchanged path)
    console.log('\n== An untouched order settles at exactly the quoted total ==');
    {
      const order = await makeOrder();
      eq('the order is quoted at ₵47.00', Math.round(order.total * 100), QUOTED_TOTAL_CENTS);

      const before = await stockOf(SHAWARMA);
      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 50,
        orderType: OrderType.DELIVERY,
      });

      eq('the sale charges the quoted total', Math.round(sale.total * 100), QUOTED_TOTAL_CENTS);
      eq('change is computed off the tender', Math.round(sale.change * 100), 5000 - QUOTED_TOTAL_CENTS);
      eq('stock moves by the ordered quantity', await stockOf(SHAWARMA), before - 1);

      const doc = await orderDoc(order.id);
      eq('the order is linked to the sale', doc.settledSaleId, sale.id);
      eq('the order is closed', doc.status, DeliveryOrderStatus.DELIVERED);
      eq('it is not flagged as edited', doc.editedAtRegister, false);

      await expectThrows('a settled order cannot be settled twice', 409, () =>
        posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 50,
        })
      );
    }

    // ------------------------------------------------------------ cashier edits
    console.log('\n== The cashier adds a drink at the counter ==');
    {
      const order = await makeOrder();
      // The menu moves AFTER the customer ordered: they still pay ₵40.
      await root().collection('products').doc(SHAWARMA).update({ sellingPriceCents: 4500 });

      const cokeBefore = await stockOf(COKE);
      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        items: [
          { productId: SHAWARMA, quantity: 1 },
          { productId: COKE, quantity: 1 },
        ],
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 100,
        orderType: OrderType.DELIVERY,
      });

      const goodsCents = SHAWARMA_CENTS + COKE_CENTS; // 4800
      const expectedCents = goodsCents + Math.round((goodsCents * TAX_RATE) / 100) + DELIVERY_FEE_CENTS;
      eq('the total re-prices the goods', Math.round(sale.subtotal * 100), goodsCents);
      eq('tax follows the order’s own rate', Math.round(sale.tax * 100), 240);
      eq('the delivery fee is carried', Math.round(sale.total * 100), expectedCents);

      const lines = await saleItems(sale.id);
      eq('the ordered dish keeps its QUOTED price', lines[1]?.unitPriceCents, SHAWARMA_CENTS);
      eq('the added drink is priced from the live catalog', lines[0]?.unitPriceCents, COKE_CENTS);
      eq('the added drink moves stock too', await stockOf(COKE), cokeBefore - 1);

      const doc = await orderDoc(order.id);
      eq('the order records that it was edited', doc.editedAtRegister, true);
      eq('the order keeps what the customer ASKED for', Math.round(doc.subtotalCents), SHAWARMA_CENTS);
      eq('…and records what was charged', doc.settledTotalCents, expectedCents);

      await root().collection('products').doc(SHAWARMA).update({ sellingPriceCents: SHAWARMA_CENTS });
    }

    console.log('\n== Reducing an order only charges for what is left ==');
    {
      const order = await makeOrder({ items: [{ productId: SHAWARMA, quantity: 3 }] });
      const before = await stockOf(SHAWARMA);

      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        items: [{ productId: SHAWARMA, quantity: 1 }],
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 47,
      });

      eq('the sale drops to one dish', Math.round(sale.subtotal * 100), SHAWARMA_CENTS);
      eq('stock moves by the SOLD quantity, not the ordered one', await stockOf(SHAWARMA), before - 1);
      const moves = await stockMoves(sale.receiptNumber);
      eq('exactly one stock movement is recorded', moves.length, 1);
      eq('…for the sold quantity', moves[0]?.quantity, -1);
    }

    console.log('\n== A coupon is preserved, and capped so a total can’t go negative ==');
    {
      const order = await makeOrder({ couponCode: 'SAVE10' }); // ₵10 off
      // Strip it down to a ₵8 drink: the ₵10 coupon must not overshoot.
      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        items: [{ productId: COKE, quantity: 1 }],
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 10,
      });

      // goods ₵8 + fee ₵5 = ₵13 gross, coupon capped at ₵10 → ₵3.00 + ₵0 tax
      // (the coupon relief covers the whole ₵8 of goods).
      eq('the coupon is capped at the bill', Math.round(sale.total * 100), 300);
      check('the total never goes below zero', sale.total >= 0);
    }

    // ------------------------------------------ one dish, two sets of options
    /** 1× plain Shawarma + 1× Shawarma with extra chicken and a note. */
    const twoShawarmas = async () => {
      const order = await makeOrder({
        items: [
          { productId: SHAWARMA, quantity: 1 },
          {
            productId: SHAWARMA,
            quantity: 1,
            notes: 'No pepper',
            modifiers: [{ groupId: EXTRAS, modifierId: EXTRA_CHICKEN }],
          },
        ],
      });
      const items = order.items as Array<{ id: string; modifiers: unknown[] | null; unitPrice: number }>;
      const plain = items.find((i) => !i.modifiers?.length)!;
      const extra = items.find((i) => !!i.modifiers?.length)!;
      return { order, plain, extra };
    };

    console.log('\n== The same dish twice with different options keeps each line ==');
    {
      const { order, plain, extra } = await twoShawarmas();
      eq('the order quotes the extra', Math.round(extra.unitPrice * 100), SHAWARMA_CENTS + EXTRA_CENTS);

      const before = await stockOf(SHAWARMA);
      const cokeBefore = await stockOf(COKE);
      // The customer wants one more with chicken, and a drink.
      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        items: [
          { orderItemId: plain.id, productId: SHAWARMA, quantity: 1 },
          { orderItemId: extra.id, productId: SHAWARMA, quantity: 2 },
          { productId: COKE, quantity: 1 },
        ],
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 200,
        orderType: OrderType.DELIVERY,
      });

      const goodsCents = SHAWARMA_CENTS + 2 * (SHAWARMA_CENTS + EXTRA_CENTS) + COKE_CENTS;
      eq('each line keeps its own quoted price', Math.round(sale.subtotal * 100), goodsCents);

      const lines = await saleItemsFull(sale.id);
      const withChicken = lines.filter((l) => l.productId === SHAWARMA && !!l.modifiers?.length);
      const plainLines = lines.filter((l) => l.productId === SHAWARMA && !l.modifiers?.length);
      eq('the dish stays on two lines', withChicken.length + plainLines.length, 2);
      eq('the options stay on their line', withChicken[0]?.modifiers?.[0]?.modifierName, 'Extra chicken');
      eq('…at the quantity the cashier set', withChicken[0]?.quantity, 2);
      eq('…at its own quoted price', withChicken[0]?.unitPriceCents, SHAWARMA_CENTS + EXTRA_CENTS);
      eq('…with the customer’s note', withChicken[0]?.notes, 'No pepper');
      eq('the plain line stays plain', plainLines[0]?.unitPriceCents, SHAWARMA_CENTS);
      eq('…with no note', plainLines[0]?.notes ?? null, null);
      eq('an added drink has no options', lines.find((l) => l.productId === COKE)?.modifiers ?? null, null);

      eq('stock moves by BOTH lines of the dish', await stockOf(SHAWARMA), before - 3);
      eq('the added drink moves stock too', await stockOf(COKE), cokeBefore - 1);
      const moves = (await stockMoves(sale.receiptNumber)).filter((m) => m.productId === SHAWARMA);
      eq('one stock movement for the dish', moves.length, 1);
      eq('…for both lines together', moves[0]?.quantity, -3);
    }

    console.log('\n== Untouched, the same order moves stock for both lines ==');
    {
      const { order } = await twoShawarmas();
      const before = await stockOf(SHAWARMA);
      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 200,
        orderType: OrderType.DELIVERY,
      });

      eq(
        'the sale charges both quoted lines',
        Math.round(sale.subtotal * 100),
        2 * SHAWARMA_CENTS + EXTRA_CENTS
      );
      eq('stock moves by both lines', await stockOf(SHAWARMA), before - 2);
      const lines = await saleItemsFull(sale.id);
      eq(
        'the note reaches the sale',
        lines.find((l) => !!l.modifiers?.length)?.notes,
        'No pepper'
      );
    }

    console.log('\n== Two lines that each fit in stock but together do not are refused ==');
    {
      const { order, plain, extra } = await twoShawarmas();
      const saved = await stockOf(SHAWARMA);
      await root().collection('products').doc(SHAWARMA).update({ quantity: 2 });
      await expectThrows('the dish’s lines are checked against stock together', 400, () =>
        posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          items: [
            { orderItemId: plain.id, productId: SHAWARMA, quantity: 1 },
            { orderItemId: extra.id, productId: SHAWARMA, quantity: 2 },
          ],
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 200,
        })
      );
      eq('nothing was taken from stock', await stockOf(SHAWARMA), 2);
      await root().collection('products').doc(SHAWARMA).update({ quantity: saved });
    }

    console.log('\n== Order lines that are not this order’s are refused ==');
    {
      const { order, plain } = await twoShawarmas();
      const other = await twoShawarmas();
      const settle =
        (items: Array<{ orderItemId?: string; productId: string; quantity: number }>) => () =>
          posService.settleOnlineOrder({
            deliveryOrderId: order.id,
            userId: USER,
            items,
            paymentMethod: PaymentMethod.CASH,
            amountPaid: 200,
          });

      await expectThrows(
        'the same order line twice',
        400,
        settle([
          { orderItemId: plain.id, productId: SHAWARMA, quantity: 1 },
          { orderItemId: plain.id, productId: SHAWARMA, quantity: 1 },
        ])
      );
      await expectThrows(
        'a line from another order',
        400,
        settle([{ orderItemId: other.plain.id, productId: SHAWARMA, quantity: 1 }])
      );
      const doc = await orderDoc(order.id);
      eq('none of that settled the order', doc.settledSaleId ?? null, null);
    }

    // --------------------------------------------------------- prepaid (online)
    console.log('\n== A prepaid order needs no payment info and credits itself ==');
    {
      const order = await makeOrder();
      await markPrepaid(order.id, QUOTED_TOTAL_CENTS);

      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        orderType: OrderType.DELIVERY,
      });

      eq('a sale + receipt is produced', Math.round(sale.total * 100), QUOTED_TOTAL_CENTS);
      eq('nothing is owed', Math.round(sale.change * 100), 0);
      eq(
        'the online payment is recorded on the sale',
        Math.round(sale.amountPaid * 100),
        QUOTED_TOTAL_CENTS
      );

      const payments = await salePayments(sale.id);
      eq('one payment row, the online one', payments.length, 1);
      eq('…recorded as mobile money', payments[0]?.paymentMethod, PaymentMethod.MOBILE_MONEY);
      check(
        'the cash drawer is NOT credited with Paystack money',
        sale.paymentMethod !== PaymentMethod.CASH,
        `sale.paymentMethod = ${sale.paymentMethod}`
      );
    }

    console.log('\n== A prepaid customer adding an item pays only the balance ==');
    {
      const order = await makeOrder();
      // Charged ₵47.30: ₵47.00 of goods + ₵0.30 platform processing fee.
      await markPrepaid(order.id, QUOTED_TOTAL_CENTS + 30);

      const goodsCents = SHAWARMA_CENTS + COKE_CENTS;
      const newTotalCents =
        goodsCents + Math.round((goodsCents * TAX_RATE) / 100) + DELIVERY_FEE_CENTS;
      const balanceCents = newTotalCents - QUOTED_TOTAL_CENTS;

      await expectThrows('underpaying the balance is refused', 400, () =>
        posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          items: [
            { productId: SHAWARMA, quantity: 1 },
            { productId: COKE, quantity: 1 },
          ],
          paymentMethod: PaymentMethod.CASH,
          // One pesewa short — proves the processing fee was NOT credited.
          amountPaid: (balanceCents - 1) / 100,
        })
      );

      const sale = await posService.settleOnlineOrder({
        deliveryOrderId: order.id,
        userId: USER,
        items: [
          { productId: SHAWARMA, quantity: 1 },
          { productId: COKE, quantity: 1 },
        ],
        paymentMethod: PaymentMethod.CASH,
        amountPaid: balanceCents / 100,
      });

      eq('the sale carries the full new total', Math.round(sale.total * 100), newTotalCents);
      const payments = await salePayments(sale.id);
      eq('both the online payment and the counter payment are recorded', payments.length, 2);
      eq(
        'the cashier only collected the balance',
        payments.find((p) => p.paymentMethod === PaymentMethod.CASH)?.amountCents,
        balanceCents
      );
      eq(
        'only the GOODS portion of the charge was credited',
        payments.find((p) => p.paymentMethod === PaymentMethod.MOBILE_MONEY)?.amountCents,
        QUOTED_TOTAL_CENTS
      );
    }

    console.log('\n== An edit below what was already paid needs a refund, not a settle ==');
    {
      const order = await makeOrder();
      await markPrepaid(order.id, QUOTED_TOTAL_CENTS);

      await expectThrows('settling below the amount paid is refused', 409, () =>
        posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          items: [{ productId: COKE, quantity: 1 }],
        })
      );
      const doc = await orderDoc(order.id);
      eq('the order is untouched', doc.settledSaleId ?? null, null);
      eq('…and still open', doc.status, DeliveryOrderStatus.PENDING);
    }

    // ------------------------------------------------------------ bad item lists
    console.log('\n== Garbage item lists are refused ==');
    {
      const order = await makeOrder();
      const settle = (items: Array<{ productId: string; quantity: number }>) => () =>
        posService.settleOnlineOrder({
          deliveryOrderId: order.id,
          userId: USER,
          items,
          paymentMethod: PaymentMethod.CASH,
          amountPaid: 100,
        });

      await expectThrows(
        'the same product twice',
        400,
        settle([
          { productId: COKE, quantity: 1 },
          { productId: COKE, quantity: 2 },
        ])
      );
      await expectThrows('a zero quantity', 400, settle([{ productId: COKE, quantity: 0 }]));
      await expectThrows(
        'a product that does not exist',
        400,
        settle([{ productId: 'nope', quantity: 1 }])
      );
      await expectThrows(
        'a product that is no longer on sale',
        400,
        settle([{ productId: RETIRED, quantity: 1 }])
      );
      const doc = await orderDoc(order.id);
      eq('none of that settled the order', doc.settledSaleId ?? null, null);
    }
  });

  // Best-effort cleanup.
  for (const col of ['delivery_orders', 'sales', 'stock_adjustments']) {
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
