#!/usr/bin/env tsx
/**
 * Remove a tenant user's LOGIN, keep their HISTORY.
 *
 * The Users page's "Delete" is really `userService.deactivate()` — it disables
 * the login but leaves the row on screen with an "Inactive" badge. That is the
 * right default for a member of staff who left. It is the WRONG tool for an
 * account that should never have been in the store's list at all: a setup or
 * test login left behind after onboarding.
 *
 * This removes exactly three things:
 *   - the Firebase Auth user,
 *   - the `tenants/{t}/users/{uid}` doc,
 *   - the `tenant_email_lookups` directory row(s) for that tenant.
 *
 * Everything else stays where it is: audit trails, sales and sessions remain
 * attributed to that person. Deleting history to tidy up a departed account
 * would silently rewrite who did what. (Same shape as
 * platformStaffService.deleteAccount — see its comment.)
 *
 * The console's per-store user count reads the `users` SUBCOLLECTION, not the
 * directory (`system.routes.ts` overrides the listing service's lookup-derived
 * count), so dropping the directory row cannot skew it.
 *
 * GUARDS — it refuses to:
 *   - remove the last ACTIVE owner/admin of a tenant (that locks the shop out);
 *   - remove an account that is the tenant's `ownerEmail` of record, unless you
 *     pass --new-owner-email to move it somewhere real first;
 *   - touch a SYSTEM_ADMIN (platform staff are managed from Console → Staff —
 *     see src/lib/platform-tenant.ts).
 *
 * DRY RUN by default — pass --commit to write. Irreversible once committed.
 *
 * Usage (from server/):
 *   npx tsx scripts/remove-tenant-user.ts --tenant=crispy-crust --email=someone@x.com
 *   npx tsx scripts/remove-tenant-user.ts --tenant=crispy-crust --email=someone@x.com --commit
 *   npx tsx scripts/remove-tenant-user.ts --tenant=smoovie --email=owner@x.com \
 *     --new-owner-email=real-owner@x.com --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com) or
 * GOOGLE_APPLICATION_CREDENTIALS pointing at a sheez service-account JSON.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth, revokeUser } from '../src/lib/auth-helpers.js';

const arg = (name: string) =>
  process.argv.find((a) => a.startsWith(`--${name}=`))?.split('=')[1];
const commit = process.argv.includes('--commit');

const tenantSlug = arg('tenant');
const email = arg('email');
const newOwnerEmail = arg('new-owner-email');

const KEEPS_TENANT_ALIVE = new Set(['OWNER', 'ADMIN']);

async function main() {
  if (!tenantSlug || !email) {
    console.error(
      'Usage: --tenant=<slug> --email=<email> [--new-owner-email=<email>] [--commit]',
    );
    process.exit(1);
  }
  const db = appDb();
  const emailLower = email.toLowerCase().trim();

  const tSnap = await db.collection('tenants').where('slug', '==', tenantSlug).limit(1).get();
  if (tSnap.empty) {
    console.error(`Tenant "${tenantSlug}" not found.`);
    process.exit(1);
  }
  const tenantDoc = tSnap.docs[0];
  const tenantId = tenantDoc.id;
  const tenant = tenantDoc.data() as { ownerEmail?: string; name?: string };
  const root = db.collection('tenants').doc(tenantId);

  const users = await root.collection('users').get();
  const target = users.docs.find(
    (d) => ((d.data() as { email?: string }).email ?? '').toLowerCase() === emailLower,
  );
  if (!target) {
    console.error(`No user "${email}" in tenant "${tenantSlug}".`);
    process.exit(1);
  }
  const t = target.data() as { role?: string; name?: string; isActive?: boolean };

  console.log(
    `\n${tenant.name ?? tenantSlug} (${tenantId})\n` +
      `  target: ${email}  role=${t.role}  active=${t.isActive !== false}  uid=${target.id}`,
  );

  // ---- guards -------------------------------------------------------------
  if (t.role === 'SYSTEM_ADMIN') {
    console.error(
      '\n❌ That is a PLATFORM STAFF account. Manage it from Console → Staff\n' +
        '   (or scripts/migrate-platform-staff-home.ts) — never from a store.',
    );
    process.exit(1);
  }

  const survivingAdmins = users.docs.filter((d) => {
    if (d.id === target.id) return false;
    const u = d.data() as { role?: string; isActive?: boolean };
    return KEEPS_TENANT_ALIVE.has(u.role ?? '') && u.isActive !== false;
  });
  if (survivingAdmins.length === 0) {
    console.error(
      '\n❌ That is the last ACTIVE owner/admin — removing it would lock the store out.',
    );
    process.exit(1);
  }
  console.log(
    `  ${survivingAdmins.length} active owner/admin remain(s): ` +
      survivingAdmins.map((d) => (d.data() as { email?: string }).email).join(', '),
  );

  const isOwnerOfRecord = (tenant.ownerEmail ?? '').toLowerCase() === emailLower;
  if (isOwnerOfRecord && !newOwnerEmail) {
    console.error(
      `\n❌ ${email} is this store's ownerEmail (the console row + billing contact).\n` +
        '   Pass --new-owner-email=<a real owner> so it points somewhere that resolves.',
    );
    process.exit(1);
  }
  if (newOwnerEmail) {
    const exists = users.docs.some(
      (d) =>
        d.id !== target.id &&
        ((d.data() as { email?: string }).email ?? '').toLowerCase() ===
          newOwnerEmail.toLowerCase(),
    );
    if (!exists) {
      console.error(`\n❌ --new-owner-email=${newOwnerEmail} is not a user of this store.`);
      process.exit(1);
    }
    console.log(`  ownerEmail: ${tenant.ownerEmail} → ${newOwnerEmail}`);
  }

  // ---- what is kept -------------------------------------------------------
  const kept: string[] = [];
  for (const col of ['sales', 'pos_sessions', 'audit_logs']) {
    try {
      const c = await root.collection(col).where('userId', '==', target.id).count().get();
      if (c.data().count) kept.push(`${c.data().count} ${col}`);
    } catch {
      // collection absent — nothing to keep
    }
  }
  console.log(`  KEPT (still attributed): ${kept.length ? kept.join(', ') : 'nothing on record'}`);

  const lookups = (
    await db.collection('tenant_email_lookups').where('tenantId', '==', tenantId).get()
  ).docs.filter((d) => {
    const r = d.data() as { userId?: string; emailLower?: string; email?: string };
    return r.userId === target.id || (r.emailLower ?? r.email ?? '').toLowerCase() === emailLower;
  });
  console.log(`  REMOVED: Auth login, user doc, ${lookups.length} directory row(s)`);

  if (!commit) {
    console.log('\nDRY RUN — nothing written. Re-run with --commit to apply.\n');
    process.exit(0);
  }

  // ---- apply --------------------------------------------------------------
  // Kill the session first, so it dies even if a later step fails.
  try {
    await adminAuth().updateUser(target.id, { disabled: true });
    await revokeUser(target.id);
  } catch (err) {
    console.warn('  (disable before delete failed — continuing)', (err as Error).message);
  }
  try {
    await adminAuth().deleteUser(target.id);
  } catch (err) {
    const code = (err as { code?: string }).code;
    if (code !== 'auth/user-not-found') throw err;
    console.warn('  (no Auth user for that uid — user doc only)');
  }
  await target.ref.delete();
  for (const d of lookups) await d.ref.delete();
  if (newOwnerEmail) {
    await tenantDoc.ref.set(
      { ownerEmail: newOwnerEmail, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
  }

  console.log(`\n✓ ${email} removed from ${tenantSlug}. History kept.\n`);
  process.exit(0);
}

main().catch((err) => {
  console.error('❌ Failed:', err);
  process.exit(1);
});
