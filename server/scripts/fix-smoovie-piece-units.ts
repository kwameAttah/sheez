#!/usr/bin/env tsx
/**
 * Fix Smoovie's piece-vs-weight ingredient units so FRACTIONAL deduction is
 * correct. The RECIPE_Mapping_Doc counts whole PIECES for the proteins/eggs/
 * boba/chilly, but those ingredients were (mistakenly) stocked as KG/CRATE —
 * and FRACTIONAL subtracts the raw line quantity with no unit conversion, so
 * e.g. Assorted Fried Rice deducted 2 KG of chicken per plate instead of 2
 * pieces (observed on orders #565543 #532206 #254057 #206340).
 *
 * What it does (owner-approved 2026-07-20, "the unit was a mistake"):
 *   1. Flips the 9 piece-counted ingredients to PCS:
 *      Beef, Boba pearls, Chicken, Chicken wings, Chilly pepper, Eggs,
 *      Goat meat, Tilapia, Turkey tail.
 *   2. Zeroes their kitchen_ingredient_stock counters (currentStock,
 *      totalReceived, totalConsumed) — the old KG numbers are meaningless in
 *      pieces; staff re-enters fresh PIECE counts via Kitchen → Receive stock.
 *   3. Relabels their embedded recipe-line `unit` to PCS (display/costing only;
 *      deduction ignores it, but the editor should stop saying "2 KG").
 *   4. Jollof Rice with Fried or Grilled Chicken (Medium) is the one recipe
 *      authored in real weights — its 0.25 KG chicken line becomes 1 PCS; its
 *      Onions/Rice/Tomatoes/Vegetable Oil weight lines are left untouched.
 *
 * Idempotent: re-running finds nothing left to change. DRY RUN by default —
 * pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/fix-smoovie-piece-units.ts             # dry run
 *   npx tsx scripts/fix-smoovie-piece-units.ts --commit
 *   npx tsx scripts/fix-smoovie-piece-units.ts --tenant=<id> --commit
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
const TENANT_ARG = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const DRY_RUN = !process.argv.includes('--commit');

const FLIP_NAMES = new Set([
  'beef',
  'boba pearls',
  'chicken',
  'chicken wings',
  'chilly pepper',
  'eggs',
  'goat meat',
  'tilapia',
  'turkey tail',
]);

type Line = Record<string, unknown> & { ingredientId?: string; quantity?: number; unit?: string };

async function main() {
  const db = appDb();
  let tenantId = TENANT_ARG;
  if (!tenantId) {
    const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
    if (snap.empty) {
      console.error(`Tenant with slug "${TENANT_SLUG}" not found.`);
      process.exit(1);
    }
    tenantId = snap.docs[0].id;
  }
  console.log(`Fixing piece units for tenant ${tenantId}${DRY_RUN ? '  [DRY RUN — no writes]' : ''}`);

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const root = getTenantRoot();

      // ── 1. Ingredients → PCS ────────────────────────────────────────────
      const ingSnap = await root.collection('ingredients').get();
      const flip = new Map<string, string>(); // id → name
      let chickenId = '';
      for (const doc of ingSnap.docs) {
        const name = String(doc.get('name') ?? '');
        if (!FLIP_NAMES.has(name.trim().toLowerCase())) continue;
        flip.set(doc.id, name);
        if (name.trim().toLowerCase() === 'chicken') chickenId = doc.id;
        const unit = doc.get('unit');
        if (unit === 'PCS') {
          console.log(`  = ${name}: already PCS`);
          continue;
        }
        console.log(`  ~ ${name}: ${unit} → PCS`);
        if (!DRY_RUN) await doc.ref.update({ unit: 'PCS' });
      }
      if (flip.size !== FLIP_NAMES.size) {
        const found = new Set([...flip.values()].map((n) => n.toLowerCase()));
        const missing = [...FLIP_NAMES].filter((n) => !found.has(n));
        console.error(`Missing ingredients: ${missing.join(', ')} — aborting.`);
        process.exit(1);
      }

      // ── 2. Zero their per-kitchen stock counters ────────────────────────
      for (const [iid, name] of flip) {
        const rows = await root
          .collection('kitchen_ingredient_stock')
          .where('ingredientId', '==', iid)
          .get();
        for (const row of rows.docs) {
          const cur = row.get('currentStock') ?? 0;
          console.log(`  ~ stock ${name} (${row.id}): ${cur} → 0`);
          if (!DRY_RUN) {
            await row.ref.update({ currentStock: 0, totalReceived: 0, totalConsumed: 0 });
          }
        }
      }

      // ── 3. Relabel recipe lines (+ jollof chicken 0.25 → 1 PCS) ─────────
      const recSnap = await root.collection('recipes').get();
      let touched = 0;
      for (const doc of recSnap.docs) {
        const lines = (doc.get('ingredients') ?? []) as Line[];
        let changed = false;
        for (const line of lines) {
          if (!line.ingredientId || !flip.has(line.ingredientId)) continue;
          if (line.unit !== 'PCS') {
            line.unit = 'PCS';
            changed = true;
          }
          // The one weight-authored chicken line (Jollof Medium): ¼ KG ≙ 1 piece.
          if (line.ingredientId === chickenId && line.quantity === 0.25) {
            console.log(`  ~ ${doc.get('productName')}: chicken 0.25 → 1`);
            line.quantity = 1;
            changed = true;
          }
        }
        if (!changed) continue;
        touched++;
        if (!DRY_RUN) await doc.ref.update({ ingredients: lines });
      }
      console.log(`  recipes relabeled: ${touched}`);
    },
  );
  console.log(DRY_RUN ? 'Dry run complete. Re-run with --commit.' : 'Done.');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
