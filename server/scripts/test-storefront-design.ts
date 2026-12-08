#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for switchable storefront layouts (Classic · Menu sections · List ·
 * Showcase) and browse-only mode:
 *   - an untouched tenant resolves to CLASSIC, takes orders, mirrors the POS
 *   - unknown / corrupt values fall back to those defaults
 *   - /branding carries the design; /menu carries `group` per category
 *   - featuredIds / customMenu are loaded only for the layout that shows them,
 *     and never contain a product that is not on sale
 *   - the custom menu round-trips, drops dead ids and empty menus
 *   - POST /orders is refused (403 STORE_BROWSE_ONLY) when takeOrders is off
 *   - the welcome screen is kept unless a store switches it off (publicShowWelcome)
 *   - Menu sections lists items as TILES unless the shop picks CARDS (itemStyle)
 *   - …and offers categories as CHIPS unless the shop picks CARDS (categoryStyle)
 *   - one product can be added to the custom menu without replacing the tree
 *     (the product form's "Add to my online menu"), once, at the end of a list
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-storefront-design.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import app from '../src/app.js';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { updateSettingsSchema } from '../src/routes/settings.routes.js';
import {
  storefrontDesignService,
  resolveDesign,
  filterCustomMenu,
  normalizeCustomMenu,
} from '../src/services/storefront-design.service.js';
import { AppError } from '../src/middleware/errorHandler.js';

const TENANT = 'design-shop';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  console.log(`  ${cond ? '✅' : '❌'} ${name} ${cond ? '' : detail}`);
  cond ? pass++ : fail++;
}

async function rejects(name: string, thunk: () => Promise<unknown>, re: RegExp, status = 400) {
  try {
    await thunk();
    check(name, false, `— expected a ${status}`);
  } catch (err) {
    check(name, err instanceof AppError && err.statusCode === status && re.test(err.message), (err as Error).message);
  }
}

const run = <T>(fn: () => Promise<T>) => tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, fn);

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }

  await appDb().collection('tenants').doc(TENANT).set({
    name: 'Design Shop',
    slug: TENANT,
    status: 'ACTIVE',
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });

  const seeded = await run(async () => {
    await settingsService.update({ name: 'Design Shop' } as never);
    const jollof = await categoryService.create({ name: 'Jollof', group: 'Rice dishes' } as never);
    const drinks = await categoryService.create({ name: 'Drinks' });
    const mk = (name: string, categoryId?: string) =>
      productService.create({ name, sellingPrice: 10, categoryId, trackStock: false } as never);
    const a = await mk('Jollof with chicken', jollof.id);
    const b = await mk('Malt', drinks.id);
    const c = await mk('Loose item');
    const dead = await mk('Discontinued', drinks.id);
    await productService.update(dead.id, { isActive: false } as never);
    return { a, b, c, dead, jollof };
  });

  console.log('\n== Defaults ==');
  await run(async () => {
    const d = await storefrontDesignService.get();
    check('untouched tenant → CLASSIC', d.layout === 'CLASSIC');
    check('untouched tenant takes orders', d.takeOrders === true);
    check('untouched tenant mirrors the POS', d.menuSource === 'POS');
    check('untouched tenant lists items as tiles', d.itemStyle === 'TILES');
    check('untouched tenant offers categories as chips', d.categoryStyle === 'CHIPS');
    check('no featured, no banner', d.showcase.featuredIds.length === 0 && d.showcase.bannerUrl === null);
  });
  const corrupt = resolveDesign({ layout: 'NEON', takeOrders: 'nope', menuSource: 7, itemStyle: 'GRID', categoryStyle: 9, showcase: 'x' });
  check('unknown layout → CLASSIC', corrupt.layout === 'CLASSIC');
  check('non-false takeOrders → true', corrupt.takeOrders === true);
  check('unknown menuSource → POS', corrupt.menuSource === 'POS');
  check('unknown itemStyle → TILES', corrupt.itemStyle === 'TILES');
  check('unknown categoryStyle → CHIPS', corrupt.categoryStyle === 'CHIPS');
  check('lowercase categoryStyle accepted on read', resolveDesign({ categoryStyle: 'cards' }).categoryStyle === 'CARDS');
  check('lowercase layout accepted on read', resolveDesign({ layout: 'showcase' }).layout === 'SHOWCASE');
  check('lowercase itemStyle accepted on read', resolveDesign({ itemStyle: 'cards' }).itemStyle === 'CARDS');

  console.log('\n== Validation ==');
  await run(async () => {
    await rejects('reject an unknown layout on save', () => storefrontDesignService.update({ layout: 'grid' }), /designs/);
    await rejects('reject an unknown item style on save', () => storefrontDesignService.update({ itemStyle: 'list' }), /tiles or cards/);
    await rejects('reject an unknown category style on save', () => storefrontDesignService.update({ categoryStyle: 'tabs' }), /chips or cards/);
    await rejects(
      'reject a headline over 80 chars',
      () => storefrontDesignService.update({ showcase: { headline: 'x'.repeat(81) } }),
      /headline/,
    );
    await rejects(
      'reject more than 24 featured',
      () => storefrontDesignService.update({ showcase: { featuredIds: Array.from({ length: 25 }, (_, i) => `p${i}`) } }),
      /24/,
    );
    await storefrontDesignService.update({ showcase: { bannerUrl: 'https://x.test/b.jpg', headline: '  Hello  ' } });
    await storefrontDesignService.update({ showcase: { featuredIds: ['a', 'a', 'b'] } });
    const d = await storefrontDesignService.get();
    check('saving featured keeps the banner (dotted paths)', d.showcase.bannerUrl === 'https://x.test/b.jpg');
    check('headline is trimmed', d.showcase.headline === 'Hello');
    check('featured ids are de-duplicated in order', d.showcase.featuredIds.join() === 'a,b');
  });
  await rejects('reject a main menu with no name', async () => normalizeCustomMenu([{ name: ' ' }]), /name/);
  await rejects(
    'reject more than 60 main menus',
    async () => normalizeCustomMenu(Array.from({ length: 61 }, (_, i) => ({ name: `m${i}` }))),
    /60/,
  );
  const minted = normalizeCustomMenu([{ id: 'dup', name: 'A' }, { id: 'dup', name: 'B', subs: [{ name: 'S' }] }]);
  check('duplicate ids are re-minted', minted[0].id !== minted[1].id && !!minted[1].subs[0].id);

  console.log('\n== Custom menu filtering ==');
  const filtered = filterCustomMenu(
    [
      { id: '1', name: 'Keep', imageUrl: null, productIds: ['live', 'gone'], subs: [{ id: 's', name: 'Empty', productIds: ['gone'] }] },
      { id: '2', name: 'Drop', imageUrl: null, productIds: ['gone'], subs: [] },
    ],
    new Set(['live']),
  );
  check('dead ids are dropped', filtered[0]?.productIds.join() === 'live');
  check('a sub-menu left empty is dropped', filtered[0]?.subs.length === 0);
  check('a main menu left empty is dropped', filtered.length === 1);

  const server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  const port = (server.address() as { port: number }).port;
  const get = async (p: string) => (await (await fetch(`http://127.0.0.1:${port}/api/public/${TENANT}${p}`)).json()) as any;

  console.log('\n== Public API ==');
  let branding = (await get('/branding')).data;
  check('/branding: layout CLASSIC by default', branding.layout === 'CLASSIC', JSON.stringify(branding.layout));
  check('/branding: takeOrders true by default', branding.takeOrders === true);
  check('/branding: showcase carries no featured ids', branding.showcase && !('featuredIds' in branding.showcase));
  let menu = (await get('/menu')).data;
  const jollofCat = menu.categories.find((c: any) => c.id === seeded.jollof.id);
  check('/menu: category carries its POS group', jollofCat?.group === 'Rice dishes', JSON.stringify(jollofCat));
  check('/menu: CLASSIC sends no featured / custom menu', menu.featuredIds.length === 0 && menu.customMenu.length === 0);
  check('/menu: no cost price leaks', !JSON.stringify(menu).includes('costPrice'));

  await run(async () => {
    await storefrontDesignService.update({
      layout: 'SHOWCASE',
      showcase: { featuredIds: [seeded.dead.id, seeded.b.id, 'nope', seeded.a.id] },
    });
  });
  menu = (await get('/menu')).data;
  check(
    '/menu: SHOWCASE featured = on-sale ids only, in the shop\'s order',
    menu.featuredIds.join() === [seeded.b.id, seeded.a.id].join(),
    JSON.stringify(menu.featuredIds),
  );
  check('/menu: SHOWCASE sends no custom menu', menu.customMenu.length === 0);

  await run(async () => {
    await storefrontDesignService.update({ layout: 'MENU', menuSource: 'CUSTOM' });
    await storefrontDesignService.saveMenu([
      { name: 'Lunch', productIds: [seeded.a.id, seeded.dead.id], subs: [{ name: 'Cold', productIds: [seeded.b.id] }] },
      { name: 'Ghost', productIds: [seeded.dead.id] },
    ]);
    const raw = await storefrontDesignService.getMenu();
    check('custom menu round-trips (admin sees raw ids)', raw.length === 2 && raw[0].productIds.includes(seeded.dead.id));
  });
  menu = (await get('/menu')).data;
  check('/menu: MENU+CUSTOM sends the filtered tree', menu.customMenu.length === 1 && menu.customMenu[0].name === 'Lunch');
  check('/menu: …with no dead ids', !JSON.stringify(menu.customMenu).includes(seeded.dead.id));
  check('/menu: MENU sends no featured row', menu.featuredIds.length === 0);
  branding = (await get('/branding')).data;
  check('/branding: layout MENU + source CUSTOM', branding.layout === 'MENU' && branding.menuSource === 'CUSTOM');
  check('/branding: items are tiles until the shop picks cards', branding.itemStyle === 'TILES');
  await run(() => storefrontDesignService.update({ itemStyle: 'cards' }));
  branding = (await get('/branding')).data;
  check('/branding: …and cards once it does', branding.itemStyle === 'CARDS');
  check('…without touching the layout or menu source', branding.layout === 'MENU' && branding.menuSource === 'CUSTOM');
  check('/branding: categories are chips until the shop picks cards', branding.categoryStyle === 'CHIPS');
  await run(() => storefrontDesignService.update({ categoryStyle: 'cards' }));
  branding = (await get('/branding')).data;
  check('/branding: …and cards once it does', branding.categoryStyle === 'CARDS');
  check('…leaving the item style alone', branding.itemStyle === 'CARDS');

  console.log('\n== List layout ==');
  await run(() => storefrontDesignService.update({ layout: 'list' }));
  branding = (await get('/branding')).data;
  check('/branding: layout LIST, the rest untouched', branding.layout === 'LIST' && branding.menuSource === 'CUSTOM');
  menu = (await get('/menu')).data;
  check('/menu: LIST+CUSTOM sends the filtered tree', menu.customMenu.length === 1 && menu.customMenu[0].name === 'Lunch');
  check(
    '/menu: LIST sends the featured ids (its Popular badge), on-sale only',
    menu.featuredIds.join() === [seeded.b.id, seeded.a.id].join(),
    JSON.stringify(menu.featuredIds),
  );
  await run(() => storefrontDesignService.update({ menuSource: 'POS' }));
  menu = (await get('/menu')).data;
  check('/menu: LIST on the POS menu sends no custom tree', menu.customMenu.length === 0);
  await run(() => storefrontDesignService.update({ layout: 'MENU', menuSource: 'CUSTOM' }));

  console.log('\n== Add one item (the product form) ==');
  await run(async () => {
    const [lunch] = await storefrontDesignService.getMenu();
    const cold = lunch.subs[0];
    const add = (subId?: string | null, productId = seeded.c.id, mainId = lunch.id) =>
      storefrontDesignService.addMenuItem({ productId, mainId, subId });
    let mains = await add(cold.id);
    check('lands at the END of the sub-menu', mains[0].subs[0].productIds.join() === [seeded.b.id, seeded.c.id].join());
    mains = await add(cold.id);
    check('adding it again changes nothing (no duplicate)', mains[0].subs[0].productIds.length === 2);
    mains = await add(null);
    check("…or at the end of a main menu's own items", mains[0].productIds.at(-1) === seeded.c.id);
    const stored = await storefrontDesignService.getMenu();
    check('…and is saved, the rest of the tree untouched', JSON.stringify(stored) === JSON.stringify(mains) && stored[1].name === 'Ghost');
    await rejects('unknown main menu → 404', () => add(null, seeded.c.id, 'nope'), /no longer on your online menu/, 404);
    await rejects('unknown sub-menu → 404', () => add('nope'), /no longer on your online menu/, 404);
    await rejects('unknown product → 404', () => add(cold.id, 'no-such-product'), /no longer exists/, 404);
    await storefrontDesignService.saveMenu([
      { name: 'Full', productIds: Array.from({ length: 300 }, (_, i) => `x${i}`) },
      ...stored,
    ]);
    const [full] = await storefrontDesignService.getMenu();
    await rejects('a full list → 400', () => add(null, seeded.c.id, full.id), /is full/);
    await storefrontDesignService.saveMenu(stored);
  });
  menu = (await get('/menu')).data;
  check(
    '/menu: the added item reaches customers, last in its list',
    menu.customMenu[0].subs[0].productIds.at(-1) === seeded.c.id,
    JSON.stringify(menu.customMenu[0]),
  );

  console.log('\n== Browse-only ==');
  const order = () =>
    fetch(`http://127.0.0.1:${port}/api/public/${TENANT}/orders`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        customer: { name: 'Ama', phone: '0244000000' },
        orderType: 'PICKUP',
        items: [{ productId: seeded.a.id, quantity: 1 }],
      }),
    });
  const before = await order();
  check('an order goes through while taking orders', before.status === 201 || before.status === 200, `${before.status} ${await before.text()}`);
  await run(() => storefrontDesignService.update({ takeOrders: false }));
  const after = await order();
  const body = (await after.json()) as any;
  check('browse-only refuses the order (403)', after.status === 403, String(after.status));
  check('…with a code the client can match', body.code === 'STORE_BROWSE_ONLY');
  check('…and a sentence a customer understands', /takes orders by phone/.test(body.message));

  await run(async () => {
    const stored = (await getTenantRoot().collection('settings').doc('storefront_design').get()).data();
    check('design lives in settings/storefront_design', stored?.takeOrders === false);
  });

  console.log('\n== Welcome screen ==');
  // Every store had a welcome screen before the toggle existed: a settings doc
  // without the field must keep it.
  await run(() =>
    getTenantRoot().collection('settings').doc('store').update({ publicShowWelcome: FieldValue.delete() }),
  );
  check('/features: a store that never chose keeps its welcome screen', (await get('/features')).data.welcome === true);
  check(
    'PUT /api/settings keeps publicShowWelcome (zod would strip an unlisted key)',
    updateSettingsSchema.parse({ publicShowWelcome: false }).publicShowWelcome === false,
  );
  await run(() => settingsService.update({ publicShowWelcome: false } as never));
  const off = (await get('/features')).data;
  check('/features: switched off → the store opens on its menu', off.welcome === false);
  check('…and ordering is untouched by it', off.ordering === true);
  await run(() => settingsService.update({ publicShowWelcome: true } as never));
  check('/features: switched back on → shown again', (await get('/features')).data.welcome === true);

  server.close();
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
