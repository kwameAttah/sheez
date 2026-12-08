#!/usr/bin/env tsx
/**
 * One-time, idempotent seed of the default "All customers" SMS audience segment.
 *
 * The SMS campaign composer lists customer_segments; with none, the audience
 * picker is empty and a campaign can't even be created (create requires >=1
 * segment). New tenants get this seeded at provisioning
 * (tenant-provisioning.service.ts); this backfills existing tenants.
 *
 * For each tenant (or one via --tenant=<id>): if no ALL-type segment exists,
 * create "All customers" with customerCount = opted-in customer count. The ALL
 * segment resolves to every customer with smsOptIn == true at send time.
 * Re-running is safe (skips tenants that already have an ALL segment).
 *
 * Usage:
 *   cd server && npx tsx scripts/seed-default-segment.ts            # all tenants
 *   cd server && npx tsx scripts/seed-default-segment.ts --tenant=<tenantId>
 *   cd server && npx tsx scripts/seed-default-segment.ts --dry-run
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS or
 * `gcloud auth application-default login`).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const dryRun = process.argv.includes('--dry-run');

function tenantRoot(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

async function seedTenant(tenantId: string, slug?: string) {
  console.log(`  [${slug ?? tenantId}]`);
  const segments = tenantRoot(tenantId).collection('customer_segments');

  // Idempotent: a single ALL segment is all that's needed to unblock the picker.
  const existing = await segments.where('type', '==', 'ALL').limit(1).get();
  if (!existing.empty) {
    console.log('    = ALL segment already exists, skipping');
    return;
  }

  const optedIn = await tenantRoot(tenantId)
    .collection('customers')
    .where('smsOptIn', '==', true)
    .count()
    .get();
  const customerCount = optedIn.data().count;

  if (!dryRun) {
    const now = FieldValue.serverTimestamp();
    await segments.doc().set({
      name: 'All customers',
      nameLower: 'all customers',
      type: 'ALL',
      description: 'Everyone who has opted in to SMS.',
      tierId: null,
      tierName: null,
      tierColor: null,
      groupId: null,
      groupName: null,
      rules: null,
      customerCount,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
  }
  console.log(`    + "All customers" segment created (${customerCount} opted-in)`);
}

async function main() {
  console.log(`Seed default SMS segment${dryRun ? ' (DRY RUN)' : ''}`);
  if (argTenant) {
    const doc = await tenantRoot(argTenant).get();
    if (!doc.exists) throw new Error(`Tenant ${argTenant} not found`);
    await seedTenant(argTenant, (doc.data() as { slug?: string }).slug);
  } else {
    const tenants = await appDb().collection('tenants').get();
    console.log(`Found ${tenants.size} tenant(s)`);
    for (const t of tenants.docs) {
      await seedTenant(t.id, (t.data() as { slug?: string }).slug);
    }
  }
  console.log('Done.');
}

main().catch((err) => {
  console.error('Fatal error:', err);
  process.exit(1);
});
