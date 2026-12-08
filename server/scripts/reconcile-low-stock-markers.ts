#!/usr/bin/env tsx
/**
 * Rebuild the low-stock markers from the products that are the truth.
 *
 * `tenants/{t}/aggregates/low_stock_items/items` is a denormalised list kept by
 * the `onProductWritten` Cloud Function, and the dashboard's "Low stock" figure
 * is literally a `.count()` of it. That means the collection can only ever be as
 * correct as every write that has ever touched it — and when the trigger's rule
 * was wrong, the markers stayed wrong for products nobody edited afterwards.
 *
 * That is exactly what happened: the trigger didn't check `trackStock`, so a
 * restaurant's cooked dishes (opted out of stock counting, resting at quantity 0
 * and minStock 0 — `0 <= 0`) were all marked low. One store read 147 while its
 * Inventory page, which computes live, read 8. Fixing the trigger only helps a
 * product the next time someone edits it, so the existing markers need this.
 *
 * Idempotent and safe to re-run — it recomputes the whole set and converges.
 * Keep it around: it is the repair tool if the trigger ever drifts again, and
 * the thing to run after any bulk product import that bypassed the trigger.
 *
 * Usage:
 *   cd server && npx tsx scripts/reconcile-low-stock-markers.ts --dry-run
 *   cd server && npx tsx scripts/reconcile-low-stock-markers.ts
 *   cd server && npx tsx scripts/reconcile-low-stock-markers.ts --tenant=<id>
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS or `gcloud auth
 * application-default login`).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { isLowStockProduct } from '../src/lib/low-stock.js';

const args = process.argv.slice(2);
const DRY_RUN = args.includes('--dry-run');
const ONLY_TENANT = args.find((a) => a.startsWith('--tenant='))?.split('=')[1];

interface ProductDoc {
  name?: string | null;
  sku?: string | null;
  quantity?: number;
  minStock?: number;
  isActive?: boolean;
  trackStock?: boolean;
  categoryId?: string | null;
  categoryName?: string | null;
}

/**
 * Recompute one tenant's markers from its products. Exported so the emulator
 * test drives THIS function rather than a copy of it — a repair tool that isn't
 * the thing under test is just another place for the rule to drift.
 */
export async function reconcileTenantMarkers(
  tenantId: string,
  opts: { dryRun?: boolean; log?: (msg: string) => void } = {}
) {
  const dryRun = opts.dryRun ?? false;
  const log = opts.log ?? (() => {});
  const root = appDb().collection('tenants').doc(tenantId);
  const markersCol = root.collection('aggregates').doc('low_stock_items').collection('items');

  const [productSnap, markerSnap] = await Promise.all([
    root.collection('products').get(),
    markersCol.get(),
  ]);

  const shouldHaveMarker = new Map<string, ProductDoc>();
  for (const d of productSnap.docs) {
    const data = d.data() as ProductDoc;
    if (isLowStockProduct(data)) shouldHaveMarker.set(d.id, data);
  }
  const has = new Set(markerSnap.docs.map((d) => d.id));

  const toDelete = markerSnap.docs.filter((d) => !shouldHaveMarker.has(d.id)).map((d) => d.id);
  const toWrite = [...shouldHaveMarker.keys()].filter((id) => !has.has(id));

  // Why each stale marker is going, so a surprising number is explainable
  // rather than something to take on faith.
  const reasons = { untracked: 0, inactive: 0, notLow: 0, productGone: 0 };
  const byId = new Map(productSnap.docs.map((d) => [d.id, d.data() as ProductDoc]));
  for (const id of toDelete) {
    const p = byId.get(id);
    if (!p) reasons.productGone++;
    else if (p.trackStock === false) reasons.untracked++;
    else if (p.isActive !== true) reasons.inactive++;
    else reasons.notLow++;
  }

  if (toDelete.length === 0 && toWrite.length === 0) {
    log(`  ${tenantId}: already correct (${markerSnap.size} markers)`);
    return { changed: false, before: markerSnap.size, after: markerSnap.size, reasons };
  }

  log(
    `  ${tenantId}: ${markerSnap.size} markers → ${shouldHaveMarker.size}` +
      `  (remove ${toDelete.length}, add ${toWrite.length})`
  );
  if (toDelete.length) {
    log(
      `      removing: ${reasons.untracked} not stock-tracked, ` +
        `${reasons.inactive} inactive, ${reasons.notLow} no longer low, ` +
        `${reasons.productGone} product deleted`
    );
  }

  if (dryRun) {
    return { changed: true, before: markerSnap.size, after: shouldHaveMarker.size, reasons };
  }

  for (let i = 0; i < toDelete.length; i += 400) {
    const batch = appDb().batch();
    for (const id of toDelete.slice(i, i + 400)) batch.delete(markersCol.doc(id));
    await batch.commit();
  }
  for (let i = 0; i < toWrite.length; i += 400) {
    const batch = appDb().batch();
    for (const id of toWrite.slice(i, i + 400)) {
      const p = shouldHaveMarker.get(id)!;
      const quantity = p.quantity ?? 0;
      const minStock = p.minStock ?? 0;
      // Same shape the trigger writes — readers join on nothing, they render
      // this snapshot directly.
      batch.set(markersCol.doc(id), {
        productId: id,
        name: p.name ?? null,
        sku: p.sku ?? null,
        quantity,
        minStock,
        deficit: minStock - quantity,
        categoryId: p.categoryId ?? null,
        categoryName: p.categoryName ?? null,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  return { changed: true, before: markerSnap.size, after: shouldHaveMarker.size, reasons };
}

async function main() {
  console.log(
    `Reconciling low-stock markers${DRY_RUN ? ' (DRY RUN — no writes)' : ''}` +
      `${ONLY_TENANT ? ` for tenant ${ONLY_TENANT}` : ' for every tenant'}\n`
  );

  const tenantIds = ONLY_TENANT
    ? [ONLY_TENANT]
    : (await appDb().collection('tenants').get()).docs.map((d) => d.id);

  let changed = 0;
  for (const id of tenantIds) {
    try {
      const r = await reconcileTenantMarkers(id, {
        dryRun: DRY_RUN,
        log: (m) => console.log(m),
      });
      if (r.changed) changed++;
    } catch (err) {
      console.error(`  ${id}: FAILED — ${(err as Error).message}`);
    }
  }

  console.log(
    `\n${DRY_RUN ? 'Would change' : 'Changed'} ${changed} of ${tenantIds.length} tenant(s).`
  );
  process.exit(0);
}

// CLI only — importing this module (the emulator test does) must not run it.
if (require.main === module) {
  main().catch((err) => {
    console.error('Failed:', err);
    process.exit(1);
  });
}
