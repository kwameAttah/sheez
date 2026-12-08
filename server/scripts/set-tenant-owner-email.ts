#!/usr/bin/env tsx
/**
 * Point a store's `ownerEmail` — its owner of record — at somebody real.
 *
 * `tenants/{t}.ownerEmail` is NOT decoration: it is the address shown on the
 * console's Stores row, what `getTenantByOwnerEmail` matches, what the
 * subscription surface reports as the store's contact, and what a human reads
 * when they need to reach whoever pays. It drifts because it is set once at
 * provisioning and never revisited — the founder's account gets deactivated, or
 * an onboarding login gets cleaned up, and the field is left pointing at
 * somebody who can no longer sign in.
 *
 * The guard is the whole point: the new address must belong to an ACTIVE
 * OWNER/ADMIN of that same store. Anything else — a deactivated account, a
 * cashier, the customer-facing `settings/store.email`, a plain typo — swaps one
 * dead pointer for another, which is worse than leaving it alone because it
 * looks fixed.
 *
 * DRY RUN by default — pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/set-tenant-owner-email.ts --tenant=rigazi-bites
 *   npx tsx scripts/set-tenant-owner-email.ts --tenant=rigazi-bites --email=aziz@rigazibites.com --commit
 *
 * With no --email it just AUDITS: prints the current owner of record, whether
 * it still resolves, and the eligible candidates.
 *
 * Requires sheez ADC (owusuphilip98@gmail.com) or
 * GOOGLE_APPLICATION_CREDENTIALS pointing at a sheez service-account JSON.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const arg = (name: string) =>
  process.argv.find((a) => a.startsWith(`--${name}=`))?.split('=')[1];
const commit = process.argv.includes('--commit');

const tenantSlug = arg('tenant');
const email = arg('email');

const ELIGIBLE = new Set(['OWNER', 'ADMIN']);

interface UserRow {
  email: string;
  name: string;
  role: string;
  isActive: boolean;
  lastLoginAt: Timestamp | null;
}

async function main() {
  if (!tenantSlug) {
    console.error('Usage: --tenant=<slug> [--email=<new owner email>] [--commit]');
    process.exit(1);
  }
  const db = appDb();

  const snap = await db.collection('tenants').where('slug', '==', tenantSlug).limit(1).get();
  if (snap.empty) {
    console.error(`Tenant "${tenantSlug}" not found.`);
    process.exit(1);
  }
  const tenantDoc = snap.docs[0];
  const tenant = tenantDoc.data() as { ownerEmail?: string; name?: string };
  const current = (tenant.ownerEmail ?? '').toLowerCase();

  const users = (await tenantDoc.ref.collection('users').get()).docs.map((d) => {
    const u = d.data() as Record<string, unknown>;
    return {
      email: String(u.email ?? ''),
      name: String(u.name ?? ''),
      role: String(u.role ?? ''),
      isActive: u.isActive !== false,
      lastLoginAt: (u.lastLoginAt as Timestamp | undefined) ?? null,
    } as UserRow;
  });

  const holder = users.find((u) => u.email.toLowerCase() === current);
  const resolves = !!holder && holder.isActive;
  console.log(
    `\n${tenant.name ?? tenantSlug}\n` +
      `  owner of record: ${tenant.ownerEmail || '(unset)'} — ` +
      (!holder
        ? 'NOT a user of this store'
        : holder.isActive
          ? `ok (${holder.role}, active)`
          : `DEACTIVATED (${holder.role}) — cannot sign in`),
  );

  const candidates = users.filter((u) => ELIGIBLE.has(u.role) && u.isActive);
  console.log('  eligible (active owner/admin):');
  for (const c of candidates) {
    console.log(
      `    ${c.email.padEnd(32)} ${c.role.padEnd(6)} ${(c.name || '—').padEnd(18)} ` +
        `lastLogin=${c.lastLoginAt?.toDate?.()?.toISOString?.().slice(0, 16) ?? 'NEVER'}`,
    );
  }

  if (!email) {
    console.log(
      resolves
        ? '\nNothing to do — the owner of record resolves to an active account.\n'
        : '\nAUDIT ONLY — re-run with --email=<one of the above> to repoint it.\n',
    );
    process.exit(0);
  }

  const next = candidates.find((c) => c.email.toLowerCase() === email.toLowerCase());
  if (!next) {
    console.error(
      `\n❌ ${email} is not an ACTIVE owner/admin of this store.\n` +
        '   The owner of record must resolve to somebody who can actually sign in.',
    );
    process.exit(1);
  }
  if (!next.lastLoginAt) {
    console.warn(
      `\n⚠ ${email} has NEVER signed in. Allowed, but be sure somebody reads it — ` +
        'this is the address the store gets contacted on.',
    );
  }

  console.log(`\n  ${tenant.ownerEmail || '(unset)'} → ${next.email}${commit ? '' : '   (DRY RUN)'}`);
  if (!commit) {
    console.log('\nDRY RUN — nothing written. Re-run with --commit to apply.\n');
    process.exit(0);
  }

  await tenantDoc.ref.set(
    { ownerEmail: next.email, updatedAt: FieldValue.serverTimestamp() },
    { merge: true },
  );
  console.log(`\n✓ ${tenantSlug} owner of record is now ${next.email}.\n`);
  process.exit(0);
}

main().catch((err) => {
  console.error('❌ Failed:', err);
  process.exit(1);
});
