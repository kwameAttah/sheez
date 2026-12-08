#!/usr/bin/env tsx
/**
 * Turn OFF product-level stock tracking for Smoovie's made-to-order items.
 *
 * Cooked dishes have no countable "plates on the shelf" — their truth is the
 * ingredient stock, which FRACTIONAL recipe deduction already handles. But
 * ~all dishes were left with trackStock ON (the default) and quantity 0, so
 * the POS greys them out as "Out of stock" and cashiers cannot ring them.
 *
 * Rule: a product that HAS a recipe is made-to-order → trackStock: false.
 * Tracked products WITHOUT a recipe (bottled drinks etc.) are left alone and
 * listed in the report so genuine unit goods keep their counts.
 *
 * Idempotent. DRY RUN by default — pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/untrack-smoovie-made-to-order.ts             # dry run
 *   npx tsx scripts/untrack-smoovie-made-to-order.ts --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';

const TENANT_SLUG = 'smoovie';
const DRY_RUN = !process.argv.includes('--commit');

async function main() {
  const db = appDb();
  const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (snap.empty) {
    console.error(`Tenant with slug "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }
  const tenantId = snap.docs[0].id;
  console.log(`Untracking made-to-order products for tenant ${tenantId}${DRY_RUN ? '  [DRY RUN — no writes]' : ''}`);

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const root = getTenantRoot();
      const recipeSnap = await root.collection('recipes').get();
      const withRecipe = new Set(
        recipeSnap.docs.map((d) => d.get('productId') as string | undefined).filter(Boolean),
      );

      const prodSnap = await root.collection('products').get();
      const flips: { name: string; cat: string }[] = [];
      const keptTracked: { name: string; cat: string; qty: number }[] = [];
      for (const doc of prodSnap.docs) {
        const d = doc.data();
        const tracked = d.trackStock ?? true; // default is ON
        const cat = d.categoryName ?? d.categoryId ?? '?';
        if (!tracked) continue;
        if (withRecipe.has(doc.id)) {
          flips.push({ name: d.name, cat });
          if (!DRY_RUN) await doc.ref.update({ trackStock: false });
        } else {
          keptTracked.push({ name: d.name, cat, qty: d.quantity ?? 0 });
        }
      }

      const byCat = new Map<string, number>();
      for (const f of flips) byCat.set(f.cat, (byCat.get(f.cat) ?? 0) + 1);
      console.log(`\n${DRY_RUN ? 'Would untrack' : 'Untracked'}: ${flips.length} recipe'd products`);
      for (const [cat, n] of [...byCat.entries()].sort((a, b) => b[1] - a[1])) {
        console.log(`  ${cat}: ${n}`);
      }

      console.log(`\nLeft TRACKED (no recipe — check these are genuine unit goods): ${keptTracked.length}`);
      for (const k of keptTracked.sort((a, b) => a.cat.localeCompare(b.cat) || a.name.localeCompare(b.name))) {
        console.log(`  [${k.cat}] ${k.name}  qty=${k.qty}`);
      }
    },
  );
  console.log(DRY_RUN ? '\nDry run complete. Re-run with --commit.' : '\nDone.');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
