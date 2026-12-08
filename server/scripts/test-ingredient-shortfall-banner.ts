#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test: the kitchen's "ran out during sales" banner clears when
 * you receive stock — which is exactly what it tells you to do.
 *
 * Ingredient deduction caps at zero and records the gap rather than failing the
 * sale, so a kitchen running dry is otherwise silent. The banner is the only
 * surface for it. But it was built from the raw 7-day HISTORY of shortfall
 * events and never looked at current stock, so restocking could not clear it:
 * one kitchen refilled all 12 flagged ingredients (Chicken back to 50, stickers
 * to 126) and the banner kept telling them, for the rest of the week, to
 * "receive stock to fix the counts".
 *
 * An alert you cannot action is worse than no alert — staff learn to ignore the
 * whole banner, including the day it means something.
 *
 * Pins that listRecentShortfalls():
 *   - reports an ingredient that ran short and is still empty
 *   - DROPS it the moment stock is received (the reported bug)
 *   - drops it for a partial refill too — any stock means the kitchen can cook
 *   - keeps a still-empty one while its neighbour is restocked
 *   - still ignores voided sales and anything outside the window
 *   - reads across kitchens: stock in one kitchen resolves the alert
 *
 * Run it through the emulator, which sets FIRESTORE_EMULATOR_HOST for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-ingredient-shortfall-banner.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { ingredientConsumptionService } from '../src/services/ingredient-consumption.service.js';

const TENANT = 'test-shortfall-banner';
const KITCHEN = 'kitchen-main';
const KITCHEN_B = 'kitchen-annex';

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
  check(name, actual === expected, `— expected ${expected}, got ${actual}`);
}

const root = () => getTenantRoot();

/** Record that a sale could not take `shortfall` of an ingredient. */
async function logShortfall(
  id: string,
  lines: Array<{ ingredientId: string; ingredientName: string; shortfall: number }>,
  over: Record<string, unknown> = {}
) {
  await root()
    .collection('ingredient_consumption')
    .doc(id)
    .set({
      saleId: id,
      lines,
      createdAt: Timestamp.fromDate(new Date()),
      ...over,
    });
}

async function setStock(kitchenId: string, ingredientId: string, currentStock: number) {
  await root()
    .collection('kitchen_ingredient_stock')
    .doc(`${kitchenId}__${ingredientId}`)
    .set({ kitchenId, ingredientId, currentStock, minStock: 0, updatedAt: FieldValue.serverTimestamp() });
}

const banner = async () =>
  (await ingredientConsumptionService.listRecentShortfalls()).map((r) => r.ingredientName).sort();

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    console.log('\n== It reports what actually ran out ==');
    {
      await logShortfall('sale-1', [
        { ingredientId: 'chicken', ingredientName: 'Chicken', shortfall: 4 },
        { ingredientId: 'eggs', ingredientName: 'Eggs', shortfall: 2 },
      ]);
      await logShortfall('sale-2', [
        { ingredientId: 'chicken', ingredientName: 'Chicken', shortfall: 6 },
      ]);
      // Both are empty — that is why the sales came up short.
      await setStock(KITCHEN, 'chicken', 0);
      await setStock(KITCHEN, 'eggs', 0);

      eq('both empty ingredients are on the banner', (await banner()).join(','), 'Chicken,Eggs');
      const rows = await ingredientConsumptionService.listRecentShortfalls();
      eq('the worst offender leads', rows[0].ingredientName, 'Chicken');
      eq('…having come up short twice', rows[0].occurrences, 2);
      eq('…for 10 in total', rows[0].totalShortfall, 10);
    }

    console.log('\n== Receiving stock clears it — the reported bug ==');
    {
      await setStock(KITCHEN, 'chicken', 50);
      eq('the restocked one is gone', (await banner()).join(','), 'Eggs');
      check('…even though its shortfall history is untouched',
        (await root().collection('ingredient_consumption').doc('sale-2').get()).exists);

      await setStock(KITCHEN, 'eggs', 30);
      eq('restock the rest and the banner disappears entirely', (await banner()).length, 0);
    }

    console.log('\n== Partial and fractional refills count ==');
    {
      await setStock(KITCHEN, 'chicken', 0);
      eq('emptying it again brings it back', (await banner()).join(','), 'Chicken');

      await setStock(KITCHEN, 'chicken', 0.5);
      eq('half a unit is still stock — the kitchen can cook', (await banner()).length, 0);

      // Float noise must not read as stock.
      await setStock(KITCHEN, 'chicken', 1e-12);
      eq('a rounding crumb does NOT count as restocked', (await banner()).join(','), 'Chicken');
      await setStock(KITCHEN, 'chicken', 50);
    }

    console.log('\n== Stock in any kitchen resolves it ==');
    {
      await setStock(KITCHEN, 'beef', 0);
      await logShortfall('sale-3', [
        { ingredientId: 'beef', ingredientName: 'Beef', shortfall: 3 },
      ]);
      eq('empty everywhere → flagged', (await banner()).join(','), 'Beef');

      await setStock(KITCHEN_B, 'beef', 12);
      eq('stock in the annex clears it', (await banner()).length, 0);
      await root().collection('kitchen_ingredient_stock').doc(`${KITCHEN_B}__beef`).delete();
      await root().collection('ingredient_consumption').doc('sale-3').delete();
      await root().collection('kitchen_ingredient_stock').doc(`${KITCHEN}__beef`).delete();
    }

    console.log('\n== The old exclusions still hold ==');
    {
      await setStock(KITCHEN, 'flour', 0);
      await logShortfall('sale-void', [
        { ingredientId: 'flour', ingredientName: 'Flour', shortfall: 5 },
      ], { reversedAt: Timestamp.fromDate(new Date()) });
      eq('a voided sale is history, not a kitchen problem', (await banner()).length, 0);

      await logShortfall('sale-old', [
        { ingredientId: 'flour', ingredientName: 'Flour', shortfall: 5 },
      ], { createdAt: Timestamp.fromDate(new Date(Date.now() - 30 * 864e5)) });
      eq('…and one from last month is out of the window', (await banner()).length, 0);

      await logShortfall('sale-nogap', [
        { ingredientId: 'flour', ingredientName: 'Flour', shortfall: 0 },
      ]);
      eq('a line that took everything it needed is not a shortfall', (await banner()).length, 0);

      await logShortfall('sale-now', [
        { ingredientId: 'flour', ingredientName: 'Flour', shortfall: 2 },
      ]);
      eq('but a real, recent, still-empty one shows', (await banner()).join(','), 'Flour');
    }

    console.log('\n== An ingredient with no stock row at all ==');
    {
      // No kitchen_ingredient_stock doc has ever been written for it. Absent
      // must read as empty, not as "restocked".
      await logShortfall('sale-4', [
        { ingredientId: 'ghost', ingredientName: 'Ginger', shortfall: 1 },
      ]);
      check('it is treated as empty and flagged', (await banner()).includes('Ginger'));
    }
  });

  for (const col of ['ingredient_consumption', 'kitchen_ingredient_stock']) {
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
