#!/usr/bin/env tsx
/**
 * READ-ONLY diagnostic: dump a tenant's persisted role_permissions and diff
 * them against the seeded roleMatrix defaults.
 *
 * Usage: cd server && npx tsx scripts/inspect-role-permissions.ts [tenantId]
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { roleMatrix } from '../src/constants/permissions.js';

async function main() {
  const arg = process.argv[2];
  const tenants = await appDb().collection('tenants').get();
  console.log(`tenants: ${tenants.docs.map((d) => d.id).join(', ')}`);

  const targets = arg ? tenants.docs.filter((d) => d.id === arg) : tenants.docs;
  for (const t of targets) {
    const snap = await appDb()
      .collection('tenants')
      .doc(t.id)
      .collection('role_permissions')
      .get();
    const byRole = new Map<string, string[]>();
    for (const d of snap.docs) {
      const x = d.data() as { role: string; permissionKey: string };
      const list = byRole.get(x.role) ?? [];
      list.push(x.permissionKey);
      byRole.set(x.role, list);
    }
    console.log(`\n=== tenant ${t.id} — ${snap.size} role_permission docs ===`);
    for (const { role, keys } of roleMatrix) {
      const actual = (byRole.get(role) ?? []).sort();
      const defaults = [...keys].sort();
      const missingVsDefault = defaults.filter((k) => !actual.includes(k));
      const extraVsDefault = actual.filter((k) => !defaults.includes(k));
      console.log(
        `${role}: ${actual.length} keys | ` +
          `EXTRA (admin granted beyond default): ${extraVsDefault.length ? extraVsDefault.join(',') : 'none'} | ` +
          `MISSING (admin revoked from default): ${missingVsDefault.length ? missingVsDefault.join(',') : 'none'}`
      );
    }
    for (const role of byRole.keys()) {
      if (!roleMatrix.some((r) => r.role === role)) {
        console.log(`${role} (not in matrix): ${(byRole.get(role) ?? []).sort().join(',')}`);
      }
    }
  }
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
