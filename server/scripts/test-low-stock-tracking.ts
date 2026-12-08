#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY test: an item nobody counts is never "low stock".
 *
 * A restaurant opts its cooked dishes out of stock counting (`trackStock:
 * false`), and those products rest at `quantity 0, minStock 0`. The low-stock
 * rule is `quantity <= minStock`, so `0 <= 0` flagged every single one. The
 * marker trigger — whose collection the dashboard literally `.count()`s — never
 * checked `trackStock`, so one store's dashboard read **147 products running
 * low** while its Inventory page, which computes live, read **8**. 139 of them
 * were Main Meals, Soups and Sides.
 *
 * What this pins:
 *   - the rule itself (lib/low-stock.ts): untracked out, inactive out, and the
 *     two flags compared DIFFERENTLY on purpose (see the file's comment)
 *   - reconcile-low-stock-markers.ts repairs a collection full of bad markers,
 *     converges on a second run, and adds markers that were missing
 *   - after repair the dashboard COUNT and the Stock report LIST agree with
 *     each other and with what the Inventory page computes live — the three
 *     views disagreeing is the whole bug
 *   - the tenant-wide master switch still wins over everything
 *
 * The Cloud Function trigger keeps a verbatim mirror of the rule (it is a
 * separate package and cannot import it); this covers the server half and the
 * repair path.
 *
 * Run it through the emulator, which sets FIRESTORE_EMULATOR_HOST for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-low-stock-tracking.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { isLowStockProduct } from '../src/lib/low-stock.js';
import { reconcileTenantMarkers } from './reconcile-low-stock-markers.js';
import { reportsService } from '../src/services/reports.service.js';
import { dashboardService } from '../src/services/dashboard.service.js';
import { stockService } from '../src/services/stock.service.js';

const TENANT = 'test-low-stock-tracking';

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
const markers = () =>
  root().collection('aggregates').doc('low_stock_items').collection('items');

async function markerIds(): Promise<string[]> {
  return (await markers().get()).docs.map((d) => d.id).sort();
}

/** The buggy marker the old trigger would have written. */
async function writeStaleMarker(id: string, name: string) {
  await markers().doc(id).set({
    productId: id,
    name,
    sku: null,
    quantity: 0,
    minStock: 0,
    deficit: 0,
    categoryId: null,
    categoryName: null,
    updatedAt: FieldValue.serverTimestamp(),
  });
}

async function product(
  id: string,
  over: Record<string, unknown> = {}
) {
  await root()
    .collection('products')
    .doc(id)
    .set({
      name: id,
      sku: id.toUpperCase(),
      isActive: true,
      trackStock: true,
      quantity: 50,
      minStock: 5,
      sellingPriceCents: 1000,
      costPriceCents: 500,
      categoryId: null,
      categoryName: null,
      categoryColor: null,
      createdAt: FieldValue.serverTimestamp(),
      ...over,
    });
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  console.log('\n== The rule itself ==');
  {
    check('a tracked product at or below its minimum is low',
      isLowStockProduct({ isActive: true, trackStock: true, quantity: 2, minStock: 5 }));
    check('…and exactly at the minimum counts',
      isLowStockProduct({ isActive: true, trackStock: true, quantity: 5, minStock: 5 }));
    check('a well-stocked one is not',
      !isLowStockProduct({ isActive: true, trackStock: true, quantity: 50, minStock: 5 }));

    // The bug, in one assertion.
    check('AN UNTRACKED DISH AT 0/0 IS NOT LOW STOCK',
      !isLowStockProduct({ isActive: true, trackStock: false, quantity: 0, minStock: 0 }));
    check('…not even when it looks dramatically short',
      !isLowStockProduct({ isActive: true, trackStock: false, quantity: 0, minStock: 99 }));

    check('an inactive product is not low',
      !isLowStockProduct({ isActive: false, trackStock: true, quantity: 0, minStock: 5 }));

    // The two flags are read differently on purpose — see lib/low-stock.ts.
    check('a product with NO isActive is excluded (every reader queries isActive == true)',
      !isLowStockProduct({ trackStock: true, quantity: 0, minStock: 5 }));
    check('a product with NO trackStock IS tracked (the field post-dates most products)',
      isLowStockProduct({ isActive: true, quantity: 0, minStock: 5 }));
  }

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await root().collection('settings').doc('store').set({
      stockTrackingEnabled: true,
      currency: 'GHS',
      updatedAt: FieldValue.serverTimestamp(),
    });

    // Two real drinks running out, and three cooked dishes nobody counts.
    await product('beer', { quantity: 0, minStock: 5, categoryName: 'Drinks' });
    await product('cider', { quantity: 3, minStock: 5, categoryName: 'Drinks' });
    await product('jollof', { trackStock: false, quantity: 0, minStock: 0, categoryName: 'Main Meals' });
    await product('soup', { trackStock: false, quantity: 0, minStock: 0, categoryName: 'Soups' });
    await product('wings', { trackStock: false, quantity: 0, minStock: 0, categoryName: 'Sides' });
    await product('retired', { isActive: false, quantity: 0, minStock: 5 });
    await product('plenty', { quantity: 80, minStock: 5 });

    console.log('\n== A collection full of the old trigger\'s markers ==');
    {
      // Exactly what production looked like: every dish marked, plus the real ones.
      for (const id of ['beer', 'cider', 'jollof', 'soup', 'wings', 'retired']) {
        await writeStaleMarker(id, id);
      }
      // The two numbers a shop owner sees for the same question, side by side.
      const dashboardSays = (await dashboardService.getStats()).lowStockCount;
      const inventorySays = (
        await stockService.getStockLevels({ lowStockOnly: true })
      ).products.length;
      eq('the dashboard counts every marker', dashboardSays, 6);
      eq('…while Inventory computes the truth', inventorySays, 2);
      check('and so the two screens contradict each other', dashboardSays !== inventorySays);
    }

    console.log('\n== Reconcile repairs it ==');
    {
      const dry = await reconcileTenantMarkers(TENANT, { dryRun: true });
      eq('a dry run reports what it would remove', dry.before, 6);
      eq('…naming the untracked dishes', dry.reasons.untracked, 3);
      eq('…and the inactive product', dry.reasons.inactive, 1);
      eq('a dry run writes NOTHING', (await markerIds()).length, 6);

      const r = await reconcileTenantMarkers(TENANT);
      eq('the repair lands on the real count', r.after, 2);
      eq('only the real ones are left', (await markerIds()).join(','), 'beer,cider');
      eq('the dashboard now counts 2', (await dashboardService.getStats()).lowStockCount, 2);
      eq('the Stock report lists 2', (await reportsService.lowStock()).length, 2);
      eq('…and Inventory still says 2',
        (await stockService.getStockLevels({ lowStockOnly: true })).products.length, 2);

      const listed = (await reportsService.lowStock()).map((i) => i.name).sort();
      eq('no cooked dish survived', listed.join(','), 'beer,cider');
      eq('worst shortfall first', (await reportsService.lowStock())[0].name, 'beer');

      // Running it twice must not thrash the collection.
      const again = await reconcileTenantMarkers(TENANT);
      eq('a second run is a no-op', again.changed, false);

      // A product that genuinely runs out AFTER the repair still gets picked up.
      await product('cider2', { quantity: 1, minStock: 5, categoryName: 'Drinks' });
      const third = await reconcileTenantMarkers(TENANT);
      eq('a newly-low product is added', third.after, 3);
      check('…and it is on the board', (await markerIds()).includes('cider2'));
      await root().collection('products').doc('cider2').delete();
      await reconcileTenantMarkers(TENANT);
      eq('a deleted product loses its marker', (await markerIds()).join(','), 'beer,cider');
    }

    console.log('\n== The live-scan fallback applies the same rule ==');
    {
      // reportsService.lowStock() falls back to scanning products when the
      // marker collection is empty (a fresh tenant, or one whose markers were
      // just cleared). That path had its own inline copy of the rule; it now
      // shares lib/low-stock.ts, so prove it agrees rather than assuming.
      const saved = await markers().get();
      for (const d of saved.docs) await d.ref.delete();
      eq('markers are empty, so the fallback runs', (await markerIds()).length, 0);

      const scanned = await reportsService.lowStock();
      eq('the live scan finds the same two', scanned.length, 2);
      eq('…and no cooked dish', scanned.map((i) => i.name).sort().join(','), 'beer,cider');
      eq('…worst first, like the marker path', scanned[0].name, 'beer');

      await reconcileTenantMarkers(TENANT); // put them back
    }

    console.log('\n== The master switch still wins ==');
    {
      await root().collection('settings').doc('store').set(
        { stockTrackingEnabled: false, updatedAt: FieldValue.serverTimestamp() },
        { merge: true }
      );
      // settingsService caches; the switch is read per call in these services.
      const { settingsService } = await import('../src/services/settings.service.js');
      (settingsService as unknown as { invalidateCache?: () => void }).invalidateCache?.();

      const stats = await dashboardService.getStats();
      eq('a tenant that does not track stock at all reports none', stats.lowStockCount, 0);
      eq('…and the report is empty too', (await reportsService.lowStock()).length, 0);
      check('but the markers were NOT deleted — flipping the switch back restores them',
        (await markerIds()).length === 2);
    }
  });

  for (const col of ['products', 'settings']) {
    const docs = await appDb().collection(`tenants/${TENANT}/${col}`).get();
    await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
  }
  const m = await appDb()
    .collection(`tenants/${TENANT}/aggregates/low_stock_items/items`)
    .get();
  await Promise.all(m.docs.map((d) => d.ref.delete().catch(() => {})));

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
