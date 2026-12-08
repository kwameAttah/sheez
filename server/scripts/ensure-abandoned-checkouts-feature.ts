#!/usr/bin/env tsx
/**
 * Ensure the `abandoned_checkouts` platform feature exists.
 *
 * This flag is the per-tenant gate for the Abandoned Checkouts module — the
 * shop's recovery board for online orders where the customer chose "pay online"
 * and the money never arrived. It MUST exist in the platform_features catalog
 * (with isDefault:false) so that:
 *   - resolveFeaturesForTenant() includes the key (else it's always undefined
 *     and no tenant ever sees the module), and
 *   - the super-admin Features UI can toggle it per tenant by featureId.
 *
 * Idempotent: re-running is a no-op if the feature already exists.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-abandoned-checkouts-feature.ts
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

const KEY = 'abandoned_checkouts';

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
    name: 'Abandoned Checkouts',
    description:
      'Recovery board for online orders where the customer picked "pay online" and never ' +
      'paid. Those orders stay hidden from the POS, kitchen and delivery as always — this ' +
      'adds a follow-up pipeline (New / Contacted / Cancelled) so the shop can call the ' +
      'customer back, and can accept an unpaid order into the register to collect at the ' +
      'counter. When OFF, the page and its API are unreachable. OWNER/MANAGER only.',
    group: 'ORDERING',
    isDefault: false, // off by default → only tenants the super-admin enables see the module
    sortOrder: 61,
    createdAt: now,
    updatedAt: now,
  });

  console.log(`✓ Created feature "${KEY}" (id: ${ref.id}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed:', err);
  process.exit(1);
});
