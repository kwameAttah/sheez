#!/usr/bin/env tsx
/**
 * Delete Smoovie's provisioning-day TEST preparation batches (2026-07-04).
 *
 * Three "Jollof Rice with Chicken" batches (20260704-0002/0003/0004) were
 * cooked while trying out Cooked-batches mode on provisioning day. The store
 * runs FRACTIONAL ("Deduct on sale"), where sales never draw portions from
 * batches — so they sit at "10/10 left" forever and their recipe cost keeps
 * polluting the Preparations stats (the -₵525 "variance" tile). getStats sums
 * every doc regardless of status, so EXPIRING them would not clear the noise;
 * they are test data, so they are deleted outright.
 *
 * Idempotent (matches nothing once deleted). DRY RUN by default — pass
 * --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/clear-smoovie-test-preparations.ts             # dry run
 *   npx tsx scripts/clear-smoovie-test-preparations.ts --commit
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
const TEST_BATCH_PREFIX = '20260704-';

async function main() {
  const db = appDb();
  const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (snap.empty) {
    console.error(`Tenant with slug "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }
  const tenantId = snap.docs[0].id;
  console.log(`Clearing test preparations for tenant ${tenantId}${DRY_RUN ? '  [DRY RUN — no writes]' : ''}`);

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const root = getTenantRoot();
      const preps = await root
        .collection('preparations')
        .where('batchNumber', '>=', TEST_BATCH_PREFIX)
        .where('batchNumber', '<', TEST_BATCH_PREFIX + '\uf8ff')
        .get();
      if (preps.empty) {
        console.log('  nothing to delete — already clean.');
        return;
      }
      for (const doc of preps.docs) {
        const d = doc.data();
        console.log(
          `  - ${d.batchNumber}  ${d.productName ?? d.recipeName ?? '?'}  ` +
            `${d.quantityLeft}/${d.quantityMade ?? '?'} left  status=${d.status}`,
        );
        if (!DRY_RUN) await doc.ref.delete();
      }
      console.log(`  ${DRY_RUN ? 'would delete' : 'deleted'}: ${preps.size}`);
    },
  );
  console.log(DRY_RUN ? 'Dry run complete. Re-run with --commit.' : 'Done.');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
