#!/usr/bin/env tsx
/**
 * Ensure the `custom_domain` platform feature exists.
 *
 * This flag is the per-tenant, paid-add-on gate for custom domains (tenant
 * white-label — running the whole app on the tenant's own host, e.g.
 * app.acme.com). Provisioning is platform-staff only: the super-admin custom
 * domain endpoints (POST /super-admin/tenants/:id/custom-domain*) refuse to
 * attach a host unless this feature resolves ON for the tenant. It MUST exist in
 * the platform_features catalog (with isDefault:false) so that:
 *   - resolveFeaturesForTenant() includes the key (else it's always undefined
 *     and attachDomain() 403s for every tenant), and
 *   - the super-admin Features UI can toggle it per tenant by featureId.
 *
 * Idempotent: re-running is a no-op if the feature already exists.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-custom-domain-feature.ts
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

const KEY = 'custom_domain';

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
    name: 'Custom domain (white-label)',
    description:
      'Run the whole app on the tenant\'s own host (e.g. app.acme.com): staff POS/admin + ' +
      'customer ordering + branded SMS/email/Paystack links. Platform-staff provisioned ' +
      '(Firebase Hosting attach + Auth authorized domain). When OFF, attaching a domain is refused.',
    group: 'PLATFORM',
    isDefault: false, // paid add-on → only tenants the super-admin enables can attach a domain
    sortOrder: 70,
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
