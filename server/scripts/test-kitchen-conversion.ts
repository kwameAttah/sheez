#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the kitchen upgrade (Vannessa / Smoovie):
 *   WS1 — purchase→stock unit conversion + cost repricing on receiveStock
 *   WS4 — FRACTIONAL deduct-at-sale consumption (idempotent, no-recipe no-op,
 *         shortfall floors at 0)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-kitchen-conversion.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { ingredientService } from '../src/services/ingredient.service.js';
import { recipeService } from '../src/services/recipe.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { ingredientConsumptionService } from '../src/services/ingredient-consumption.service.js';
import { IngredientUnit, IngredientCategory } from '../src/constants/enums.js';

const TENANT = 'test-kitchen';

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
  const K1 = 'K1';

  const stockOf = async (ingredientId: string): Promise<number> => {
    const snap = await db
      .doc(`tenants/${TENANT}/kitchen_ingredient_stock/${K1}__${ingredientId}`)
      .get();
    return snap.exists ? (snap.data() as { currentStock: number }).currentStock : NaN;
  };
  const costOf = async (ingredientId: string): Promise<number> => {
    const snap = await db.doc(`tenants/${TENANT}/ingredients/${ingredientId}`).get();
    return (snap.data() as { costPerUnitCents: number }).costPerUnitCents;
  };

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await db.doc(`tenants/${TENANT}/kitchens/${K1}`).set({
      name: 'Main Kitchen',
      isActive: true,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    console.log('\n== WS1: purchase → stock conversion ==');
    const beef = await ingredientService.create({
      name: 'Beef',
      unit: IngredientUnit.PCS,
      costPerUnit: 0,
      category: IngredientCategory.PROTEIN,
      purchaseUnit: 'Box',
      unitsPerPurchase: 50,
      intermediateUnit: IngredientUnit.KG,
      intermediateQtyPerPurchase: 10,
    });
    const beefDto = beef as unknown as {
      unitsPerPurchase: number | null;
      purchaseUnit: string | null;
      intermediateUnit: string | null;
      intermediateQtyPerPurchase: number | null;
    };
    check('beef persists conversion (Box, ×50)', beefDto.purchaseUnit === 'Box' && beefDto.unitsPerPurchase === 50);
    check('beef persists weight tier (10 KG)', beefDto.intermediateUnit === 'KG' && beefDto.intermediateQtyPerPurchase === 10);

    // 1 Box @ ₵400 → 50 pcs, ₵8/pc.
    await ingredientService.receiveStock(
      { kitchenId: K1, ingredientId: beef.id, purchaseQuantity: 1, totalCost: 400 },
      'tester'
    );
    check('1 Box → 50 pcs stock', approx(await stockOf(beef.id), 50), `got ${await stockOf(beef.id)}`);
    check('reprice → ₵8.00/pc (800c)', (await costOf(beef.id)) === 800, `got ${await costOf(beef.id)}`);

    // 2 Boxes @ ₵1000 total → +100 pcs (150), reprice ₵10/pc.
    await ingredientService.receiveStock(
      { kitchenId: K1, ingredientId: beef.id, purchaseQuantity: 2, totalCost: 1000 },
      'tester'
    );
    check('2 Boxes → 150 pcs total', approx(await stockOf(beef.id), 150), `got ${await stockOf(beef.id)}`);
    check('reprice → ₵10.00/pc (1000c)', (await costOf(beef.id)) === 1000, `got ${await costOf(beef.id)}`);

    // Legacy base-unit receive leaves the stored cost untouched.
    const rice = await ingredientService.create({
      name: 'Rice',
      unit: IngredientUnit.KG,
      costPerUnit: 3,
      category: IngredientCategory.STAPLES,
    });
    await ingredientService.receiveStock(
      { kitchenId: K1, ingredientId: rice.id, quantity: 5, unitCost: 2 },
      'tester'
    );
    check('legacy receive adds 5 kg', approx(await stockOf(rice.id), 5), `got ${await stockOf(rice.id)}`);
    check('legacy receive does NOT reprice (still ₵3/300c)', (await costOf(rice.id)) === 300, `got ${await costOf(rice.id)}`);

    console.log('\n== WS4: FRACTIONAL deduct-at-sale ==');
    const P1 = 'P1';
    await db.doc(`tenants/${TENANT}/products/${P1}`).set({
      name: 'Assorted Spag',
      sku: 'SPAG',
      isActive: true,
      sellingPriceCents: 3000,
      costPriceCents: 0,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    // 1 portion (yield 1) = 1 pc beef + 0.2 kg rice.
    await recipeService.create({
      name: 'Assorted Spag',
      productId: P1,
      yield: 1,
      ingredients: [
        { ingredientId: beef.id, quantity: 1, unit: IngredientUnit.PCS },
        { ingredientId: rice.id, quantity: 0.2, unit: IngredientUnit.KG },
      ],
    });
    await settingsService.update({ ingredientDeductionMode: 'FRACTIONAL' });
    check('deduction mode = FRACTIONAL', (await settingsService.getIngredientDeductionMode()) === 'FRACTIONAL');

    const beefBefore = await stockOf(beef.id); // 150
    const riceBefore = await stockOf(rice.id); // 5
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S1', reference: 'RCP-1' },
      [{ productId: P1, quantity: 3 }],
      'tester'
    );
    check('sale of 3 deducts 3 pcs beef', approx(await stockOf(beef.id), beefBefore - 3), `got ${await stockOf(beef.id)}`);
    check('sale of 3 deducts 0.6 kg rice', approx(await stockOf(rice.id), riceBefore - 0.6), `got ${await stockOf(rice.id)}`);
    const marker = await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__S1`).get();
    check('consumption marker written', marker.exists);

    // Idempotency: the same sale again is a no-op.
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S1', reference: 'RCP-1' },
      [{ productId: P1, quantity: 3 }],
      'tester'
    );
    check('idempotent re-consume (beef unchanged)', approx(await stockOf(beef.id), beefBefore - 3), `got ${await stockOf(beef.id)}`);

    // A product with no recipe is a silent no-op.
    await db.doc(`tenants/${TENANT}/products/P2`).set({
      name: 'Bottled Water',
      sku: 'H2O',
      isActive: true,
      sellingPriceCents: 500,
      costPriceCents: 0,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S2', reference: 'RCP-2' },
      [{ productId: 'P2', quantity: 4 }],
      'tester'
    );
    const noRecipe = await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__S2`).get();
    check('no-recipe sale is a silent no-op (no marker)', !noRecipe.exists);

    // Shortfall floors stock at 0 (never negative) and is recorded.
    const beefNow = await stockOf(beef.id); // 147
    await ingredientConsumptionService.consume(
      { type: 'SALE', id: 'S3', reference: 'RCP-3' },
      [{ productId: P1, quantity: Math.ceil(beefNow) + 10 }],
      'tester'
    );
    check('beef floors at 0 (never negative)', (await stockOf(beef.id)) === 0, `got ${await stockOf(beef.id)}`);
    const s3 = await db.doc(`tenants/${TENANT}/ingredient_consumption/SALE__S3`).get();
    check('shortfall recorded on marker', s3.exists && (s3.data() as { hasShortfall?: boolean }).hasShortfall === true);
  });

  console.log(`\n${fail === 0 ? '✅ ALL PASS' : '❌ FAILURES'}: ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
