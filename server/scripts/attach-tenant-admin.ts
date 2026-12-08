#!/usr/bin/env tsx
/**
 * Attach an EXISTING Firebase Auth user to a tenant with a given role.
 *
 * Use when the Auth account (uid + password) already exists and you just need
 * to grant it access to a tenant — it does NOT create the Auth user. Replicates
 * the access-granting half of tenant-provisioning.service.ts seedTenantFirestore:
 *   1. Firebase custom claims { tenantId, tenantSlug, role }  ← required for login
 *   2. tenants/{tenantId}/users/{uid} doc                     ← user record / role
 *   3. tenant_email_lookups entry                             ← super-admin tooling
 *
 * Usage:
 *   cd server && npx tsx scripts/attach-tenant-admin.ts <tenantSlug> <uid> [ROLE] [name]
 *   e.g. npx tsx scripts/attach-tenant-admin.ts crispy-crust Jgr3IxJ7HihGVm3tvRpjI2UM9aW2 ADMIN
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS or `gcloud auth
 * application-default login`). Reads email/displayName from Firebase Auth.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { getAuth } from 'firebase-admin/auth';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const VALID_ROLES = ['SYSTEM_ADMIN', 'OWNER', 'ADMIN', 'MANAGER', 'CASHIER', 'KITCHEN', 'DRIVER'];

function titleFromEmail(email: string): string {
  const local = email.split('@')[0].replace(/[._-]+/g, ' ').trim();
  return local.replace(/\b\w/g, (c) => c.toUpperCase()) || email;
}

async function main() {
  const [slug, uid, roleArg, ...nameParts] = process.argv.slice(2);
  if (!slug || !uid) {
    console.error('Usage: tsx scripts/attach-tenant-admin.ts <tenantSlug> <uid> [ROLE] [name]');
    process.exit(1);
  }
  const role = (roleArg || 'ADMIN').toUpperCase();
  if (!VALID_ROLES.includes(role)) {
    console.error(`Invalid role "${role}". Valid: ${VALID_ROLES.join(', ')}`);
    process.exit(1);
  }

  const db = appDb(); // also initializes the default firebase-admin app
  const auth = getAuth();

  // 1. Resolve tenant by slug.
  const tenantSnap = await db.collection('tenants').where('slug', '==', slug).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${slug}" not found.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;

  // 2. Read the existing Auth user.
  const authUser = await auth.getUser(uid).catch((e) => {
    console.error(`Firebase Auth user "${uid}" not found: ${e.message}`);
    process.exit(1);
  });
  const email = (authUser.email || '').toLowerCase().trim();
  if (!email) {
    console.error(`Auth user ${uid} has no email — cannot create a tenant user record.`);
    process.exit(1);
  }
  const name = nameParts.join(' ').trim() || authUser.displayName || titleFromEmail(email);

  console.log(`Attaching ${email} (${uid})`);
  console.log(`  → tenant ${slug} (${tenantId}) as ${role}`);
  if (authUser.disabled) console.log('  ⚠️  Auth account is currently disabled.');

  // Warn if this email already maps to a different tenant (lookups are global).
  const otherLookups = await db.collection('tenant_email_lookups').where('emailLower', '==', email).get();
  for (const d of otherLookups.docs) {
    const data = d.data() as { tenantId: string };
    if (data.tenantId !== tenantId) {
      console.log(`  ⚠️  Email already mapped to another tenant (${data.tenantId}).`);
    }
  }

  // 3. Custom claims (required for the ID token to carry tenant + role).
  await auth.setCustomUserClaims(uid, { tenantId, tenantSlug: slug, role });
  // Force a token refresh so the new claims take effect on next sign-in.
  await auth.revokeRefreshTokens(uid);
  console.log('  ✅ custom claims set');

  // 4. Tenant user doc (shape matches user.service / seedTenantFirestore).
  const now = FieldValue.serverTimestamp();
  const userRef = db.collection('tenants').doc(tenantId).collection('users').doc(uid);
  const existing = await userRef.get();
  await userRef.set(
    {
      email,
      emailLower: email,
      name,
      nameLower: name.toLowerCase(),
      phone: authUser.phoneNumber ?? null,
      role,
      isActive: true,
      mustChangePassword: false,
      updatedAt: now,
      ...(existing.exists ? {} : { createdAt: now, lastLoginAt: null }),
    },
    { merge: true },
  );
  console.log(`  ✅ user doc ${existing.exists ? 'updated' : 'created'} at tenants/${tenantId}/users/${uid}`);

  // 5. tenant_email_lookups upsert (email -> tenant, for super-admin tooling).
  const lookupSnap = await db
    .collection('tenant_email_lookups')
    .where('emailLower', '==', email)
    .get();
  const match = lookupSnap.docs.find((d) => (d.data() as { tenantId: string }).tenantId === tenantId);
  if (match) {
    await match.ref.set({ userId: uid, role, isActive: true, updatedAt: now }, { merge: true });
    console.log('  ✅ email lookup updated');
  } else {
    await db.collection('tenant_email_lookups').add({
      email,
      emailLower: email,
      tenantId,
      userId: uid,
      role,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    console.log('  ✅ email lookup created');
  }

  console.log('\n🎉 Done. The user can sign in and will land in the tenant with the assigned role.');
}

main().then(() => process.exit(0)).catch((err) => {
  console.error('❌ Failed:', err);
  process.exit(1);
});
