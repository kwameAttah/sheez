#!/usr/bin/env tsx
/**
 * Seed (or reactivate) a platform super-admin in sheez Firestore.
 *
 * The portal (hirobase-admin) calls this API as a super-admin using a long-lived
 * JWT minted by logging in with these credentials (hirobase-admin
 * scripts/generate-external-api-keys.ts). If `platform_super_admins` is empty —
 * e.g. the central→Firestore migration never carried super-admins over — that
 * login fails and every portal call gets 401 "Super admin not found or inactive".
 *
 * Idempotent: upserts by emailLower. Re-running ensures isActive/role/name; pass
 * SUPERADMIN_RESET_PASSWORD=1 to also re-hash the password.
 *
 * Usage:
 *   cd server && npx tsx scripts/seed-super-admin.ts
 *   SUPERADMIN_EMAIL=... SUPERADMIN_PASSWORD=... npx tsx scripts/seed-super-admin.ts
 *
 * Requires sheez ADC.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import bcrypt from 'bcryptjs';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const EMAIL = (process.env.SUPERADMIN_EMAIL || 'super@sheez-app.web.app').toLowerCase().trim();
const PASSWORD = process.env.SUPERADMIN_PASSWORD || 'Sup@Adg@F26';
const NAME = process.env.SUPERADMIN_NAME || 'Super Admin';
const ROLE = process.env.SUPERADMIN_ROLE || 'OWNER';

async function main() {
  const col = appDb().collection('platform_super_admins');
  const existing = await col.where('emailLower', '==', EMAIL).limit(1).get();

  if (!existing.empty) {
    const ref = existing.docs[0].ref;
    const patch: Record<string, unknown> = {
      isActive: true,
      role: ROLE,
      name: NAME,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (process.env.SUPERADMIN_RESET_PASSWORD === '1') {
      patch.password = await bcrypt.hash(PASSWORD, 10);
      patch.mustChangePassword = false;
    }
    await ref.set(patch, { merge: true });
    console.log(`✓ Updated existing super-admin ${EMAIL} (id: ${ref.id}, isActive: true, role: ${ROLE})`);
    process.exit(0);
  }

  const ref = col.doc();
  await ref.set({
    email: EMAIL,
    emailLower: EMAIL,
    password: await bcrypt.hash(PASSWORD, 10),
    name: NAME,
    role: ROLE,
    isActive: true,
    mustChangePassword: false,
    mfaEnabled: false,
    mfaSecret: null,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  console.log(`✓ Created super-admin ${EMAIL} (id: ${ref.id}, role: ${ROLE})`);
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
