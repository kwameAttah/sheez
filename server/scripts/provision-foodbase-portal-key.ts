#!/usr/bin/env tsx
/**
 * Ensure an active OWNER super-admin exists in sheez, then mint the
 * long-lived (10y) portal API key (FOODBASE_API_KEY) for it — WITHOUT relying on
 * a hardcoded login password. Prints ONLY the token to stdout (status to stderr)
 * so it can be piped straight into Secret Manager:
 *
 *   npx tsx scripts/provision-foodbase-portal-key.ts 2>/tmp/p.err \
 *     | gcloud secrets versions add FOODBASE_API_KEY_V2 --project super-app-admins --data-file=-
 *
 * If super@sheez-app.web.app is missing it's created with a random password (the
 * portal uses the minted JWT, not password login — reset later if you want
 * interactive password access). Requires sheez ADC + SUPER_ADMIN_JWT_SECRET
 * reachable via env or the sibling ../Sheez/server/.env.
 */
import path from 'path';
import crypto from 'crypto';
import { readFileSync } from 'fs';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import bcrypt from 'bcryptjs';
import jwt from 'jsonwebtoken';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const EMAIL = (process.env.SUPERADMIN_EMAIL || 'super@sheez-app.web.app').toLowerCase().trim();
const NAME = process.env.SUPERADMIN_NAME || 'Super Admin';
const ROLE = process.env.SUPERADMIN_ROLE || 'OWNER';
const TEN_YEARS_SECONDS = 10 * 365 * 24 * 60 * 60;

function readSecret(): string {
  if (process.env.SUPER_ADMIN_JWT_SECRET) return process.env.SUPER_ADMIN_JWT_SECRET;
  const candidates = [
    path.resolve(__dirname, '..', '..', '..', 'Sheez', 'server', '.env'),
    path.resolve(__dirname, '..', '.env'),
  ];
  for (const p of candidates) {
    try {
      const m = readFileSync(p, 'utf-8').match(/^SUPER_ADMIN_JWT_SECRET=(.*)$/m);
      if (m) return m[1].trim().replace(/^["']|["']$/g, '');
    } catch {
      // try next
    }
  }
  throw new Error('SUPER_ADMIN_JWT_SECRET not found (env or sibling .env)');
}

async function main() {
  const col = appDb().collection('platform_super_admins');
  const snap = await col.where('emailLower', '==', EMAIL).limit(1).get();

  let id: string;
  let email: string;
  let role: string;

  if (!snap.empty) {
    const ref = snap.docs[0].ref;
    const sa = snap.docs[0].data() as any;
    await ref.set({ isActive: true, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    id = ref.id;
    email = sa.email;
    role = sa.role || ROLE;
    console.error(`[provision] existing super-admin ${email} (id: ${id}, role: ${role}) — reactivated`);
  } else {
    const randomPw = crypto.randomBytes(18).toString('base64url');
    const ref = col.doc();
    await ref.set({
      email: EMAIL,
      emailLower: EMAIL,
      password: await bcrypt.hash(randomPw, 10),
      name: NAME,
      role: ROLE,
      isActive: true,
      mustChangePassword: true,
      mfaEnabled: false,
      mfaSecret: null,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    id = ref.id;
    email = EMAIL;
    role = ROLE;
    console.error(
      `[provision] created super-admin ${email} (id: ${id}, role: ${role}) with a random password (mustChangePassword=true; reset for interactive login)`,
    );
  }

  const secret = readSecret();
  const token = jwt.sign({ superAdminId: id, email, role }, secret, {
    expiresIn: TEN_YEARS_SECONDS,
  });
  process.stdout.write(token);
  console.error('[provision] minted 10y FOODBASE_API_KEY (token on stdout)');
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
