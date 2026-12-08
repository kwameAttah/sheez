#!/usr/bin/env tsx
/**
 * Seed Smoovie's kitchen ingredients from the owner's opening-stock count sheet
 * (06/07/26, 83 rows). For each row this:
 *   1. creates the ingredient definition (tenants/{t}/ingredients) if missing,
 *      or updates its unit/category if changed — at costPerUnit ₵0 (the sheet has
 *      no prices; fill them in later in the app),
 *   2. sets its opening on-hand stock in Smoovie's kitchen (absolute set via
 *      ingredientService.updateStock — re-run-safe, unlike receiveStock which
 *      would double-add and auto-log a ₵0 expense).
 *
 * Idempotent (dedupe by lowercased name). DRY RUN by default — pass --commit to
 * write. Resolves the tenant by slug (never hardcodes the id); creates a
 * "Main Kitchen" if the tenant has none.
 *
 * Usage (from server/):
 *   npx tsx scripts/seed-smoovie-ingredients.ts                 # dry run
 *   npx tsx scripts/seed-smoovie-ingredients.ts --commit        # write
 *   npx tsx scripts/seed-smoovie-ingredients.ts --tenant=<id> --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { ingredientService } from '../src/services/ingredient.service.js';
import { kitchenService } from '../src/services/kitchen.service.js';
import { IngredientUnit, IngredientCategory } from '../src/constants/enums.js';

const TENANT_SLUG = 'smoovie';
const TENANT_ARG = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const DRY_RUN = !process.argv.includes('--commit');

type Row = {
  name: string;
  unit: IngredientUnit;
  category: IngredientCategory;
  stock: number;
};

const U = IngredientUnit;
const C = IngredientCategory;

// name · unit · category · opening stock (from the sheet; costPerUnit = ₵0 for all).
// Units are best-guess where the sheet omits them — bulk-edit here before --commit.
const INGREDIENTS: Row[] = [
  // PACKAGING
  { name: '60 Cedis pack', unit: U.PCS, category: C.PACKAGING, stock: 39 },
  { name: '80 Cedis pack', unit: U.PCS, category: C.PACKAGING, stock: 7 },
  { name: '100 Cedis pack', unit: U.PCS, category: C.PACKAGING, stock: 15 },
  { name: 'White pack (S)', unit: U.PCS, category: C.PACKAGING, stock: 29 },
  { name: 'White pack (B)', unit: U.PCS, category: C.PACKAGING, stock: 35 },
  { name: 'Smoovie rubber', unit: U.PCS, category: C.PACKAGING, stock: 0 },
  { name: 'Graphic', unit: U.PCS, category: C.PACKAGING, stock: 65 },
  { name: 'Shito container', unit: U.PCS, category: C.PACKAGING, stock: 91 },
  { name: 'Boba cups', unit: U.PCS, category: C.PACKAGING, stock: 51 },
  { name: 'Smoovie paper', unit: U.PCS, category: C.PACKAGING, stock: 171 },
  { name: 'Pizza box (S)', unit: U.PCS, category: C.PACKAGING, stock: 11 },
  { name: 'Pizza box (M)', unit: U.PCS, category: C.PACKAGING, stock: 1 },
  { name: 'Coleslaw container', unit: U.PCS, category: C.PACKAGING, stock: 114 },
  { name: 'Paper bag', unit: U.PCS, category: C.PACKAGING, stock: 79 },
  { name: 'White rubber', unit: U.PCS, category: C.PACKAGING, stock: 1.5 },
  { name: 'Smoovie stickers', unit: U.PCS, category: C.PACKAGING, stock: 0.5 },
  { name: 'Stew bowl', unit: U.PCS, category: C.PACKAGING, stock: 21 },

  // DISPOSABLES
  { name: 'Spoons', unit: U.PCS, category: C.DISPOSABLES, stock: 58 },
  { name: 'Fork', unit: U.PCS, category: C.DISPOSABLES, stock: 36 },
  { name: 'Boba straw', unit: U.PCS, category: C.DISPOSABLES, stock: 40 },
  { name: 'Matches', unit: U.PCS, category: C.DISPOSABLES, stock: 0.5 },
  { name: 'Towel', unit: U.PCS, category: C.DISPOSABLES, stock: 2 },

  // PROTEIN
  { name: 'Beef', unit: U.KG, category: C.PROTEIN, stock: 8 },
  { name: 'Sausage', unit: U.PCS, category: C.PROTEIN, stock: 16 },
  { name: 'Turkey wings', unit: U.KG, category: C.PROTEIN, stock: 10 },
  { name: 'Chicken wings', unit: U.KG, category: C.PROTEIN, stock: 32 },
  { name: 'Chicken', unit: U.KG, category: C.PROTEIN, stock: 26 },
  { name: 'Turkey tail', unit: U.KG, category: C.PROTEIN, stock: 31 },
  { name: 'Burger meat for loaded (100)', unit: U.PCS, category: C.PROTEIN, stock: 7 },
  { name: 'Burger meat for loaded (120)', unit: U.PCS, category: C.PROTEIN, stock: 2 },
  { name: 'Burger meat (chicken)', unit: U.PCS, category: C.PROTEIN, stock: 2 },
  { name: 'Burger meat (beef)', unit: U.PCS, category: C.PROTEIN, stock: 2 },
  { name: 'Gizzard', unit: U.KG, category: C.PROTEIN, stock: 0.5 },
  { name: 'Cow meat', unit: U.KG, category: C.PROTEIN, stock: 1 },
  { name: 'Goat meat', unit: U.KG, category: C.PROTEIN, stock: 2 },
  { name: 'Wele', unit: U.KG, category: C.PROTEIN, stock: 1 },
  { name: 'Snail', unit: U.PCS, category: C.PROTEIN, stock: 10 },

  // SEAFOOD
  { name: 'Tilapia', unit: U.KG, category: C.SEAFOOD, stock: 1 },
  { name: 'Redfish', unit: U.KG, category: C.SEAFOOD, stock: 5 },
  { name: 'Crabs', unit: U.PCS, category: C.SEAFOOD, stock: 15 },
  { name: 'Grani', unit: U.KG, category: C.SEAFOOD, stock: 0.5 },
  { name: 'Salmon', unit: U.KG, category: C.SEAFOOD, stock: 1 },

  // PRODUCE
  { name: 'Chilly pepper', unit: U.KG, category: C.PRODUCE, stock: 7 },
  { name: 'Tomatoes', unit: U.KG, category: C.PRODUCE, stock: 2 },
  { name: 'Green pepper', unit: U.KG, category: C.PRODUCE, stock: 0.5 },
  { name: 'Garden eggs', unit: U.KG, category: C.PRODUCE, stock: 1 },
  { name: 'Potatoes', unit: U.KG, category: C.PRODUCE, stock: 0.5 },
  { name: 'Cocoyam', unit: U.KG, category: C.PRODUCE, stock: 0.5 },
  { name: 'Kontomire', unit: U.PCS, category: C.PRODUCE, stock: 1 },
  { name: 'Yam', unit: U.PCS, category: C.PRODUCE, stock: 79 },

  // PANTRY & CANNED
  { name: 'Tin tomatoes', unit: U.PCS, category: C.PANTRY, stock: 3.5 },
  { name: 'Sardine', unit: U.PCS, category: C.PANTRY, stock: 1 },
  { name: 'Tuna fish', unit: U.PCS, category: C.PANTRY, stock: 1 },
  { name: 'Can beef', unit: U.PCS, category: C.PANTRY, stock: 5 },
  { name: 'Baked beans', unit: U.PCS, category: C.PANTRY, stock: 2 },
  { name: 'Sweet corn', unit: U.PCS, category: C.PANTRY, stock: 0.5 },
  { name: 'Palmnut paste', unit: U.PCS, category: C.PANTRY, stock: 1 },

  // STAPLES
  { name: 'Noodles', unit: U.PCS, category: C.STAPLES, stock: 5 },
  { name: 'Spaghetti', unit: U.PCS, category: C.STAPLES, stock: 2.5 },
  { name: 'Corn dough', unit: U.KG, category: C.STAPLES, stock: 1 },
  { name: 'Cassava dough', unit: U.KG, category: C.STAPLES, stock: 1 },
  { name: 'Soft flour', unit: U.KG, category: C.STAPLES, stock: 1.5 },
  { name: 'T.2 Flour', unit: U.KG, category: C.STAPLES, stock: 1.5 },
  { name: 'Hard flour', unit: U.KG, category: C.STAPLES, stock: 0.5 },
  { name: 'White bean', unit: U.KG, category: C.STAPLES, stock: 0.5 },
  { name: 'Red bean', unit: U.KG, category: C.STAPLES, stock: 0.5 },

  // DAIRY & EGGS
  { name: 'Eggs', unit: U.CRATE, category: C.DAIRY, stock: 19 },
  { name: 'Milk', unit: U.CARTON, category: C.DAIRY, stock: 1.5 },
  { name: 'Cheese', unit: U.PCS, category: C.DAIRY, stock: 1 },
  { name: 'Margarine', unit: U.PCS, category: C.DAIRY, stock: 0.5 },

  // CONDIMENTS & SAUCES
  { name: 'Jollof stew', unit: U.PCS, category: C.CONDIMENTS, stock: 1 },
  { name: 'Shito', unit: U.KG, category: C.CONDIMENTS, stock: 4 },

  // BEVERAGE & BOBA
  { name: 'Boba pearls', unit: U.KG, category: C.BEVERAGE, stock: 21 },

  // PREPARED ITEMS
  { name: 'Fried rice', unit: U.PCS, category: C.PREPARED, stock: 4 },
  { name: 'Jollof', unit: U.PCS, category: C.PREPARED, stock: 14 },
  { name: 'Plain rice', unit: U.PCS, category: C.PREPARED, stock: 2 },
  { name: 'Cheese burger', unit: U.PCS, category: C.PREPARED, stock: 168 },
  { name: 'Fries (100)', unit: U.PCS, category: C.PREPARED, stock: 7.5 },
  { name: 'Fries (120)', unit: U.PCS, category: C.PREPARED, stock: 5 },
  { name: 'Burger bread', unit: U.PCS, category: C.PREPARED, stock: 0 },
  { name: 'Shawarma wraps', unit: U.PCS, category: C.PREPARED, stock: 0 },
  { name: 'Spring rolls', unit: U.PCS, category: C.PREPARED, stock: 133 },
  { name: 'Samosa', unit: U.PCS, category: C.PREPARED, stock: 0 },
];

async function main() {
  const db = appDb();
  let tenantId = TENANT_ARG;
  if (!tenantId) {
    const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
    if (snap.empty) {
      console.error(`Tenant with slug "${TENANT_SLUG}" not found. Provision it first.`);
      process.exit(1);
    }
    tenantId = snap.docs[0].id;
  }

  console.log(
    `Seeding ${INGREDIENTS.length} ingredients for tenant ${tenantId} (${TENANT_SLUG})` +
      (DRY_RUN ? '  [DRY RUN — no writes]' : ''),
  );

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      // Resolve-or-create the kitchen we set opening stock into.
      const kitchens = await kitchenService.list();
      let kitchen = kitchens[0];
      if (!kitchen) {
        console.log('  No kitchen found → creating "Main Kitchen"');
        if (!DRY_RUN) {
          kitchen = await kitchenService.create({ name: 'Main Kitchen' });
        } else {
          // Dry-run placeholder so the loop below can still narrate stock sets.
          kitchen = { id: '<dry-run-kitchen>', name: 'Main Kitchen' } as typeof kitchen;
        }
      }
      console.log(`  Kitchen: ${kitchen.name} (${kitchen.id})\n`);

      // Existing ingredients, keyed by lowercased name, for idempotent upserts.
      const existing = await ingredientService.list({ limit: 1000 });
      const byName = new Map(existing.data.map((i: any) => [i.name.trim().toLowerCase(), i]));

      let created = 0;
      let updated = 0;
      let unchanged = 0;
      let stockSet = 0;

      for (const row of INGREDIENTS) {
        const key = row.name.toLowerCase();
        let ing = byName.get(key);

        if (!ing) {
          if (!DRY_RUN) {
            ing = await ingredientService.create({
              name: row.name,
              unit: row.unit,
              costPerUnit: 0,
              category: row.category,
            });
            byName.set(key, ing);
          }
          console.log(`  + ${row.name}  [${row.category}] ${row.unit}  stock ${row.stock}`);
          created++;
        } else {
          const unitChanged = ing.unit !== row.unit;
          const catChanged = (ing.category ?? null) !== row.category;
          if (unitChanged || catChanged) {
            if (!DRY_RUN) {
              await ingredientService.update(ing.id, {
                unit: row.unit,
                category: row.category,
              });
            }
            console.log(
              `  ~ ${row.name}  ${ing.unit}->${row.unit}  ` +
                `${ing.category ?? '∅'}->${row.category}`,
            );
            updated++;
          } else {
            unchanged++;
          }
        }

        // Absolute-set opening stock (skip in dry run / when we have no real id).
        if (!DRY_RUN && ing) {
          await ingredientService.updateStock({
            kitchenId: kitchen.id,
            ingredientId: ing.id,
            currentStock: row.stock,
            minStock: 0,
          });
          stockSet++;
        }
      }

      console.log(
        `\nDone. created=${created} updated=${updated} unchanged=${unchanged} ` +
          `stockSet=${stockSet} total=${INGREDIENTS.length}` +
          (DRY_RUN ? '  (dry run — nothing written)' : ''),
      );
    },
  );

  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
