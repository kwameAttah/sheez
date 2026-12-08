#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for BRANCH MENUS.
 *
 * A category may be limited to some branches (`branchIds`). The till of a
 * branch then lists only the categories sold there and the products in them.
 *
 * Pins:
 *   - the pure rule: absent, null and [] all mean "every branch"
 *   - a store with multi-branch OFF sees everything, limits or not
 *   - with it ON, each branch's till lists its own categories and products
 *   - a category with no limit, and a product with no category, show everywhere
 *   - a search, and a category filter, obey the same limit
 *   - clearing the limit (null or []) puts a category back on every till
 *   - the catalogue (categoryService.list) is never narrowed
 *   - the offline snapshot carries `branchIds` and `group`
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-branch-menu.ts'
 */

import { tenantStorage, setBranchContext } from '../src/lib/tenant-context.js';
import { categorySoldAtBranch, cleanBranchIds } from '../src/lib/branch-menu.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import { branchService } from '../src/services/branch.service.js';
import { posService } from '../src/services/pos.service.js';
import { syncService } from '../src/services/sync.service.js';

const OFF = 'test-branch-menu-off';
const ON = 'test-branch-menu-on';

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

const names = (rows: Array<{ name: string }>) => rows.map((r) => r.name).sort().join(', ');

function actAs(branchId: string) {
  setBranchContext({ branchId, branchIds: [], allBranches: true });
}

async function seed(pastryBranch: string, mainBranch: string) {
  const pastries = await categoryService.create({ name: 'Pastries', group: 'Bakery', branchIds: [pastryBranch] });
  const rice = await categoryService.create({ name: 'Rice dishes', branchIds: [mainBranch] });
  const drinks = await categoryService.create({ name: 'Drinks' });
  await productService.create({ name: 'Meat pie', sellingPrice: 10, categoryId: pastries.id, trackStock: false });
  await productService.create({ name: 'Jollof rice', sellingPrice: 45, categoryId: rice.id, trackStock: false });
  await productService.create({ name: 'Water', sellingPrice: 5, categoryId: drinks.id, trackStock: false });
  await productService.create({ name: 'Carrier bag', sellingPrice: 1, trackStock: false });
  return { pastries, rice, drinks };
}

function pure() {
  check('absent means every branch', categorySoldAtBranch(undefined, 'a'));
  check('null means every branch', categorySoldAtBranch(null, 'a'));
  check('an empty list means every branch', categorySoldAtBranch([], 'a'));
  check('a listed branch sells it', categorySoldAtBranch(['a', 'b'], 'b'));
  check('an unlisted branch does not', !categorySoldAtBranch(['a'], 'b'));
  check('a corrupt value means every branch', categorySoldAtBranch('a', 'b'));
  check('blanks and repeats are cleaned away', (cleanBranchIds([' a ', 'a', '', 7]) ?? []).join() === 'a');
  check('a list of blanks is no limit', cleanBranchIds(['', '  ']) === null);
}

async function multiBranchOff() {
  await seed('pastry', 'main');
  actAs('main');
  check(
    'multi-branch off: the till lists every category',
    names(await posService.getCategories()) === 'Drinks, Pastries, Rice dishes'
  );
  check(
    'multi-branch off: the till lists every product',
    names(await posService.getProducts()) === 'Carrier bag, Jollof rice, Meat pie, Water'
  );
}

async function multiBranchOn() {
  const branch = await branchService.create({ name: 'Pastry shop', code: 'PAS' });
  await branchService.updateConfig({ multiBranchEnabled: true });
  branchService.invalidateConfigCache();
  const cfg = await branchService.getConfig();
  const main = cfg.defaultBranchId;
  const { pastries, rice } = await seed(branch.id, main);

  actAs(branch.id);
  check('pastry till: its categories', names(await posService.getCategories()) === 'Drinks, Pastries');
  check('pastry till: its products', names(await posService.getProducts()) === 'Carrier bag, Meat pie, Water');
  check('pastry till: a search cannot reach the restaurant', (await posService.getProducts('jollof')).length === 0);
  check('pastry till: a search finds its own', names(await posService.getProducts('meat')) === 'Meat pie');
  check(
    'pastry till: asking for a restaurant category gives nothing',
    (await posService.getProducts(undefined, rice.id)).length === 0
  );
  const cat = (await posService.getCategories()).find((c) => c.name === 'Pastries');
  check('the till category carries its branches and group', cat?.branchIds?.join() === branch.id && cat?.group === 'Bakery');

  actAs(main);
  check('main till: its categories', names(await posService.getCategories()) === 'Drinks, Rice dishes');
  check('main till: its products', names(await posService.getProducts()) === 'Carrier bag, Jollof rice, Water');

  check(
    'the catalogue is never narrowed',
    names(await categoryService.list(true)) === 'Drinks, Pastries, Rice dishes'
  );

  const snapshot = (await syncService.getInitialSyncData()) as { categories: Array<{ name: string; branchIds: string[] | null; group: string | null }> };
  const snapPastries = snapshot.categories.find((c) => c.name === 'Pastries');
  check('the offline snapshot holds every category', snapshot.categories.length === 3);
  check(
    'the offline snapshot carries branches and group',
    snapPastries?.branchIds?.join() === branch.id && snapPastries?.group === 'Bakery'
  );

  await categoryService.update(pastries.id, { branchIds: [] });
  check('an emptied limit reads back as none', (await categoryService.getById(pastries.id)).branchIds === null);
  check('and the main till sells pastries again', names(await posService.getProducts()).includes('Meat pie'));

  await categoryService.update(pastries.id, { branchIds: [branch.id] });
  await categoryService.update(pastries.id, { name: 'Pastries' });
  check(
    'an edit that does not mention branches keeps the limit',
    (await categoryService.getById(pastries.id)).branchIds?.join() === branch.id
  );
  await categoryService.update(pastries.id, { branchIds: null });
  check('null clears it too', (await categoryService.getById(pastries.id)).branchIds === null);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nBranch menu test\n');
  pure();
  await tenantStorage.run({ tenantId: OFF, tenantSlug: OFF }, multiBranchOff);
  await tenantStorage.run({ tenantId: ON, tenantSlug: ON }, multiBranchOn);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
