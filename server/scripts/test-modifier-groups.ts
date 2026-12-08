#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test for modifier groups ("Choose your side", "Extras").
 *
 * Pins the bug found on 2026-11-13 while adding Crispy Crust's sides: creating
 * a group TOGETHER with its options threw
 *   "FieldValue.serverTimestamp() cannot be used inside of an array"
 * because the options are embedded in an array on the group doc. So
 * `POST /api/modifiers/groups` with `modifiers` failed for every shop, and the
 * only way to build a group was empty-then-one-option-at-a-time.
 *
 *   - a group created with its options saves, in order, with prices and the default
 *   - an option's timestamps are real dates (the DTO calls `.toDate()` on them)
 *   - a group created with no options still works, and takes options afterwards
 *   - both shapes end up identical in what the storefront reads
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-modifier-groups.ts'
 */

import { tenantStorage } from '../src/lib/tenant-context.js';
import { modifierService } from '../src/services/modifier.service.js';

const TENANT = 'test-modifier-groups';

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

async function run() {
  console.log('== A group created together with its options ==');
  let created: Awaited<ReturnType<typeof modifierService.createGroup>> | null = null;
  let error = '';
  try {
    created = await modifierService.createGroup({
      name: 'Choose your side',
      required: true,
      multiSelect: false,
      minSelections: 1,
      maxSelections: 1,
      modifiers: [
        { name: 'Banku', isDefault: true },
        { name: 'Jollof rice', priceAdjustment: 30 },
        { name: 'Fried rice', priceAdjustment: 30 },
      ],
    });
  } catch (e) {
    error = (e as Error).message;
  }
  check('it saves (it used to throw on a timestamp inside an array)', created !== null, error);
  if (!created) return;

  check('the options are there, in the order given', created.modifiers.map((m) => m.name).join() === 'Banku,Jollof rice,Fried rice');
  check('prices are kept', created.modifiers.map((m) => m.priceAdjustment).join() === '0,30,30');
  check('the default is kept', created.modifiers[0].isDefault && !created.modifiers[1].isDefault);
  check('every option is active and has its own id', created.modifiers.every((m) => m.isActive) && new Set(created.modifiers.map((m) => m.id)).size === 3);
  check(
    'option timestamps are real dates',
    created.modifiers.every((m) => m.createdAt instanceof Date && !Number.isNaN(m.createdAt.getTime())),
  );
  check('the rules are kept', created.required && !created.multiSelect && created.minSelections === 1 && created.maxSelections === 1);

  const reread = await modifierService.getGroup(created.id);
  check('…and it reads back the same', JSON.stringify(reread.modifiers.map((m) => [m.name, m.priceAdjustment])) === JSON.stringify(created.modifiers.map((m) => [m.name, m.priceAdjustment])));

  console.log('\n== An empty group, filled afterwards (the path that always worked) ==');
  const empty = await modifierService.createGroup({ name: 'Extras' });
  check('a group with no options still saves', empty.modifiers.length === 0);
  await modifierService.addModifier(empty.id, { name: 'Extra egg', priceAdjustment: 6 });
  await modifierService.addModifier(empty.id, { name: 'Extra shrimp', priceAdjustment: 54 });
  const filled = await modifierService.getGroup(empty.id);
  check('options added one at a time land in order', filled.modifiers.map((m) => m.name).join() === 'Extra egg,Extra shrimp');

  console.log('\n== What a product is served ==');
  await modifierService.assignProducts(created.id, ['p1']);
  const served = await modifierService.getProductsModifiersBatch(['p1']);
  const g = served['p1']?.[0];
  check('a product linked to the group is served its options', g?.modifiers?.length === 3, JSON.stringify(served));
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`\nModifier groups test (tenant: ${TENANT})\n`);
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, run);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
