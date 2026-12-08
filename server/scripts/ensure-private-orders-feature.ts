#!/usr/bin/env tsx
/**
 * Ensure the `private_orders` platform feature exists.
 *
 * This flag is the per-tenant gate for the Private Ordering module (link-only
 * pre-orders): the admin sidebar/pages and the customer-facing /p/{slug}/{token}
 * API are only available to tenants whose override is ON (toggled from the
 * super-admin portal). It MUST exist in the platform_features catalog (with
 * isDefault:false) so that:
 *   - resolveFeaturesForTenant() includes the key (else it's always undefined
 *     and no tenant ever sees the module), and
 *   - the super-admin Features UI can toggle it per tenant by featureId.
 *
 * Idempotent: re-running is a no-op if the feature already exists.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-private-orders-feature.ts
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

const KEY = 'private_orders';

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
    name: 'Private Ordering (pre-orders)',
    description:
      'Link-only pre-ordering: unguessable customer links with a day calendar, cutoffs, ' +
      'SMS tracking codes and refund-policy cancellations. When OFF, the tenant sees no ' +
      'Private Orders module and private links return 404.',
    group: 'ORDERING',
    isDefault: false, // off by default → only tenants the super-admin enables see the module
    sortOrder: 60,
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
