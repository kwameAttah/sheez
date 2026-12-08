#!/usr/bin/env tsx
/**
 * Ensure the `system_update_channel` platform feature exists.
 *
 * This flag is the per-tenant gate for the in-app "Update now" prompt: a tenant
 * is offered the latest released app version only when its override for this
 * feature is ON (toggled from the super-admin portal). It MUST exist in the
 * platform_features catalog (with isDefault:false) so that:
 *   - resolveFeaturesForTenant() includes the key (else it's always undefined
 *     and no tenant ever sees the button), and
 *   - the super-admin Features UI can toggle it per tenant by featureId.
 *
 * Idempotent: re-running is a no-op if the feature already exists.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-system-update-feature.ts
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

const KEY = 'system_update_channel';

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
    name: 'Receive app updates',
    description:
      'When ON, this tenant is offered the latest released app version via an in-app "Update now" prompt. When OFF, the tenant stays pinned to its current version.',
    group: 'SYSTEM',
    isDefault: false, // off by default → non-selected tenants never see the button
    sortOrder: 100,
    createdAt: now,
    updatedAt: now,
  });

  console.log(`✓ Created feature "${KEY}" (id: ${ref.id}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed to ensure system_update_channel feature:', err);
  process.exit(1);
});
