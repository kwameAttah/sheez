#!/usr/bin/env tsx
/**
 * Normalize every recipe to `yield = 1`, i.e. its ingredient lines describe what
 * ONE sold product consumes.
 *
 * Why: the recipe UI is now just [menu product → ingredients], with no "yield
 * per cook" field. Every consumer (FRACTIONAL sale deduction, preparation
 * cooking, recipe cost, the food-cost report) computes `line.quantity / yield`,
 * so a legacy batch recipe (yield 10, "3kg rice") must become a per-portion one
 * (yield 1, "0.3kg rice") or it would over-deduct 10x once yield stops being
 * editable.
 *
 * For each recipe with yield > 1: divide every line quantity by the old yield,
 * set yield = 1, then re-cost it. Recipes already at yield <= 1 are untouched,
 * so this is idempotent — a second run reports 0 changes.
 *
 * Also REPORTS (never mutates) two data problems worth a human decision:
 *   - orphaned recipes whose productId points at a deleted product
 *   - recipes with no product at all
 *
 * DRY RUN by default — pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/migrate-recipes-per-portion.ts                  # all tenants, dry run
 *   npx tsx scripts/migrate-recipes-per-portion.ts --commit
 *   npx tsx scripts/migrate-recipes-per-portion.ts --tenant=<slug|id> --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { recipeService } from '../src/services/recipe.service.js';

const TENANT_ARG = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const DRY_RUN = !process.argv.includes('--commit');

/** Avoid 3/10 === 0.30000000000000004 style noise in stored quantities. */
function round6(n: number) {
  return Math.round(n * 1e6) / 1e6;
}

async function main() {
  const db = appDb();

  const tenantSnap = await db.collection('tenants').get();
  const tenants = tenantSnap.docs.filter((d) => {
    if (!TENANT_ARG) return true;
    return d.id === TENANT_ARG || (d.data() as { slug?: string }).slug === TENANT_ARG;
  });
  if (tenants.length === 0) {
    console.error(`No tenant matched "${TENANT_ARG}".`);
    process.exit(1);
  }

  console.log(
    `Normalizing recipes to yield=1 across ${tenants.length} tenant(s)` +
      (DRY_RUN ? '  [DRY RUN — no writes]' : ''),
  );

  let rescaled = 0;
  let alreadyOk = 0;
  const warnings: string[] = [];

  for (const t of tenants) {
    const tenantId = t.id;
    const tenantSlug = (t.data() as { slug?: string }).slug ?? tenantId;

    const recipesCol = db.collection('tenants').doc(tenantId).collection('recipes');
    const recipes = await recipesCol.get();
    if (recipes.empty) continue;

    console.log(`\nTENANT ${tenantSlug} — ${recipes.size} recipe(s)`);

    await tenantStorage.run(
      { tenantId, tenantSlug } as Parameters<typeof tenantStorage.run>[0],
      async () => {
        for (const doc of recipes.docs) {
          const data = doc.data() as {
            name: string;
            yield?: number;
            productId?: string | null;
            ingredients?: Array<{ ingredientName: string | null; quantity: number; unit: string }>;
          };
          const y = data.yield ?? 1;
          const lines = data.ingredients ?? [];

          // Flag data problems for a human — never auto-fix.
          if (!data.productId) {
            warnings.push(`${tenantSlug}: "${data.name}" has NO linked product`);
          } else {
            const p = await db
              .collection('tenants')
              .doc(tenantId)
              .collection('products')
              .doc(data.productId)
              .get();
            if (!p.exists) {
              warnings.push(
                `${tenantSlug}: "${data.name}" points at a DELETED product (${data.productId}) — it can never be sold`,
              );
            }
          }

          if (!(y > 1)) {
            alreadyOk++;
            console.log(`  = ${data.name}  (yield ${y}, already per-portion)`);
            continue;
          }

          console.log(`  ~ ${data.name}  yield ${y} -> 1`);
          for (const l of lines) {
            console.log(
              `      ${l.ingredientName}: ${l.quantity} ${l.unit} -> ${round6(l.quantity / y)} ${l.unit}`,
            );
          }

          if (!DRY_RUN) {
            const scaled = lines.map((l) => ({ ...l, quantity: round6(l.quantity / y) }));
            await doc.ref.update({
              ingredients: scaled,
              yield: 1,
              updatedAt: FieldValue.serverTimestamp(),
            });
            // Rebuild embeds + cost-per-portion off the new quantities.
            await recipeService.recalculateCost(doc.id);
          }
          rescaled++;
        }
      },
    );
  }

  if (warnings.length) {
    console.log('\n⚠  Needs a human decision (nothing was changed):');
    warnings.forEach((w) => console.log(`   - ${w}`));
  }

  console.log(
    `\nDone. rescaled=${rescaled} alreadyPerPortion=${alreadyOk}` +
      (DRY_RUN ? '  (dry run — nothing written)' : ''),
  );
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
