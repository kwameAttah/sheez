#!/usr/bin/env tsx
/**
 * Ensure the `kitchen_orders` platform feature exists (ON by default).
 *
 * This flag routes newly created POS sales and online/delivery orders to the
 * Kitchen Display (KDS). It MUST exist in the platform_features catalog so that:
 *   - resolveFeaturesForTenant() includes the key (else featureFlagService
 *     .isEnabled('kitchen_orders') is always `false`, every order is stamped
 *     `kitchenStatus: SERVED` on creation, and nothing ever reaches the KDS), and
 *   - the super-admin Features UI can toggle it per tenant by featureId.
 *
 * isDefault is `true`: every tenant gets the Kitchen Display by default. Existing
 * tenants have no override for this brand-new feature, so they resolve to the
 * default (on); a non-kitchen shop can be turned OFF per-tenant from the
 * super-admin portal.
 *
 * Idempotent: re-running is a no-op if the feature already exists (matched on
 * `key`), so it never clobbers an existing isDefault/override.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-kitchen-orders-feature.ts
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

const KEY = 'kitchen_orders';

async function main() {
  const col = appDb().collection('platform_features');
  const existing = await col.where('key', '==', KEY).limit(1).get();

  if (!existing.empty) {
    const doc = existing.docs[0];
    console.log(`✓ Feature "${KEY}" already exists (id: ${doc.id}). No changes.`);
    process.exit(0);
  }

  const now = FieldValue.serverTimestamp();
  const ref = col.doc();
  await ref.set({
    key: KEY,
    name: 'Kitchen Display',
    description:
      'When ON, new POS and online orders are routed to the Kitchen Display (KDS) with status NEW. When OFF, orders are marked served on creation and bypass the kitchen queue.',
    group: 'POS',
    isDefault: true, // on by default → every tenant gets the KDS; disable per-tenant in super-admin
    sortOrder: 100,
    createdAt: now,
    updatedAt: now,
  });

  console.log(`✓ Created feature "${KEY}" (id: ${ref.id}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed to ensure kitchen_orders feature:', err);
  process.exit(1);
});
