#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for media-delete reference cascade:
 * deleting a media file must null out every LIVE reference to its URL —
 *   - products.image
 *   - gift_packages.image
 *   - branches.logo
 *   - settings/store.logo + settings/store.storefrontBackgroundUrl
 * while leaving unrelated docs (a different URL, an already-null field) and
 * historical snapshots untouched.
 *
 * It also pins mediaService.usage(), which the delete confirm reads to warn
 * "this picture is on N products": it must report every place the cascade
 * clears (so the warning never under-states a delete), plus the storefront
 * banner and custom-menu tiles, which the cascade leaves pointing at a gone file.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-media-cascade-delete.ts'
 *
 * NOTE: mediaService.delete() also attempts a Cloud Storage delete. In the
 * emulator that call is best-effort (wrapped in try/catch) and uses
 * ignoreNotFound, so it is a harmless no-op against a fake object path.
 */

import { FieldValue } from 'firebase-admin/firestore';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { mediaService } from '../src/services/media.service.js';

const TENANT = 'test-media-cascade';
const URL = 'https://storage.googleapis.com/test-bucket/test-media-cascade%2Fimg.jpg';
const OTHER = 'https://storage.googleapis.com/test-bucket/test-media-cascade%2Fother.jpg';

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

function root() {
  return getTenantRoot();
}

/** Seed a media doc and return its id. */
async function seedMedia(id: string, url: string) {
  await root().collection('media').doc(id).set({
    filename: `test-media-cascade/${id}.jpg`,
    originalName: `${id}.jpg`,
    originalNameLower: `${id}.jpg`,
    url,
    mimeType: 'image/jpeg',
    size: 1234,
    alt: null,
    altLower: null,
    folder: '',
    uploadedById: 'tester',
    uploadedByName: 'Tester',
    createdAt: FieldValue.serverTimestamp(),
  });
}

async function field(collection: string, id: string, f: string): Promise<unknown> {
  const d = await root().collection(collection).doc(id).get();
  return d.exists ? (d.data() as Record<string, unknown>)[f] : undefined;
}

async function run() {
  // ---- Seed -------------------------------------------------------------
  await seedMedia('med-ref', URL);
  await seedMedia('med-other', OTHER);

  await root().collection('products').doc('p-ref').set({ name: 'Ref', image: URL });
  await root().collection('products').doc('p-other').set({ name: 'Other', image: OTHER });
  await root().collection('products').doc('p-null').set({ name: 'NoImg', image: null });
  await root().collection('gift_packages').doc('g-ref').set({ name: 'Gift', image: URL });
  await root().collection('branches').doc('b-ref').set({ name: 'Main', logo: URL });
  await root()
    .collection('settings')
    .doc('store')
    .set({ logo: URL, storefrontBackgroundUrl: URL, name: 'Store' });

  // Storefront settings docs hold pictures too. The cascade does NOT clear
  // these, but the usage check must still report them: the picture vanishes
  // from them all the same.
  await root()
    .collection('settings')
    .doc('storefront_design')
    .set({ showcase: { bannerUrl: URL } });
  await root()
    .collection('settings')
    .doc('storefront_menu')
    .set({
      mains: [
        { id: 'm-hampers', name: 'Hampers', imageUrl: URL, productIds: [], subs: [] },
        { id: 'm-food', name: 'Food', imageUrl: OTHER, productIds: [], subs: [] },
        { id: 'm-bare', name: 'Drinks', imageUrl: null, productIds: [], subs: [] },
      ],
    });

  // ---- Usage: what a delete WOULD take the picture off ------------------
  const usage = await mediaService.usage(['med-ref', 'med-other', 'no-such-media', 'med-ref']);
  const kinds = (id: string) => usage[id].map((p) => `${p.kind}:${p.id ?? '-'}`).sort();
  check(
    'usage(med-ref) lists every place it is shown',
    JSON.stringify(kinds('med-ref')) ===
      JSON.stringify(
        [
          'PRODUCT:p-ref',
          'GIFT_PACKAGE:g-ref',
          'BRANCH_LOGO:b-ref',
          'STORE_LOGO:-',
          'STOREFRONT_BACKGROUND:-',
          'SHOWCASE_BANNER:-',
          'MENU_TILE:m-hampers',
        ].sort()
      ),
    JSON.stringify(kinds('med-ref'))
  );
  check(
    'usage(med-other) lists only its own product and menu tile',
    JSON.stringify(kinds('med-other')) === JSON.stringify(['MENU_TILE:m-food', 'PRODUCT:p-other']),
    JSON.stringify(kinds('med-other'))
  );
  check('usage of a missing id is [] (already gone)', usage['no-such-media']?.length === 0);
  check('usage dedupes repeated ids', Object.keys(usage).length === 3);
  check(
    'usage names the product and the menu tile',
    usage['med-ref'].some((p) => p.kind === 'PRODUCT' && p.name === 'Ref') &&
      usage['med-ref'].some((p) => p.kind === 'MENU_TILE' && p.name === 'Hampers')
  );
  check(
    'usage lists the shop-wide places first',
    usage['med-ref'][0].kind === 'STORE_LOGO' && usage['med-ref'].at(-1)?.kind === 'BRANCH_LOGO'
  );

  // ---- Act: delete the media whose URL is referenced everywhere ---------
  await mediaService.delete('med-ref');

  // The warning and the delete must agree: every cleared-kind place that usage
  // reported is now empty. (Banner and menu tile are reported but not cleared.)
  const cleared: Record<string, [string, string]> = {
    PRODUCT: ['products', 'image'],
    GIFT_PACKAGE: ['gift_packages', 'image'],
    BRANCH_LOGO: ['branches', 'logo'],
  };
  let agree = true;
  for (const p of usage['med-ref']) {
    const loc = cleared[p.kind];
    if (loc && (await field(loc[0], p.id!, loc[1])) !== null) agree = false;
  }
  check('every product/gift/branch usage reported is what delete cleared', agree);

  // ---- Assert cascade cleared the matching references -------------------
  check('media doc removed', (await field('media', 'med-ref', 'url')) === undefined);
  check('products.image (match) → null', (await field('products', 'p-ref', 'image')) === null);
  check('gift_packages.image (match) → null', (await field('gift_packages', 'g-ref', 'image')) === null);
  check('branches.logo (match) → null', (await field('branches', 'b-ref', 'logo')) === null);
  check('settings.logo (match) → null', (await field('settings', 'store', 'logo')) === null);
  check(
    'settings.storefrontBackgroundUrl (match) → null',
    (await field('settings', 'store', 'storefrontBackgroundUrl')) === null
  );

  // ---- Assert unrelated docs were left untouched ------------------------
  check('products.image (different URL) untouched', (await field('products', 'p-other', 'image')) === OTHER);
  check('products.image (already null) untouched', (await field('products', 'p-null', 'image')) === null);
  check('media doc for other URL still present', (await field('media', 'med-other', 'url')) === OTHER);

  // ---- Act 2: deleting the other media flips its reference --------------
  await mediaService.delete('med-other');
  check('products.image (other, now deleted) → null', (await field('products', 'p-other', 'image')) === null);

  // ---- Edge: deleting media whose URL matches nothing must not throw ----
  await seedMedia('med-orphan', 'https://example.com/unreferenced.jpg');
  let threw = false;
  try {
    await mediaService.delete('med-orphan');
  } catch {
    threw = true;
  }
  check('delete of unreferenced media does not throw', !threw);

  // ---- Usage across more than one `in` chunk (Firestore caps it at 30) ---
  const many: string[] = [];
  for (let i = 0; i < 35; i++) {
    const url = `https://storage.googleapis.com/test-bucket/test-media-cascade%2Fmany-${i}.jpg`;
    await seedMedia(`med-many-${i}`, url);
    await root().collection('products').doc(`p-many-${i}`).set({ name: `Many ${i}`, image: url });
    many.push(`med-many-${i}`);
  }
  const manyUsage = await mediaService.usage(many);
  check(
    'usage finds every product past the 30-value in() chunk',
    many.every((id, i) => manyUsage[id].length === 1 && manyUsage[id][0].id === `p-many-${i}`)
  );

  // ---- Usage refuses an unbounded request -------------------------------
  let capped = false;
  try {
    await mediaService.usage(Array.from({ length: 101 }, (_, i) => `x-${i}`));
  } catch (e) {
    capped = (e as { statusCode?: number }).statusCode === 400;
  }
  check('usage refuses more than 100 ids with a 400', capped);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`\nMedia cascade-delete test (tenant: ${TENANT})\n`);
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, run);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
