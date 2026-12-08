#!/usr/bin/env tsx
/**
 * One-off cleanup: remove system-only permission grants (feature_flags.manage,
 * billing.manage) from every role EXCEPT SYSTEM_ADMIN, across all tenants.
 *
 * Why: until the permissions API was hardened, an OWNER could self-grant the
 * system-only keys from the Roles UI (PUT /api/permissions/roles/:role only
 * validated that keys exist). The roleMatrix never grants these to OWNER/
 * MANAGER/…, and the additive sync never adds them, so any doc this script
 * finds is a prior self-grant. Expect zero hits on a clean database.
 *
 * SYSTEM_ADMIN grants are left alone (its permissions are computed, and the
 * sync legitimately writes its full matrix including system-only keys).
 *
 * Idempotent. Usage (from server/):
 *   npx tsx scripts/strip-system-only-role-grants.ts             # DRY RUN
 *   npx tsx scripts/strip-system-only-role-grants.ts --commit
 *   npx tsx scripts/strip-system-only-role-grants.ts --tenant=<tenantId> --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { systemOnlyKeys } from '../src/constants/permissions.js';

const COMMIT = process.argv.includes('--commit');
const tenantArg = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];

const ROLES = ['OWNER', 'ADMIN', 'MANAGER', 'CASHIER', 'DRIVER', 'KITCHEN'];

async function main() {
  console.log(COMMIT ? '🚀 COMMIT — deleting grants.\n' : '🔍 DRY RUN — re-run with --commit to delete.\n');

  const db = appDb();
  const tenantIds: string[] = [];
  if (tenantArg) {
    tenantIds.push(tenantArg);
  } else {
    const tenants = await db.collection('tenants').select().get();
    tenantIds.push(...tenants.docs.map((d) => d.id));
  }
  console.log(`Scanning ${tenantIds.length} tenant(s) for ${ROLES.length}×${systemOnlyKeys.length} grant docs each…\n`);

  let found = 0;
  for (const tenantId of tenantIds) {
    const col = db.collection('tenants').doc(tenantId).collection('role_permissions');
    for (const role of ROLES) {
      for (const key of systemOnlyKeys) {
        const ref = col.doc(`${role}__${key}`);
        const doc = await ref.get();
        if (!doc.exists) continue;
        found++;
        console.log(`  ⚠ ${tenantId}: ${role} has "${key}"${COMMIT ? ' — deleting' : ''}`);
        if (COMMIT) await ref.delete();
      }
    }
  }

  console.log(
    found === 0
      ? '\n✓ No stray system-only grants found.'
      : `\n${COMMIT ? `✓ Deleted ${found} grant(s).` : `Found ${found} grant(s); re-run with --commit to delete.`}`
  );
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed:', err);
  process.exit(1);
});
