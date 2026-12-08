#!/usr/bin/env tsx
/**
 * Grant (or revoke) the SYSTEM_ADMIN role to a sheez app user so they can
 * reach the in-app System Console (/system → Feature flags + API keys). Sets
 * BOTH the user-doc `role` and the Firebase custom claim (the app reads role
 * from the token claim), then revokes refresh tokens so the change takes effect
 * on the user's next login.
 *
 * PROMOTING ALSO MOVES THEM OUT OF THE STORE. `--tenant` says where the person
 * is TODAY, not where the platform account will live: a SYSTEM_ADMIN login is
 * relocated to the platform's own tenant, because leaving it inside a customer
 * store leaks the operator's console traffic into that shop's activity signal,
 * user count and audit trail (see src/lib/platform-tenant.ts). This script
 * running WITHOUT that step is how the live operators ended up inside smoovie.
 *
 * DRY RUN by default — pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/promote-system-admin.ts --tenant=smoovie --email=test-smoothy@gmail.com
 *   npx tsx scripts/promote-system-admin.ts --tenant=smoovie --email=test-smoothy@gmail.com --commit
 *   npx tsx scripts/promote-system-admin.ts --tenant=smoovie --email=x@y.com --role=ADMIN --commit   # revert
 *
 * Reverting (--role=ADMIN) only works while the account is still homed in a
 * store. Once it is platform staff, use Console → Staff (or
 * scripts/migrate-platform-staff-home.ts to inspect) — the console owns the
 * lifecycle from then on.
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { setUserClaims, revokeUser } from '../src/lib/auth-helpers.js';
import { platformStaffService } from '../src/services/platform-staff.service.js';

const arg = (name: string) =>
  process.argv.find((a) => a.startsWith(`--${name}=`))?.split('=')[1];
const commit = process.argv.includes('--commit');

const tenantSlug = arg('tenant');
const email = arg('email');
const role = (arg('role') || 'SYSTEM_ADMIN').toUpperCase();

async function main() {
  if (!tenantSlug || !email) {
    console.error('Usage: --tenant=<slug> --email=<email> [--role=SYSTEM_ADMIN] [--commit]');
    process.exit(1);
  }
  const db = appDb();

  const tenantSnap = await db
    .collection('tenants')
    .where('slug', '==', tenantSlug)
    .limit(1)
    .get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${tenantSlug}" not found.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;

  const usersCol = db.collection('tenants').doc(tenantId).collection('users');
  const userSnap = await usersCol
    .where('emailLower', '==', email.toLowerCase())
    .limit(1)
    .get();
  if (userSnap.empty) {
    console.error(
      `No user with email "${email}" in tenant "${tenantSlug}". ` +
        `They must be an existing app user first (create them in the app, then re-run).`,
    );
    process.exit(1);
  }
  const userDoc = userSnap.docs[0];
  const uid = userDoc.id;
  const current = userDoc.data() as { role?: string; name?: string };

  console.log(
    `Tenant ${tenantSlug} (${tenantId}) · user ${email} · uid ${uid} · ` +
      `role ${current.role ?? '?'} → ${role}${commit ? '' : '   (DRY RUN)'}`,
  );

  const promoting = role === 'SYSTEM_ADMIN';
  if (promoting) {
    console.log(
      `Their login will be MOVED out of ${tenantSlug} and into the platform tenant ` +
        `(a platform account never lives inside a customer store).`,
    );
  }

  if (!commit) {
    console.log('\nDRY RUN — nothing written. Re-run with --commit to apply.');
    return;
  }

  // 1) user doc role
  await userDoc.ref.update({ role, updatedAt: FieldValue.serverTimestamp() });
  // 2) token custom claim (what the app actually reads)
  await setUserClaims(uid, { tenantId, tenantSlug, role: role as never });
  // 3) force re-auth so the new claim lands on next login
  await revokeUser(uid);

  if (promoting) {
    // 4) rehome: rewrites the claim to the platform tenant, moves the user doc,
    //    and revokes again. Idempotent, so a re-run of this script is safe.
    const moved = await platformStaffService.relocateHomeToPlatform(uid);
    console.log(`   home: ${moved.from} → ${moved.to}${moved.moved ? '' : ' (already there)'}`);
  }

  console.log(
    `\n✓ ${email} is now ${role}${promoting ? ' (platform staff)' : ` for ${tenantSlug}`}. ` +
      `Ask them to LOG OUT and back in — "System" then appears under Admin (/system).`,
  );
}

main().catch((err) => {
  console.error('❌ Failed:', err);
  process.exit(1);
});
