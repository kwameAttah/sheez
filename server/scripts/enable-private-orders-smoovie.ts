#!/usr/bin/env tsx
/**
 * Enable the `private_orders` platform feature (Gate A) for the Smoovie tenant
 * (or --tenant=<id>). This makes the Flutter "Pre-Orders" admin section visible
 * for the tenant; the module still stays customer-dark until the admin flips the
 * master toggle in Pre-Orders → Settings (Gate B, settings/private_ordering.enabled).
 *
 * Writes the tenant_features override that feature.service.ts#resolveFeaturesForTenant
 * reads (deterministic id `${tenantId}__${featureId}`). Requires
 * scripts/ensure-private-orders-feature.ts to have run first. Idempotent; --dry-run.
 *
 * Usage:
 *   cd server && npx tsx scripts/enable-private-orders-smoovie.ts
 *   cd server && npx tsx scripts/enable-private-orders-smoovie.ts --tenant=<id> --dry-run
 *
 * Requires sheez ADC.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const FEATURE_KEY = 'private_orders';
const DEFAULT_SLUG = 'smoovie';
const dryRun = process.argv.includes('--dry-run');
const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];

const tfId = (tenantId: string, featureId: string) => `${tenantId}__${featureId}`;

async function main() {
  const db = appDb();

  const featSnap = await db
    .collection('platform_features')
    .where('key', '==', FEATURE_KEY)
    .limit(1)
    .get();
  if (featSnap.empty) {
    console.error(
      `Feature "${FEATURE_KEY}" not found. Run scripts/ensure-private-orders-feature.ts first.`,
    );
    process.exit(1);
  }
  const featureId = featSnap.docs[0].id;

  let tenantId = argTenant;
  if (!tenantId) {
    const tSnap = await db
      .collection('tenants')
      .where('slug', '==', DEFAULT_SLUG)
      .limit(1)
      .get();
    if (tSnap.empty) {
      console.error(`Tenant slug "${DEFAULT_SLUG}" not found. Pass --tenant=<id>.`);
      process.exit(1);
    }
    tenantId = tSnap.docs[0].id;
  }

  const ref = db.collection('tenant_features').doc(tfId(tenantId, featureId));
  const existing = await ref.get();
  if (existing.exists && (existing.data() as { enabled?: boolean }).enabled === true) {
    console.log(`✓ private_orders already enabled for tenant ${tenantId} (feature ${featureId}). No changes.`);
    process.exit(0);
  }

  if (dryRun) {
    console.log(`[dry-run] would enable private_orders for tenant ${tenantId} (feature ${featureId}).`);
    process.exit(0);
  }

  await ref.set(
    {
      tenantId,
      platformFeatureId: featureId,
      enabled: true,
      enabledBy: 'enable-private-orders-smoovie',
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  console.log(`✓ Enabled private_orders for tenant ${tenantId} (feature ${featureId}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed:', err);
  process.exit(1);
});
