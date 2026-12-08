#!/usr/bin/env tsx
/**
 * Bootstrap a fresh deployment: the default plan, the first store with its
 * owner login, and the first System Console (platform staff) login.
 *
 * Credentials come from the environment so no password is ever committed:
 *
 *   TENANT_NAME, TENANT_SLUG, OWNER_NAME, OWNER_EMAIL, OWNER_PASSWORD
 *   SYSADMIN_NAME, SYSADMIN_EMAIL, SYSADMIN_PASSWORD
 *
 * Run the scripts/ensure-*.ts feature seeders FIRST: provisioning enables every
 * feature that exists in platform_features at that moment, and nothing else.
 *
 * Idempotent: an existing store (by slug) or staff login (by email) is left
 * alone and reported.
 *
 * Usage (from server/, with ADC for the sheez-app project):
 *   TENANT_NAME=... OWNER_EMAIL=... ... npx tsx scripts/seed-first-store.ts
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import {
  ensureDefaultPlan,
  tenantProvisioningService,
} from '../src/services/super-admin/tenant-provisioning.service.js';
import { platformStaffService } from '../src/services/platform-staff.service.js';
import { ensurePlatformTenant } from '../src/lib/platform-tenant.js';

function need(name: string): string {
  const v = (process.env[name] || '').trim();
  if (!v) {
    console.error(`Missing required env var ${name}`);
    process.exit(1);
  }
  return v;
}

async function main() {
  const tenantName = need('TENANT_NAME');
  const tenantSlug = need('TENANT_SLUG').toLowerCase();
  const ownerName = need('OWNER_NAME');
  const ownerEmail = need('OWNER_EMAIL').toLowerCase();
  const ownerPassword = need('OWNER_PASSWORD');
  const adminName = need('SYSADMIN_NAME');
  const adminEmail = need('SYSADMIN_EMAIL').toLowerCase();
  const adminPassword = need('SYSADMIN_PASSWORD');

  const db = appDb();

  const features = await db.collection('platform_features').get();
  console.log(`platform_features in catalog: ${features.size}`);

  // 1. Plan
  const planId = await ensureDefaultPlan();
  console.log(`✓ plan: ${planId}`);

  // 2. Store + owner
  const existing = await db.collection('tenants').where('slug', '==', tenantSlug).limit(1).get();
  if (!existing.empty) {
    console.log(`• store "${tenantSlug}" already exists (${existing.docs[0].id}) — left alone`);
  } else {
    const t = await tenantProvisioningService.provisionTenant(
      {
        slug: tenantSlug,
        name: tenantName,
        ownerEmail,
        ownerName,
        ownerPassword,
        planId,
        mustChangePassword: false,
      } as Parameters<typeof tenantProvisioningService.provisionTenant>[0],
      'seed-first-store',
    );
    console.log(`✓ store "${t.name}" created (id ${t.id}, slug ${t.slug}, status ${t.status})`);
    console.log(`  owner login: ${ownerEmail}`);
  }

  // 3. System Console login (platform staff, superuser)
  const staffDup = await db
    .collection('platform_staff')
    .where('emailLower', '==', adminEmail)
    .limit(1)
    .get();
  if (!staffDup.empty) {
    console.log(`• staff login ${adminEmail} already exists — left alone`);
  } else {
    await platformStaffService.create(
      { name: adminName, email: adminEmail, superuser: true, grants: {} },
      { uid: 'seed-first-store', email: null, tenantId: '', tenantSlug: '' },
    );
    const home = await ensurePlatformTenant();
    const user = await adminAuth().getUserByEmail(adminEmail);
    // create() issues a one-time temp password; replace it with the chosen one.
    await adminAuth().updateUser(user.uid, { password: adminPassword });
    await db
      .collection('tenants')
      .doc(home.id)
      .collection('users')
      .doc(user.uid)
      .set({ mustChangePassword: false }, { merge: true });
    console.log(`✓ System Console login created: ${adminEmail} (uid ${user.uid}, superuser)`);
  }

  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
