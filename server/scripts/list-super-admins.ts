#!/usr/bin/env tsx
/**
 * READ-ONLY diagnostic: list platform_super_admins (id, email, role, isActive).
 * Used to debug "Super admin not found or inactive" from the portal's API key.
 *
 * Usage: cd server && npx tsx scripts/list-super-admins.ts
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';

async function main() {
  const snap = await appDb().collection('platform_super_admins').get();
  console.log(`platform_super_admins: ${snap.size} doc(s)`);
  for (const d of snap.docs) {
    const x = d.data() as any;
    console.log(
      JSON.stringify({
        id: d.id,
        email: x.email,
        role: x.role,
        isActive: x.isActive,
        hasPasswordHash: typeof x.password === 'string' && x.password.length > 0,
        mustChangePassword: x.mustChangePassword ?? null,
      })
    );
  }
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
