#!/usr/bin/env tsx
/**
 * Demo data for a PASTRY branch beside a store's restaurant, to show branch
 * menus (lib/branch-menu.ts): one user on the pastry till sees pastries, one on
 * the restaurant till sees the restaurant menu.
 *
 * Written for Sheez Cafeteria, whose restaurant demo data came from
 * seed-sheez-demo.ts. It goes through the real services, and it is safe to run
 * twice: everything is looked up by name, code or email before it is made.
 *
 * What it does:
 *   1. names the default branch "Restaurant" and adds a "Pastries" branch (PAS)
 *   2. switches multi-branch ON (stock stays SHARED, identity CENTRAL)
 *   3. limits every category that has no limit yet to the restaurant branch
 *   4. adds the pastry categories, limited to the pastry branch
 *   5. adds the pastry products (stock not tracked) and gives each one its
 *      photo from --photos=<dir> (default scripts/assets/sheez-pastries), when a
 *      file named after it is there (meat-pie.png). Products that already have
 *      a photo are left alone, so photos can be added on a later run.
 *   6. adds two cashier logins, one per branch
 *
 * BEFORE it: the server with branch menus must be deployed, and the branch
 * migration run for the store (it backfills branchId on the store's history):
 *   npx tsx scripts/migrate-branches.ts --tenant=<tenantId>
 *
 * Usage (GOOGLE_APPLICATION_CREDENTIALS for sheez). Dry run unless --commit:
 *   cd server
 *   npx tsx scripts/seed-sheez-pastries.ts --tenant=<tenantId>
 *   npx tsx scripts/seed-sheez-pastries.ts --tenant=<tenantId> --commit
 *   npx tsx scripts/seed-sheez-pastries.ts --tenant=<tenantId> --cleanup --commit
 *
 * Taking it out: remove-demo-seed.ts puts the whole store back to its baseline
 * (branches, categories, products and the two user records included). It cannot
 * delete sign-in accounts or the photo files, so run --cleanup FIRST.
 */
import crypto from 'crypto';
import fs from 'fs';
import path from 'path';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import { tenantStorage, setBranchContext, DEFAULT_BRANCH_ID } from '../src/lib/tenant-context.js';
import { UserRole } from '../src/constants/enums.js';
import { branchService } from '../src/services/branch.service.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import { userService } from '../src/services/user.service.js';
import { mediaService } from '../src/services/media.service.js';

const arg = (n: string) => process.argv.find((a) => a.startsWith(`--${n}=`))?.slice(n.length + 3);
const TENANT = arg('tenant');
if (!TENANT) throw new Error('--tenant=<tenantId> is required');
const COMMIT = process.argv.includes('--commit');
const CLEANUP = process.argv.includes('--cleanup');
const PHOTOS = arg('photos') ?? path.resolve(__dirname, 'assets/sheez-pastries');
const MEDIA_FOLDER = 'pastries-demo';
const slugOf = (name: string) => name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
const MIME: Record<string, string> = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp' };
function photoFor(name: string): string | null {
  for (const ext of Object.keys(MIME)) {
    const f = path.join(PHOTOS, slugOf(name) + ext);
    if (fs.existsSync(f)) return f;
  }
  return null;
}

const RESTAURANT_NAME = 'Restaurant';
const PASTRY = { name: 'Pastries', code: 'PAS' };

// [category, colour, sold at ('PASTRY' | 'BOTH'), [name, price in GHS][]]
const MENU: Array<[string, string, 'PASTRY' | 'BOTH', Array<[string, number]>]> = [
  ['Pies & Rolls', '#d9a441', 'PASTRY', [
    ['Meat Pie', 15],
    ['Chicken Pie', 18],
    ['Fish Pie', 15],
    ['Sausage Roll', 12],
    ['Spring Rolls (3 pieces)', 15],
    ['Samosa (3 pieces)', 15],
  ]],
  ['Doughnuts & Buns', '#e67e3a', 'PASTRY', [
    ['Ring Doughnut', 8],
    ['Bofrot (5 pieces)', 10],
    ['Cinnamon Roll', 15],
    ['Rock Buns', 8],
  ]],
  ['Cakes', '#c23b3b', 'PASTRY', [
    ['Chocolate Cake Slice', 25],
    ['Vanilla Sponge Slice', 20],
    ['Red Velvet Slice', 28],
    ['Cupcake', 12],
    ['Banana Bread Slice', 15],
  ]],
  ['Bread', '#8f3d27', 'PASTRY', [
    ['Sugar Bread (Large)', 25],
    ['Butter Bread (Large)', 30],
    ['Tea Bread', 20],
    ['Wheat Bread', 30],
  ]],
  ['Drinks', '#3b7bc2', 'PASTRY', [
    ['Bottled Water', 5],
    ['Sobolo', 10],
    ['Malt Drink', 15],
  ]],
];

const log = (s: string) => console.log(s);
const will = (s: string) => log(`  ${COMMIT ? '✔' : '·'} ${s}`);

async function seed(slug: string) {
  const emailDomain = `${slug.split('-')[0]}.com`;
  const LOGINS = [
    { name: 'Pastry Cashier (demo)', email: arg('pastry-email') ?? `pastries@${emailDomain}`, branch: 'PASTRY' as const },
    { name: 'Restaurant Cashier (demo)', email: arg('restaurant-email') ?? `restaurant@${emailDomain}`, branch: 'MAIN' as const },
  ];

  if (CLEANUP) {
    log('Remove the two demo logins:');
    for (const l of LOGINS) {
      const u = await adminAuth().getUserByEmail(l.email).catch(() => null);
      if (!u) { log(`  - ${l.email}: no such account`); continue; }
      if (u.customClaims?.tenantId !== TENANT) throw new Error(`${l.email} belongs to another store; not touching it`);
      will(`delete ${l.email}`);
      if (COMMIT) {
        await adminAuth().deleteUser(u.uid);
        await appDb().collection('tenants').doc(TENANT!).collection('users').doc(u.uid).delete();
      }
    }
    log('Remove the pastry photos (the files, and they come off their products):');
    const photos = await appDb().collection('tenants').doc(TENANT!).collection('media').where('folder', '==', MEDIA_FOLDER).get();
    will(`delete ${photos.size} photos`);
    if (COMMIT) for (const d of photos.docs) await mediaService.delete(d.id);
    return;
  }

  // ---- 0. the branch migration must have run --------------------------------
  const root = appDb().collection('tenants').doc(TENANT!);
  const migrated = (await root.collection('settings').doc('branching').get()).exists
    && (await root.collection('branches').doc(DEFAULT_BRANCH_ID).get()).exists;
  if (!migrated) {
    const msg = `Run the branch migration first: npx tsx scripts/migrate-branches.ts --tenant=${TENANT}`;
    if (COMMIT) throw new Error(msg);
    log(`  ! ${msg}`);
  }

  // ---- 1. branches -----------------------------------------------------------
  log('Branches:');
  const all = migrated ? await branchService.list({ includeInactive: true }) : [];
  const main = all.find((b) => b.id === DEFAULT_BRANCH_ID);
  if (main?.name !== RESTAURANT_NAME) {
    will(`rename the default branch "${main?.name ?? 'Main'}" to "${RESTAURANT_NAME}"`);
    if (COMMIT) await branchService.update(DEFAULT_BRANCH_ID, { name: RESTAURANT_NAME });
  }
  let pastry = all.find((b) => b.code === PASTRY.code);
  if (!pastry) {
    will(`add branch "${PASTRY.name}" (${PASTRY.code})`);
    if (COMMIT) pastry = await branchService.create(PASTRY);
  } else log(`  - branch "${pastry.name}" is already there`);
  const pastryId = pastry?.id ?? '<new branch>';

  // ---- 2. multi-branch -------------------------------------------------------
  const cfg = migrated ? await branchService.getConfig() : null;
  if (!cfg?.multiBranchEnabled) {
    will('switch multi-branch ON (stock SHARED, identity CENTRAL)');
    if (COMMIT) await branchService.updateConfig({ multiBranchEnabled: true });
  } else log('  - multi-branch is already on');
  if (cfg && (cfg.stockMode !== 'SHARED' || cfg.identityMode !== 'CENTRAL')) {
    log(`  ! stock is ${cfg.stockMode}, identity ${cfg.identityMode}: left as they are`);
  }

  // ---- 3 + 4. categories -----------------------------------------------------
  log('Categories:');
  const cats = await categoryService.list(true);
  const ours = new Set(MENU.map((m) => m[0].toLowerCase()));
  for (const c of cats) {
    if (ours.has(c.name.toLowerCase()) || c.branchIds) continue;
    will(`"${c.name}" (${c.productCount} products): sold at ${RESTAURANT_NAME} only`);
    if (COMMIT) await categoryService.update(c.id, { branchIds: [DEFAULT_BRANCH_ID] });
  }
  let sort = Math.max(0, ...cats.map((c) => c.sortOrder)) + 1;
  const catIds = new Map<string, string>();
  for (const [name, color, soldAt] of MENU) {
    const existing = cats.find((c) => c.name.toLowerCase() === name.toLowerCase());
    const branchIds = soldAt === 'PASTRY' ? [pastryId] : null;
    if (existing) {
      catIds.set(name, existing.id);
      log(`  - "${name}" is already there`);
      continue;
    }
    will(`add "${name}": sold at ${soldAt === 'PASTRY' ? `${PASTRY.name} only` : 'both branches'}`);
    if (COMMIT) {
      const made = await categoryService.create({ name, color, sortOrder: sort++, branchIds });
      catIds.set(name, made.id);
    }
  }

  // ---- 5. products -----------------------------------------------------------
  log('Products:');
  const existingNames = new Set(
    (await root.collection('products').select('nameLower').get()).docs.map((d) => String(d.data().nameLower ?? '')),
  );
  let added = 0;
  for (const [cat, , , items] of MENU) {
    for (const [name, price] of items) {
      if (existingNames.has(name.toLowerCase())) { log(`  - "${name}" is already there`); continue; }
      will(`${cat}: ${name}, GHS ${price.toFixed(2)}`);
      added++;
      if (COMMIT) {
        await productService.create({ name, sellingPrice: price, categoryId: catIds.get(cat), trackStock: false });
      }
    }
  }
  log(`  ${added} products ${COMMIT ? 'added' : 'to add'}.`);

  // ---- 5b. photos ------------------------------------------------------------
  log(`Photos (from ${PHOTOS}):`);
  const owner = (await root.collection('users').where('role', '==', 'OWNER').limit(1).get()).docs[0]?.id ?? 'demo-seed';
  const byName = new Map(
    (await root.collection('products').select('nameLower', 'image').get()).docs.map((d) => [String(d.data().nameLower ?? ''), d]),
  );
  let withPhoto = 0;
  const missing: string[] = [];
  for (const [, , , items] of MENU) {
    for (const [name] of items) {
      const doc = byName.get(name.toLowerCase());
      if (doc?.data().image) { withPhoto++; continue; }
      const file = photoFor(name);
      if (!file) { missing.push(name); continue; }
      will(`${name}: ${path.basename(file)}`);
      if (COMMIT && doc) {
        const buffer = fs.readFileSync(file);
        const media = await mediaService.upload(
          { buffer, originalname: path.basename(file), mimetype: MIME[path.extname(file)], size: buffer.length } as Express.Multer.File,
          owner,
          { folder: MEDIA_FOLDER, alt: name },
        );
        await productService.update(doc.id, { image: media.url });
      }
    }
  }
  log(`  ${withPhoto} already have a photo.${missing.length ? ` No file for: ${missing.join(', ')}.` : ''}`);

  // ---- 6. logins -------------------------------------------------------------
  log('Logins (cashiers):');
  const users = (await userService.list()) as Array<{ id: string; email: string; branchIds: string[]; allBranches: boolean }>;
  for (const l of LOGINS) {
    const branchIds = [l.branch === 'PASTRY' ? pastryId : DEFAULT_BRANCH_ID];
    const u = users.find((x) => x.email === l.email);
    if (u) {
      const same = !u.allBranches && u.branchIds.join() === branchIds.join();
      log(`  - ${l.email} is already there${same ? '' : ' (branch corrected)'}`);
      if (!same && COMMIT) await userService.update(u.id, { branchIds, allBranches: false });
      continue;
    }
    const password = `${l.branch === 'PASTRY' ? 'Pastry' : 'Resto'}-${crypto.randomBytes(4).toString('hex')}`;
    will(`add ${l.name} <${l.email}>, ${l.branch === 'PASTRY' ? PASTRY.name : RESTAURANT_NAME} branch only`);
    if (COMMIT) {
      await userService.create({ name: l.name, email: l.email, password, role: UserRole.CASHIER, branchIds, allBranches: false });
      log(`      password: ${password}   (shown once; change it in Users)`);
    }
  }

  log(COMMIT ? '\nDone.' : '\nDry run. Nothing changed. Add --commit to do it.');
}

async function main() {
  const t = await appDb().collection('tenants').doc(TENANT!).get();
  if (!t.exists) throw new Error(`No store ${TENANT}`);
  const slug = String(t.data()!.slug);
  log(`${t.data()!.name} (${slug})${COMMIT ? '' : '  [dry run]'}\n`);
  await tenantStorage.run({ tenantId: TENANT!, tenantSlug: slug }, () => {
    // Act as someone who may see every branch (branchService.list filters by membership).
    setBranchContext({ branchId: DEFAULT_BRANCH_ID, branchIds: [], allBranches: true });
    return seed(slug);
  });
}

main().then(() => process.exit(0)).catch((e) => { console.error(e.message ?? e); process.exit(1); });
