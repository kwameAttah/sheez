#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the ASETENA MARKETPLACE gate.
 *
 * The whole feature rests on one sentence: a store is not on the marketplace
 * until platform staff put it there, and neither is any dish they held back.
 * Everything below exists because getting one of these wrong publishes a real
 * shop — its menu, its prices, its ability to be ordered from by a stranger on
 * WhatsApp — that nobody agreed to publish.
 *
 * Pins:
 *   - DEFAULT OFF with NO BACKFILL: a store that has never been touched is
 *     invisible, and so is one whose config doc exists without the field
 *   - both Asetena surfaces answer identically (the MCP gate and the public
 *     consumer directory read the SAME function)
 *   - a suspended store drops off the marketplace with no second switch
 *   - the platform's own tenant can never be a vendor
 *   - hiding a dish removes it from search AND makes it unorderable by id
 *   - hiding a category takes its items with it
 *   - hiding is per-marketplace: the shop's own storefront menu is unchanged
 *   - a store's own rules still win (delivery switched off refuses the order)
 *   - place_order is idempotent: the same externalId twice = ONE order
 *   - a marketplace order is an ordinary ONLINE order — it appears in the
 *     cashier's Online Orders tab
 *   - money stays integer pesewas end to end
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-marketplace-discoverability.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { branchService } from '../src/services/branch.service.js';
import { buildCategorizedMenu } from '../src/services/public-menu.util.js';
import { marketplaceService, marketplaceItemId } from '../src/services/marketplace.service.js';
import { marketplaceOrderService } from '../src/services/marketplace-order.service.js';
import { dishTagsFor, matchesDishQuery } from '../src/lib/dish-tags.js';
import { PLATFORM_TENANT_ID } from '../src/lib/platform-tenant.js';

const SHOP = 'test-marketplace-shop';
const OTHER = 'test-marketplace-other';
const STAFF = 'staff-uid-1';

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

async function seedTenant(id: string, name: string, status = 'ACTIVE', isPlatform = false) {
  await appDb()
    .collection('tenants')
    .doc(id)
    .set(
      {
        name,
        slug: id,
        status,
        ...(isPlatform ? { isPlatform: true } : {}),
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
}

/** A shop with a small menu, ready to be published. */
async function seedMenu(tenantId: string) {
  return tenantStorage.run({ tenantId, tenantSlug: tenantId }, async () => {
    await settingsService.update({
      name: 'Test Kitchen',
      // Delivery + pay-on-delivery ON: that is what a marketplace order needs.
      storefrontOrderTypes: { DELIVERY: true, PICKUP: true, DINE_IN: true },
    } as never);

    const mains = await categoryService.create({ name: 'Mains' });
    const catering = await categoryService.create({ name: 'Catering' });

    const banku = await productService.create({
      name: 'Banku with Grilled Tilapia',
      sellingPrice: 70,
      categoryId: mains.id,
      trackStock: false,
    } as never);
    const jollof = await productService.create({
      name: 'Party Jollof (Large)',
      sellingPrice: 45.5,
      categoryId: mains.id,
      trackStock: false,
    } as never);
    const tray = await productService.create({
      name: 'Catering Tray (50 people)',
      sellingPrice: 1200,
      categoryId: catering.id,
      trackStock: false,
    } as never);
    return { mains, catering, banku, jollof, tray };
  });
}

async function publishedIds() {
  return [...(await marketplaceService.listDiscoverableIds())];
}

async function run() {
  await seedTenant(SHOP, 'Test Kitchen');
  await seedTenant(OTHER, 'Other Shop');
  await seedTenant(PLATFORM_TENANT_ID, 'Sheez (platform)', 'ACTIVE', true);
  const seeded = await seedMenu(SHOP);

  // ---- Default OFF, with no backfill ------------------------------------
  check('a store nobody has touched is NOT discoverable', !(await marketplaceService.isDiscoverable(SHOP)));
  check('…and appears nowhere on the marketplace', !(await publishedIds()).includes(SHOP));
  check(
    'its console row still exists, so staff can find and publish it',
    (await marketplaceService.listForConsole()).stores.some((s) => s.tenantId === SHOP),
  );

  // A config doc that predates the field must read as OFF too — Firestore's
  // `==` never matches a missing field, which is the whole reason there is no
  // migration.
  await appDb().collection('tenant_marketplace').doc(OTHER).set({ area: 'Osu' });
  check(
    'a config doc WITHOUT the field is still off',
    !(await marketplaceService.isDiscoverable(OTHER)),
    'a legacy doc must never become discoverable by accident',
  );

  // ---- Publishing --------------------------------------------------------
  await marketplaceService.setConfig(
    SHOP,
    { isDiscoverable: true, area: 'Osu', city: 'Accra', lat: 5.556, lng: -0.1821, deliveryFeePesewas: 2000 },
    STAFF,
  );
  check('publishing makes it discoverable', await marketplaceService.isDiscoverable(SHOP));
  check('…and only it', JSON.stringify(await publishedIds()) === JSON.stringify([SHOP]));

  const listed = await marketplaceService.listDiscoverable();
  const vendor = marketplaceService.toVendorSummary(listed[0].tenant, listed[0].config);
  check('the vendor carries its coordinates', vendor.location?.lat === 5.556);
  check('money is integer pesewas', vendor.deliveryFeePesewas === 2000);
  check(
    'a missing fee is 0, never null',
    marketplaceService.toVendorSummary(listed[0].tenant, { ...listed[0].config, deliveryFeePesewas: null })
      .deliveryFeePesewas === 0,
  );

  // Flipping the toggle must not wipe the listing that was typed alongside it.
  await marketplaceService.setConfig(SHOP, { isDiscoverable: false }, STAFF);
  check('unpublishing hides it again', !(await marketplaceService.isDiscoverable(SHOP)));
  check('…without clobbering the listing', (await marketplaceService.getConfig(SHOP)).area === 'Osu');
  await marketplaceService.setConfig(SHOP, { isDiscoverable: true }, STAFF);

  // ---- Never a vendor ----------------------------------------------------
  let platformRejected = false;
  try {
    await marketplaceService.setConfig(PLATFORM_TENANT_ID, { isDiscoverable: true }, STAFF);
  } catch {
    platformRejected = true;
  }
  check('the platform tenant cannot be published', platformRejected);
  check(
    '…and is absent from the console list',
    !(await marketplaceService.listForConsole()).stores.some((s) => s.tenantId === PLATFORM_TENANT_ID),
  );

  // Suspension is the second condition, and it needs no marketplace action.
  await seedTenant(SHOP, 'Test Kitchen', 'SUSPENDED');
  check('a suspended store drops off the marketplace', !(await marketplaceService.isDiscoverable(SHOP)));
  check('…even though its flag is still on', (await marketplaceService.getConfig(SHOP)).isDiscoverable);
  await seedTenant(SHOP, 'Test Kitchen', 'ACTIVE');
  check('reactivating brings it back', await marketplaceService.isDiscoverable(SHOP));

  // ---- The menu ----------------------------------------------------------
  const menu = await marketplaceService.menuForVendor(SHOP, SHOP);
  check('the menu carries every dish', menu.items.length === 3, JSON.stringify(menu.items.map((i) => i.name)));
  const bankuItem = menu.items.find((i) => i.name.startsWith('Banku'))!;
  check('item ids are namespaced by store', bankuItem.id === marketplaceItemId(SHOP, seeded.banku.id));
  check('prices are integer pesewas', bankuItem.pricePesewas === 7000);
  check(
    'a decimal price converts exactly',
    menu.items.find((i) => i.name.startsWith('Party'))!.pricePesewas === 4550,
  );

  // Dish tagging is what makes any of this findable.
  check('a dish is tagged generically', bankuItem.dishTags.includes('banku'), JSON.stringify(bankuItem.dishTags));
  check('…not by its full name', !bankuItem.dishTags.includes('banku-with-grilled-tilapia'));
  check("a customer's own word matches", matchesDishQuery('banku', bankuItem.name, bankuItem.dishTags));
  check('…and so does a spelling variant', matchesDishQuery('wakye', 'Auntie Waakye', dishTagsFor('Auntie Waakye')));
  check('an unrelated dish does not match', !matchesDishQuery('sushi', bankuItem.name, bankuItem.dishTags));

  // ---- Holding a dish back ----------------------------------------------
  await marketplaceService.setConfig(SHOP, { hiddenProductIds: [seeded.tray.id] }, STAFF);
  const afterHide = await marketplaceService.menuForVendor(SHOP, SHOP);
  check('a hidden dish leaves the marketplace menu', !afterHide.items.some((i) => i.name.startsWith('Catering')));
  check('…and the others stay', afterHide.items.length === 2);

  const editor = await marketplaceService.menuEditorForVendor(SHOP, SHOP);
  check('the console still sees it, flagged', editor.items.find((i) => i.name.startsWith('Catering'))?.isHidden === true);

  // The shop's OWN storefront must be untouched — this is a marketplace
  // decision, not a catalogue edit.
  const storefront = await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, () =>
    buildCategorizedMenu(),
  );
  const storefrontNames = [
    ...storefront.categories.flatMap((c) => c.products.map((p: { name: string }) => p.name)),
    ...storefront.uncategorized.map((p: { name: string }) => p.name),
  ];
  check(
    "the shop's own storefront still sells it",
    storefrontNames.some((n) => n.startsWith('Catering')),
    JSON.stringify(storefrontNames),
  );

  // Hiding by id must also block ORDERING by id, or the protection is cosmetic.
  const blocked = await marketplaceService.resolveOrderableItems(SHOP, SHOP, [
    marketplaceItemId(SHOP, seeded.tray.id),
  ]);
  check('a hidden dish cannot be ordered by id', !!blocked.error);
  check('…with a sentence, not a code', (blocked.error ?? '').includes('not selling'));

  // A whole section goes in one move, and takes its items with it.
  await marketplaceService.setConfig(
    SHOP,
    { hiddenProductIds: [], hiddenCategoryIds: [seeded.mains.id] },
    STAFF,
  );
  const afterCat = await marketplaceService.menuForVendor(SHOP, SHOP);
  check('hiding a section hides its dishes', afterCat.items.length === 1, JSON.stringify(afterCat.items.map((i) => i.name)));
  check('…leaving the section that was not hidden', afterCat.items[0]?.name.startsWith('Catering') === true);
  // Sending a SHORTER list is how something comes back — there is no unhide call.
  await marketplaceService.setConfig(SHOP, { hiddenCategoryIds: [] }, STAFF);
  check('an emptied list puts everything back', (await marketplaceService.menuForVendor(SHOP, SHOP)).items.length === 3);

  // ---- Placing an order --------------------------------------------------
  //
  // Every order below carries a real name and number: a marketplace order is
  // refused without them (lib/marketplace-contact), and that check runs FIRST —
  // so an order left contact-less here would be refused for the wrong reason and
  // every "…is refused" assertion would pass vacuously.
  const order = await marketplaceOrderService.place({
    externalId: 'ord_test_0001',
    code: 'ASE-7QK2',
    vendorId: SHOP,
    customerProfileId: 'prof_abc',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.banku.id), quantity: 2, unitPricePesewas: 6500 }],
    deliveryNote: 'blue gate, ask for Ama',
    delivery: { label: 'Effia', area: 'effia', point: { lat: 4.9089, lng: -1.7717 } },
    totals: { totalPesewas: 13000 },
  });
  check('the order is accepted', order.accepted === true, order.error ?? '');

  // A partner that keyed on the READABLE vendor id is being reasonable — we
  // publish `id` and `slug` side by side. Refusing the slug produces "that
  // vendor is not taking orders right now" for a vendor that plainly is, which
  // costs a real customer their dinner (2026-08-11).
  const bySlug = await marketplaceService.getDiscoverableVendor(SHOP);
  check('a vendor resolves by doc id', bySlug?.tenant.id === SHOP);
  const viaSlug = await marketplaceOrderService.place({
    externalId: 'ord_test_slug',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: SHOP, // seeded tenants use the id as their slug, so also exercise it directly
    items: [{ menuItemId: seeded.banku.id, quantity: 1 }],
  });
  check(
    'a BARE product id (no vendor prefix) still resolves',
    viaSlug.accepted === true,
    viaSlug.error ?? '',
  );

  check(
    'the shop is paid ITS price, not the quoted one',
    order.order?.subtotalPesewas === 14000,
    JSON.stringify(order.order),
  );
  check('a stale quote is reported, not honoured', order.order?.priceChanged === true);
  check('the marketplace delivery fee lands on the order', order.order?.deliveryFeePesewas === 2000);
  check('…so the total is goods + delivery', order.order?.totalPesewas === 16000);

  // The point of the whole thing: it is an ordinary online order.
  const open = await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, () =>
    deliveryOrderService.listOpenOnline(),
  );
  check(
    'it sits in the POS Online Orders tab',
    open.some((o: { id: string }) => o.id === order.order?.orderId),
    JSON.stringify(open.map((o: { orderNumber: string }) => o.orderNumber)),
  );
  const placed = open.find((o: { id: string }) => o.id === order.order?.orderId) as
    | { channel: string; landmark: string | null; awaitingPayment: boolean; orderType: string }
    | undefined;
  check('…on the ONLINE channel', placed?.channel === 'ONLINE');
  check('…visible to staff immediately (not awaiting payment)', placed?.awaitingPayment === false);
  check('…as a delivery', placed?.orderType === 'DELIVERY');
  check("…carrying the customer's directions", placed?.landmark === 'blue gate, ask for Ama');

  // ---- The order must be RECOGNISABLE as a marketplace order later -------
  //
  // Everything that speaks to the partner after placement — the status push and
  // get_order_status — joins on these fields. They are stored FLAT
  // (externalOrderId / externalCode); `external` is only the shape of create()'s
  // input. Reading the wrong one type-checks, returns undefined forever, and
  // silently disables the push: exactly the bug found on 2026-08-11.
  const placedDoc = await appDb()
    .collection('tenants')
    .doc(SHOP)
    .collection('delivery_orders')
    .doc(order.order!.orderId)
    .get();
  const pd = placedDoc.data() as Record<string, unknown>;
  check('the order records the partner order id, flat', pd.externalOrderId === 'ord_test_0001');
  check('…and the short code the customer can quote', pd.externalCode === 'ASE-7QK2');
  check('…and where it came from', pd.externalSource === 'asetena-whatsapp');
  check(
    '…and NOT as a nested `external` object',
    pd.external === undefined,
    'anything reading cur.external would silently never fire',
  );

  // ---- A refusal must leave EVIDENCE ------------------------------------
  //
  // 2026-08-11: a real order was refused, Asetena's trace said "ok" (the
  // JSON-RPC call did succeed — only the business answer was no), the POS
  // stayed empty, and nothing on our side disagreed. The claim doc used to be
  // DELETED on refusal, erasing the only proof the partner had tried at all.
  const refusedOrder = await marketplaceOrderService.place({
    externalId: 'ord_test_refused',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    code: 'ASE-NOPE',
    vendorId: SHOP,
    items: [{ menuItemId: marketplaceItemId(SHOP, 'no-such-product'), quantity: 1 }],
  });
  check('an unknown item is refused', refusedOrder.accepted === false);
  const marker = await appDb()
    .collection('tenants')
    .doc(SHOP)
    .collection('external_orders')
    .doc('ord_test_refused')
    .get();
  check('…and the attempt is still on record', marker.exists, 'the refusal must not vanish');
  check('…with the reason', !!(marker.data() as { refusedReason?: string })?.refusedReason);
  check(
    '…and the id is free for a corrected retry',
    (marker.data() as { claimedAt?: unknown })?.claimedAt == null,
    'a refusal must not block the same order being fixed and resent',
  );

  // ---- Idempotency -------------------------------------------------------
  const retry = await marketplaceOrderService.place({
    externalId: 'ord_test_0001',
    vendorId: SHOP,
    customerProfileId: 'prof_abc',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.banku.id), quantity: 2 }],
  });
  check('a retry returns the ORIGINAL order', retry.order?.orderId === order.order?.orderId);
  check('…flagged as a duplicate', retry.duplicate === true);
  const openAfter = await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, () =>
    deliveryOrderService.listOpenOnline(),
  );
  check('…and does NOT cook the food twice', openAfter.length === open.length, `${openAfter.length} vs ${open.length}`);

  // ---- WHICH TILL does a WhatsApp order land on? ------------------------
  //
  // A marketplace order has no branch context — Asetena knows nothing about a
  // shop's tills — so it is stamped with the DEFAULT branch, exactly like a
  // public storefront order placed without a branch picker. That is fine until
  // a tenant turns multi-branch ON: `listOpenOnline` then filters to the
  // cashier's ACTIVE branch, and a cashier standing at any other till sees
  // nothing. Shawarma Joint (the first live marketplace store) runs three
  // branches, so this is not hypothetical.
  await appDb()
    .collection('tenants')
    .doc(SHOP)
    .collection('settings')
    .doc('branching')
    .set({ multiBranchEnabled: true, stockMode: 'SHARED', identityMode: 'CENTRAL', defaultBranchId: 'main' });
  // branchService caches the config for 30s per process — without this the
  // scope below is resolved from the stale single-branch value and the whole
  // check silently passes for the wrong reason.
  await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, async () =>
    branchService.invalidateConfigCache(),
  );
  await appDb().collection('tenants').doc(SHOP).collection('branches').doc('main').set({ name: 'Main', isActive: true });
  await appDb().collection('tenants').doc(SHOP).collection('branches').doc('branch-2').set({ name: 'Second Till', isActive: true });

  const mbOrder = await marketplaceOrderService.place({
    externalId: 'ord_test_branch',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: SHOP,
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.banku.id), quantity: 1 }],
  });
  check('a multi-branch store still accepts the order', mbOrder.accepted === true, mbOrder.error ?? '');

  const onMain = await tenantStorage.run(
    { tenantId: SHOP, tenantSlug: SHOP, branchId: 'main', branchIds: ['main'], allBranches: false },
    () => deliveryOrderService.listOpenOnline(),
  );
  check(
    'the MAIN till sees it',
    onMain.some((o: { id: string }) => o.id === mbOrder.order?.orderId),
  );

  const onOther = await tenantStorage.run(
    { tenantId: SHOP, tenantSlug: SHOP, branchId: 'branch-2', branchIds: ['branch-2'], allBranches: false },
    () => deliveryOrderService.listOpenOnline(),
  );
  check(
    'a cashier on ANOTHER till does NOT — WhatsApp orders go to the default branch',
    !onOther.some((o: { id: string }) => o.id === mbOrder.order?.orderId),
    'documented behaviour, not a bug — but it is why a multi-branch shop must staff the main till',
  );

  // Put it back so the rest of the run is single-branch as before.
  await appDb()
    .collection('tenants')
    .doc(SHOP)
    .collection('settings')
    .doc('branching')
    .set({ multiBranchEnabled: false, stockMode: 'SHARED', identityMode: 'CENTRAL', defaultBranchId: 'main' });
  await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, async () =>
    branchService.invalidateConfigCache(),
  );

  // ---- A partner's OWN vendor id must not lose the order -----------------
  //
  // Partners namespace vendors across platforms, so the id they send back is
  // often not the one we published — Asetena stores `sheez_<ourId>` and
  // sends that when it has no `externalId`. Judging item ownership by string
  // comparison against it rejected an order whose items were plainly ours
  // (2026-08-11, ASE-73HD: "Those items do not belong to that vendor").
  const foreignId = await marketplaceOrderService.place({
    externalId: 'ord_test_foreign_vendor_id',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: `someplatform_${SHOP}`,
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.jollof.id), quantity: 1 }],
  });
  check(
    "a foreign, prefixed vendor id still routes on the items' own store",
    foreignId.accepted === true,
    foreignId.error ?? '',
  );

  // The check itself must still bite when the items really are someone else's.
  const wrongStore = await marketplaceOrderService.place({
    externalId: 'ord_test_wrong_store',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: SHOP,
    items: [{ menuItemId: marketplaceItemId(OTHER, 'whatever'), quantity: 1 }],
  });
  check('…but items from a DIFFERENT store are still refused', wrongStore.accepted === false);

  // ---- The shop's own rules still win ------------------------------------
  await tenantStorage.run({ tenantId: SHOP, tenantSlug: SHOP }, () =>
    settingsService.update({
      storefrontOrderTypes: { DELIVERY: false, PICKUP: true, DINE_IN: true },
    } as never),
  );
  const refused = await marketplaceOrderService.place({
    externalId: 'ord_test_0002',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: SHOP,
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.banku.id), quantity: 1 }],
  });
  check('a shop with delivery switched off refuses the order', refused.accepted === false);
  check('…in words a customer can be told', (refused.error ?? '').toLowerCase().includes('delivery'), refused.error ?? '');

  // An unpublished store cannot be ordered from even with a valid item id.
  await marketplaceService.setConfig(SHOP, { isDiscoverable: false }, STAFF);
  const hidden = await marketplaceOrderService.place({
    externalId: 'ord_test_0003',
    customerName: 'Ama Owusu',
    customerPhone: '233201110001',
    vendorId: SHOP,
    items: [{ menuItemId: marketplaceItemId(SHOP, seeded.banku.id), quantity: 1 }],
  });
  check('an unpublished store cannot be ordered from', hidden.accepted === false);

  // ---- Bulk ---------------------------------------------------------------
  const bulk = await marketplaceService.bulkSetDiscoverable([SHOP, OTHER, PLATFORM_TENANT_ID], true, STAFF);
  check('bulk publishes the real stores', bulk.updated === 2, JSON.stringify(bulk));
  check('…and never the platform tenant', !(await publishedIds()).includes(PLATFORM_TENANT_ID));
  await marketplaceService.bulkSetDiscoverable([SHOP, OTHER], false, STAFF);
  check('bulk unpublish empties the marketplace', (await publishedIds()).length === 0);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nAsetena marketplace discoverability test\n');
  await run();
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
