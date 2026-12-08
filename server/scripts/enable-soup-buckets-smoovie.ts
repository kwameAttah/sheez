#!/usr/bin/env tsx
/**
 * Enable the `soup_buckets` platform feature for the Smoovie tenant (or
 * --tenant=<id>).
 *
 * Buckets on the public storefront are DOUBLE-gated (mirrors gifts/feedback):
 *   1. the `soup_buckets` platform entitlement — a super-admin action, written
 *      here as a tenant_features override, AND
 *   2. the tenant's `publicShowBuckets` storefront toggle (set on by the menu
 *      seed / flippable in the Flutter admin).
 * Both must be ON for the Soups & Stew Buckets section to appear.
 *
 * This writes the tenant_features override that
 * feature.service.ts#resolveFeaturesForTenant reads (deterministic id
 * `${tenantId}__${featureId}`, matching the ETL + super-admin toggle path).
 *
 * Requires that scripts/ensure-soup-buckets-feature.ts has run first (the
 * platform_features doc must exist). Idempotent; supports --dry-run.
 *
 * Usage:
 *   cd server && npx tsx scripts/enable-soup-buckets-smoovie.ts
 *   cd server && npx tsx scripts/enable-soup-buckets-smoovie.ts --tenant=<tenantId>
 *   cd server && npx tsx scripts/enable-soup-buckets-smoovie.ts --dry-run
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

const FEATURE_KEY = 'soup_buckets';
const DEFAULT_SLUG = 'smoovie';
const dryRun = process.argv.includes('--dry-run');
const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];

const tfId = (tenantId: string, featureId: string) => `${tenantId}__${featureId}`;

async function main() {
  const db = appDb();

  // Resolve the platform feature id (created by ensure-soup-buckets-feature.ts).
  const featSnap = await db
    .collection('platform_features')
    .where('key', '==', FEATURE_KEY)
    .limit(1)
    .get();
  if (featSnap.empty) {
    console.error(
      `Feature "${FEATURE_KEY}" not found. Run scripts/ensure-soup-buckets-feature.ts first.`,
    );
    process.exit(1);
  }
  const featureId = featSnap.docs[0].id;

  // Resolve the tenant id (by slug unless --tenant is given).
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
    console.log(`✓ soup_buckets already enabled for tenant ${tenantId} (feature ${featureId}). No changes.`);
    process.exit(0);
  }

  if (dryRun) {
    console.log(`[dry-run] would enable soup_buckets for tenant ${tenantId} (feature ${featureId}).`);
    process.exit(0);
  }

  await ref.set(
    {
      tenantId,
      platformFeatureId: featureId,
      enabled: true,
      enabledBy: 'enable-soup-buckets-smoovie',
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  console.log(`✓ Enabled soup_buckets for tenant ${tenantId} (feature ${featureId}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed:', err);
  process.exit(1);
});
