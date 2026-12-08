#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the recipe-module simplification:
 *   - recipe `name` derived from the linked product; `yield` defaults to 1
 *   - FRACTIONAL sale deduction with per-portion (yield=1) recipe lines
 *   - NEW: reversing consumption when a sale is voided (both modes), idempotently
 *   - NEW: recipe cost re-costs itself when Inventory changes an ingredient cost
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-recipe-simplification.ts'
 */

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { ingredientService } from '../src/services/ingredient.service.js';
import { recipeService } from '../src/services/recipe.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { ingredientConsumptionService } from '../src/services/ingredient-consumption.service.js';
import { IngredientUnit } from '../src/constants/enums.js';

const TENANT = 'test-recipe-simpl';
const K1 = 'K1';
const P1 = 'P1';

let pass = 0;
let fail = 0;
const approx = (a: number, b: number, eps = 1e-6) => Math.abs(a - b) <= eps;
function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  const db = appDb();
  const stockOf = async (ingredientId: string): Promise<number> => {
    const snap = await db
      .doc(`tenants/${TENANT}/kitchen_ingredient_stock/${K1}__${ingredientId}`)
      .get();
    return snap.exists ? (snap.data() as { currentStock: number }).currentStock : NaN;
  };

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await db.doc(`tenants/${TENANT}/kitchens/${K1}`).set({
      name: 'Main Kitchen',
      nameLower: 'main kitchen',
      isActive: true,
    });
    await db.doc(`tenants/${TENANT}/products/${P1}`).set({
      name: 'Jollof Plate',
      sku: 'JLF1',
      sellingPriceCents: 3000,
      isActive: true,
      trackStock: false,
    });

    // ---- ingredients: rice ₵3/kg, chicken ₵20/kg
    const rice = await ingredientService.create({
      name: 'Rice',
      unit: IngredientUnit.KG,
      costPerUnit: 3,
    });
    const chicken = await ingredientService.create({
      name: 'Chicken',
      unit: IngredientUnit.KG,
      costPerUnit: 20,
    });
    await ingredientService.updateStock({
      kitchenId: K1,
      ingredientId: rice.id,
      currentStock: 10,
      minStock: 0,
    });
    await ingredientService.updateStock({
      kitchenId: K1,
      ingredientId: chicken.id,
      currentStock: 4,
      minStock: 0,
    });

    // ================= 1. name derived, yield defaults to 1 =================
    console.log('\n1) Recipe create without name/yield');
    const recipe = await recipeService.create({
      productId: P1,
      ingredients: [
        { ingredientId: rice.id, quantity: 0.3, unit: IngredientUnit.KG },
        { ingredientId: chicken.id, quantity: 0.25, unit: IngredientUnit.KG },
      ],
    });
    const rDoc = await db.doc(`tenants/${TENANT}/recipes/${recipe.id}`).get();
    const rData = rDoc.data() as { name: string; nameLower: string; yield: number };
    check('name derived from product', rData.name === 'Jollof Plate', `got "${rData.name}"`);
    check('nameLower derived too', rData.nameLower === 'jollof plate');
    check('yield defaults to 1', rData.yield === 1, `got ${rData.yield}`);
    // cost = 0.3*300 + 0.25*2000 = 90 + 500 = 590c; /1 portion
    check('costPerPortion = ₵5.90 (590c)', recipe.costPerPortion === 5.9, `got ${recipe.costPerPortion}`);

    // ================= 2. FRACTIONAL sale deducts per-portion =================
    console.log('\n2) FRACTIONAL sale deduction (yield=1 ⇒ line × soldQty)');
    await settingsService.update({ ingredientDeductionMode: 'FRACTIONAL' });
    const riceBefore = await stockOf(rice.id);
    const chickenBefore = await stockOf(chicken.id);
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S1', reference: 'RCP-1' },
      [{ productId: P1, quantity: 2 }],
      'u1',
    );
    check('sale of 2 deducts 0.6 kg rice', approx(await stockOf(rice.id), riceBefore - 0.6), `got ${await stockOf(rice.id)}`);
    check('sale of 2 deducts 0.5 kg chicken', approx(await stockOf(chicken.id), chickenBefore - 0.5), `got ${await stockOf(chicken.id)}`);

    // ================= 3. VOID reverses consumption exactly =================
    console.log('\n3) Void reverses the consumption');
    await ingredientConsumptionService.reverse({ type: 'SALE', id: 'S1', reference: 'RCP-1' }, 'u1');
    check('rice restored to pre-sale', approx(await stockOf(rice.id), riceBefore), `got ${await stockOf(rice.id)}`);
    check('chicken restored to pre-sale', approx(await stockOf(chicken.id), chickenBefore), `got ${await stockOf(chicken.id)}`);
    const m1 = await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__S1`).get();
    check('marker stamped reversedAt', !!(m1.data() as { reversedAt?: unknown }).reversedAt);
    const tc = await db.doc(`tenants/${TENANT}/kitchen_ingredient_stock/${K1}__${rice.id}`).get();
    check('totalConsumed rolled back to 0', approx((tc.data() as { totalConsumed?: number }).totalConsumed ?? 0, 0));

    // ================= 4. double-void never double-credits =================
    console.log('\n4) Reversing twice is a no-op');
    await ingredientConsumptionService.reverse({ type: 'SALE', id: 'S1', reference: 'RCP-1' }, 'u1');
    check('rice unchanged after 2nd reverse', approx(await stockOf(rice.id), riceBefore), `got ${await stockOf(rice.id)}`);
    check('chicken unchanged after 2nd reverse', approx(await stockOf(chicken.id), chickenBefore), `got ${await stockOf(chicken.id)}`);

    // ================= 5. reversing a never-consumed sale =================
    console.log('\n5) Reversing a sale that never consumed');
    await ingredientConsumptionService.reverse({ type: 'SALE', id: 'NOPE', reference: 'RCP-X' }, 'u1');
    check('no marker created, no throw', !(await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__NOPE`).get()).exists);

    // ================= 6. shortfall: reverse credits only what was taken =====
    console.log('\n6) Shortfall reverses only the amount actually deducted');
    // chicken 4kg on hand; sell 100 plates needs 25kg → deducts 4, shortfall 21
    await ingredientService.updateStock({ kitchenId: K1, ingredientId: chicken.id, currentStock: 4 });
    await ingredientService.updateStock({ kitchenId: K1, ingredientId: rice.id, currentStock: 100 });
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S2', reference: 'RCP-2' },
      [{ productId: P1, quantity: 100 }],
      'u1',
    );
    check('chicken floors at 0', approx(await stockOf(chicken.id), 0), `got ${await stockOf(chicken.id)}`);
    const s2 = await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__S2`).get();
    check('shortfall recorded', (s2.data() as { hasShortfall?: boolean }).hasShortfall === true);
    await ingredientConsumptionService.reverse({ type: 'SALE', id: 'S2', reference: 'RCP-2' }, 'u1');
    check('reverse credits back only the 4 kg taken', approx(await stockOf(chicken.id), 4), `got ${await stockOf(chicken.id)}`);

    // ================= 7. PREPARATION mode reverse restores the batch =======
    console.log('\n7) PREPARATION mode: void restores batch portions');
    await settingsService.update({ ingredientDeductionMode: 'PREPARATION' });
    await db.doc(`tenants/${TENANT}/preparations/B1`).set({
      productId: P1,
      recipeId: recipe.id,
      batchNumber: 'B-001',
      kitchenId: K1,
      quantityMade: 3,
      quantityLeft: 3,
      status: 'ACTIVE',
      preparedAt: new Date(),
    });
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S3', reference: 'RCP-3' },
      [{ productId: P1, quantity: 3 }],
      'u1',
    );
    const b1 = await db.doc(`tenants/${TENANT}/preparations/B1`).get();
    check('batch drained to 0 + DEPLETED',
      (b1.data() as { quantityLeft: number; status: string }).quantityLeft === 0 &&
      (b1.data() as { status: string }).status === 'DEPLETED');
    await ingredientConsumptionService.reverse({ type: 'SALE', id: 'S3', reference: 'RCP-3' }, 'u1');
    const b1r = await db.doc(`tenants/${TENANT}/preparations/B1`).get();
    check('batch restored to 3 + ACTIVE',
      (b1r.data() as { quantityLeft: number }).quantityLeft === 3 &&
      (b1r.data() as { status: string }).status === 'ACTIVE',
      `got ${JSON.stringify(b1r.data())}`);

    // ================= 8. Inventory cost change re-costs the recipe =========
    console.log('\n8) Changing an ingredient cost re-costs its recipes');
    // rice ₵3 -> ₵10/kg. New cost = 0.3*1000 + 0.25*2000 = 300 + 500 = 800c
    await ingredientService.update(rice.id, { costPerUnit: 10 });
    const after = await recipeService.getById(recipe.id);
    check('recipe re-costed to ₵8.00 without manual recalc',
      after.costPerPortion === 8, `got ${after.costPerPortion}`);
    const line = after.ingredients.find((i: { ingredientId: string | null }) => i.ingredientId === rice.id);
    check('line unitCost refreshed to ₵10', (line as { unitCost: number }).unitCost === 10,
      `got ${(line as { unitCost: number })?.unitCost}`);
  });

  console.log(`\n${fail === 0 ? '✅ ALL PASS' : '❌ FAILURES'}: ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
