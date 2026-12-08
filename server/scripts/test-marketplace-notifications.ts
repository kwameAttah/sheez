#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: a WhatsApp (Asetena) order is treated like an
 * order from our own online store — the shop can ring the customer, and the
 * customer hears about every step.
 *
 * Two things were wrong and this pins both fixes.
 *
 * **The shop could not call anybody.** Asetena identifies a customer by a
 * profile id, so every order was written with a sentinel `asetena:prof_…` in the
 * phone field and the literal name "WhatsApp customer" — which the POS then
 * offered a Call button for. Their spec has always had `customer.name` /
 * `customer.phone` (§8); we now require them, and a refusal is a SENTENCE the
 * agent can act on (an MCP `isError` reads as "the tool broke" and it retries).
 *
 * **The customer heard nothing.** `orderStatusChanged` was called from exactly
 * one place — `deliveryOrderService.update()` — and the kitchen display, the
 * register's settle and `completeOnline` all write the order document directly.
 * So the normal way an order is worked (cooked, then settled at the till)
 * notified the partner of NOTHING, and a customer on WhatsApp learned nothing
 * between placing the order and its delivery. Every writer now reports through
 * `notifyOrderStage`.
 *
 * Pinned here:
 *   - contact required; the claim is RELEASED so the corrected retry under the
 *     same externalId places the order once
 *   - a returning customer is recognised by profileId, and a legacy sentinel
 *     record is UPGRADED in place rather than split in two
 *   - the full storefront journey is pushed with a kitchen
 *     (PENDING → CONFIRMED → PREPARING → READY → DELIVERED), and the shorter
 *     honest one without (PENDING → CONFIRMED → DELIVERED) — a stage that does
 *     not apply is never invented
 *   - the receipt rides the closing push, in integer pesewas
 *   - a non-marketplace order pushes nothing at all
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-marketplace-notifications.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { marketplaceOrderService } from '../src/services/marketplace-order.service.js';
import { kdsService } from '../src/services/kds.service.js';
import { posService } from '../src/services/pos.service.js';
import { customerService } from '../src/services/customer.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import {
  PaymentMethod,
  OrderChannel,
  OrderType,
  KitchenStatus,
} from '../src/constants/enums.js';

// Two tenants: one with the kitchen display, one without. Their resolved flag
// maps are cached per tenant for 60s with no exported way to clear, so separate
// tenants is what keeps the two cases honest.
const KITCHEN_TENANT = 'test-mkt-notify';
const NO_KITCHEN_TENANT = 'test-mkt-notify-nokds';
const FEATURE_ID = 'feat-kitchen-orders';
const USER = 'cashier-1';
const SHAWARMA_CENTS = 4000;
const PROFILE = 'prof_eb4d7729';
const PHONE_SENT = '233201110001';
const PHONE_E164 = '+233201110001';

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
  check(name, actual === expected, `expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

const root = () => getTenantRoot();

// ── The partner's endpoint, captured ────────────────────────────────────────
//
// `notifyOrderStage` is fire-and-forget by design: it returns void and swallows
// everything. So the pushes are captured at the transport, and every assertion
// waits for the in-flight ones to land rather than assuming they already have.
interface Push {
  orderId: string;
  code?: string;
  status: string;
  receipt?: Record<string, any>;
}
const pushes: Push[] = [];
let inFlight = 0;

const realFetch = globalThis.fetch;
globalThis.fetch = (async (_url: any, init: any) => {
  inFlight++;
  try {
    pushes.push(JSON.parse(String(init?.body ?? '{}')));
    return { ok: true, status: 200 } as any;
  } finally {
    inFlight--;
  }
}) as typeof globalThis.fetch;

/** Let every fire-and-forget push settle before asserting on the list. */
async function settled(): Promise<Push[]> {
  for (let i = 0; i < 20 && inFlight > 0; i++) await new Promise((r) => setTimeout(r, 10));
  await new Promise((r) => setTimeout(r, 20));
  return pushes;
}

async function stagesFor(externalId: string): Promise<string[]> {
  return (await settled()).filter((p) => p.orderId === externalId).map((p) => p.status);
}

function resetPushes() {
  pushes.length = 0;
}

/**
 * A shop with one dish on the marketplace menu.
 *
 * Built through the services rather than by hand: the published menu is read
 * per CATEGORY, so a product written straight into Firestore with
 * `categoryId: null` is invisible to `place_order` and every order here would
 * be refused as "not selling one of those items".
 */
async function seedShop(tenantId: string) {
  return tenantStorage.run({ tenantId, tenantSlug: tenantId }, async () => {
    await settingsService.update({
      name: 'Test Kitchen',
      taxEnabled: false,
      // Delivery + pay-on-delivery ON: what a marketplace order needs.
      storefrontOrderTypes: { DELIVERY: true, PICKUP: true, DINE_IN: true },
    } as never);
    const mains = await categoryService.create({ name: 'Mains' });
    const shawarma = await productService.create({
      name: 'Shawarma',
      sellingPrice: SHAWARMA_CENTS / 100,
      categoryId: mains.id,
      trackStock: false,
    } as never);
    return shawarma.id;
  });
}

/** Publish the tenant to the marketplace so place_order can reach it. */
async function publish(tenantId: string, name: string) {
  await appDb().collection('tenants').doc(tenantId).set({
    name,
    slug: tenantId,
    status: 'ACTIVE',
    createdAt: FieldValue.serverTimestamp(),
  });
  await appDb().collection('tenant_marketplace').doc(tenantId).set({
    tenantId,
    isDiscoverable: true,
    deliveryFeePesewas: 0,
    hiddenProductIds: [],
    hiddenCategoryIds: [],
    updatedAt: FieldValue.serverTimestamp(),
  });
}

async function seedFeatureCatalog() {
  await appDb().collection('platform_features').doc(FEATURE_ID).set({
    key: 'kitchen_orders',
    name: 'Kitchen Display',
    group: 'POS',
    isDefault: true,
    sortOrder: 100,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  await appDb().collection('tenant_features').doc(`${NO_KITCHEN_TENANT}__${FEATURE_ID}`).set({
    tenantId: NO_KITCHEN_TENANT,
    platformFeatureId: FEATURE_ID,
    enabled: false,
    enabledBy: 'TEST',
    updatedAt: FieldValue.serverTimestamp(),
  });
}

const productIds = new Map<string, string>();

function order(tenantId: string, externalId: string, over: Record<string, unknown> = {}) {
  return marketplaceOrderService.place({
    externalId,
    vendorId: tenantId,
    code: `ASE-${externalId.slice(-4).toUpperCase()}`,
    source: 'asetena-whatsapp',
    customerProfileId: PROFILE,
    customerName: 'Ama Owusu',
    customerPhone: PHONE_SENT,
    items: [{ menuItemId: `${tenantId}:${productIds.get(tenantId)}`, quantity: 1 }],
    delivery: { label: 'Effia', area: 'effia', region: 'western', point: null, source: 'text' },
    ...over,
  } as any);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);
  // The push only fires when a partner is configured — this IS the switch.
  process.env.ASETENA_STATUS_WEBHOOK_URL = 'https://partner.test/webhooks/platform/sheez';
  process.env.ASETENA_MCP_TOKEN = 'test-token';

  await seedFeatureCatalog();
  await publish(KITCHEN_TENANT, 'Kitchen Shop');
  await publish(NO_KITCHEN_TENANT, 'Counter Shop');
  productIds.set(KITCHEN_TENANT, await seedShop(KITCHEN_TENANT));
  productIds.set(NO_KITCHEN_TENANT, await seedShop(NO_KITCHEN_TENANT));

  // ───────────────────────────────────── contact details are the price of entry
  console.log('\n== A rider needs a name and a number ==');
  {
    const noName = await order(KITCHEN_TENANT, 'ord-nc-1', { customerName: null });
    check('an order with no name is refused', !noName.accepted);
    check(
      '…with a sentence saying what to ask for',
      /name the rider should ask for/i.test(noName.error ?? ''),
      noName.error,
    );

    const placeholder = await order(KITCHEN_TENANT, 'ord-nc-2', {
      customerName: 'WhatsApp customer',
    });
    check('the old placeholder name is not a name', !placeholder.accepted);

    const emojiName = await order(KITCHEN_TENANT, 'ord-nc-3', { customerName: '🙂🙂' });
    check('nor is a display handle with no letters in it', !emojiName.accepted);

    const noPhone = await order(KITCHEN_TENANT, 'ord-nc-4', { customerPhone: null });
    check('an order with no phone is refused', !noPhone.accepted);
    check(
      '…and says to send the number',
      /phone number/i.test(noPhone.error ?? ''),
      noPhone.error,
    );

    const badPhone = await order(KITCHEN_TENANT, 'ord-nc-5', { customerPhone: '12' });
    check('an unparseable number is refused too', !badPhone.accepted);

    // The whole point of refusing rather than accepting-and-coping.
    const sentinel = await order(KITCHEN_TENANT, 'ord-nc-6', {
      customerPhone: `asetena:${PROFILE}`,
    });
    check('the old sentinel is not accepted as a phone number', !sentinel.accepted);

    check('no refused order pushed anything', (await settled()).length === 0);
  }

  console.log('\n== A refusal releases the id, so the fixed retry works ==');
  {
    const first = await order(KITCHEN_TENANT, 'ord-retry', { customerPhone: null });
    check('refused the first time', !first.accepted);
    const second = await order(KITCHEN_TENANT, 'ord-retry');
    check('the SAME externalId then places the order', second.accepted, second.error);
    check('and is not reported as a duplicate', !second.duplicate);
  }

  // ─────────────────────────────────────────── the customer record is callable
  console.log('\n== The shop can actually ring the customer ==');
  resetPushes();
  await tenantStorage.run({ tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT }, async () => {
    const placed = await order(KITCHEN_TENANT, 'ord-contact');
    check('order accepted', placed.accepted, placed.error);
    const doc = (
      await root().collection('delivery_orders').doc(placed.order!.orderId).get()
    ).data() as any;
    eq('the order carries a dialable number', doc.customerPhone, PHONE_E164);
    eq('and the real name', doc.customerName, 'Ama Owusu');

    // Repeat business lands on ONE record — that is what the profile id is for.
    const again = await order(KITCHEN_TENANT, 'ord-contact-2');
    const doc2 = (
      await root().collection('delivery_orders').doc(again.order!.orderId).get()
    ).data() as any;
    eq('a returning customer keeps the same record', doc2.customerId, doc.customerId);
  });

  console.log('\n== A legacy sentinel record is upgraded, never split ==');
  await tenantStorage.run({ tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT }, async () => {
    // Exactly what a pre-change order wrote: sentinel phone, placeholder name,
    // and — crucially — a history the customer must not lose.
    const legacy = await customerService.create({
      name: 'WhatsApp customer',
      phone: 'asetena:prof_legacy',
    } as any);
    await root().collection('customers').doc(legacy.id).update({
      marketplaceProfileId: 'prof_legacy',
      totalOrders: 7,
    });

    const placed = await order(KITCHEN_TENANT, 'ord-legacy', {
      customerProfileId: 'prof_legacy',
      customerName: 'Kwame Mensah',
      customerPhone: '0244000111',
    });
    check('order accepted', placed.accepted, placed.error);
    const doc = (
      await root().collection('delivery_orders').doc(placed.order!.orderId).get()
    ).data() as any;
    eq('the SAME customer record is reused', doc.customerId, legacy.id);

    const after = (await root().collection('customers').doc(legacy.id).get()).data() as any;
    eq('its sentinel phone is replaced', after.phone, '+233244000111');
    eq('its placeholder name is replaced', after.name, 'Kwame Mensah');
    eq('and its history is intact', after.totalOrders, 7);
  });

  // ─────────────────────────────────────────────── the journey, kitchen shop
  console.log('\n== With a kitchen, the customer hears every step ==');
  resetPushes();
  await tenantStorage.run({ tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT }, async () => {
    const placed = await order(KITCHEN_TENANT, 'ord-journey');
    const id = placed.order!.orderId;
    eq('placing tells them we have it', (await stagesFor('ord-journey')).join(','), 'PENDING');
    check('and quotes the code they can repeat back', !!(await settled())[0]?.code);

    await deliveryOrderService.acceptOnline(id, USER);
    await kdsService.updateStatus(id, KitchenStatus.PREPARING, 'online');
    await kdsService.updateStatus(id, KitchenStatus.READY, 'online');
    await posService.settleOnlineOrder({
      deliveryOrderId: id,
      userId: USER,
      paymentMethod: PaymentMethod.CASH,
      amountPaid: 50,
      orderType: OrderType.DELIVERY,
    });

    eq(
      'the whole storefront journey is reported',
      (await stagesFor('ord-journey')).join(' → '),
      'PENDING → CONFIRMED → PREPARING → READY → DELIVERED',
    );

    // Accepting is what a re-focused tab does; it must not re-announce.
    const before = (await stagesFor('ord-journey')).length;
    await deliveryOrderService.acceptOnline(id, USER).catch(() => {});
    eq('accepting again says nothing', (await stagesFor('ord-journey')).length, before);
  });

  console.log('\n== …and is told what they paid ==');
  {
    const closing = (await settled()).filter(
      (p) => p.orderId === 'ord-journey' && p.status === 'DELIVERED',
    )[0];
    check('the closing push carries a receipt', !!closing?.receipt);
    const r = closing!.receipt!;
    check('with the POS receipt number', /^RCP-/.test(String(r.receiptNumber)));
    eq('the goods total, in integer pesewas', r.totalPesewas, SHAWARMA_CENTS);
    eq('the tender', r.amountPaidPesewas, 5000);
    eq('the change', r.changePesewas, 5000 - SHAWARMA_CENTS);
    eq('one line', r.lines.length, 1);
    eq('named as the customer ordered it', r.lines[0].name, 'Shawarma');
    check(
      'every money field is a whole number of pesewas',
      [r.subtotalPesewas, r.taxPesewas, r.totalPesewas, r.amountPaidPesewas, r.changePesewas]
        .every((v: number) => Number.isInteger(v)),
    );
  }

  // ───────────────────────────────────────────── the journey, counter shop
  console.log('\n== Without a kitchen, only the steps that happened ==');
  resetPushes();
  await tenantStorage.run(
    { tenantId: NO_KITCHEN_TENANT, tenantSlug: NO_KITCHEN_TENANT },
    async () => {
      const placed = await order(NO_KITCHEN_TENANT, 'ord-counter');
      const id = placed.order!.orderId;
      await deliveryOrderService.acceptOnline(id, USER);
      await posService.settleOnlineOrder({
        deliveryOrderId: id,
        userId: USER,
        paymentMethod: PaymentMethod.CASH,
        amountPaid: 40,
        orderType: OrderType.DELIVERY,
      });
      eq(
        'no invented "being prepared" for a shop with no kitchen',
        (await stagesFor('ord-counter')).join(' → '),
        'PENDING → CONFIRMED → DELIVERED',
      );
    },
  );

  console.log('\n== A cancellation is reported too ==');
  resetPushes();
  await tenantStorage.run({ tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT }, async () => {
    const placed = await order(KITCHEN_TENANT, 'ord-cancel');
    await deliveryOrderService.cancel(placed.order!.orderId, 'Shop closed', USER);
    check(
      'the customer is not left waiting on food nobody is making',
      (await stagesFor('ord-cancel')).includes('CANCELLED'),
    );
  });

  console.log('\n== An ordinary storefront order pushes nothing ==');
  resetPushes();
  await tenantStorage.run({ tenantId: KITCHEN_TENANT, tenantSlug: KITCHEN_TENANT }, async () => {
    const customer = await customerService.findOrCreateByPhone({
      phone: '0555000222',
      name: 'Walk-in Wendy',
    });
    const own = await deliveryOrderService.create({
      customerId: customer.id,
      deliveryAddress: '12 Oxford Street',
      channel: OrderChannel.ONLINE,
      paymentMethod: PaymentMethod.CASH,
      items: [{ productId: productIds.get(KITCHEN_TENANT)!, quantity: 1 }],
      takenById: 'PUBLIC',
    } as any);
    await deliveryOrderService.acceptOnline(own.id, USER);
    await kdsService.updateStatus(own.id, KitchenStatus.PREPARING, 'online');
    check('nothing is sent about an order no partner placed', (await settled()).length === 0);
  });

  // Best-effort cleanup.
  globalThis.fetch = realFetch;
  for (const tenant of [KITCHEN_TENANT, NO_KITCHEN_TENANT]) {
    for (const col of ['delivery_orders', 'sales', 'stock_adjustments', 'customers', 'external_orders']) {
      const docs = await appDb().collection(`tenants/${tenant}/${col}`).get();
      await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
    }
    await appDb().collection('tenant_marketplace').doc(tenant).delete().catch(() => {});
  }
  await appDb().collection('platform_features').doc(FEATURE_ID).delete().catch(() => {});

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
