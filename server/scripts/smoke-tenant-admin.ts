#!/usr/bin/env tsx
/**
 * Smoke-test a tenant user's access WITHOUT knowing their password:
 * mints a custom token for the uid, exchanges it for an ID token via the
 * Identity Toolkit REST API (same flow the app's signInWithCustomToken uses),
 * then calls the live API as that user: GET /api/auth/me + GET /api/products.
 * Verifies custom claims, tenant resolution, and RBAC in one shot.
 *
 * Usage:
 *   cd server && npx tsx scripts/smoke-tenant-admin.ts <uid>
 * Requires sheez ADC. Uses the public sheez web API key (same one
 * shipped in the Flutter app) and the prod Cloud Run URL.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { getAuth } from 'firebase-admin/auth';
import { appDb } from '../src/lib/firestore.js';

const WEB_API_KEY = 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs';
// Override with SMOKE_API to hit a pre-promote revision (verify tag) URL.
const API = process.env.SMOKE_API || 'https://sheez-api-143770629649.us-central1.run.app';

async function main() {
  const uid = process.argv[2];
  if (!uid) {
    console.error('Usage: tsx scripts/smoke-tenant-admin.ts <uid>');
    process.exit(1);
  }
  appDb(); // initializes the default firebase-admin app
  const auth = getAuth();

  const user = await auth.getUser(uid);
  console.log(`user: ${user.email}`);
  console.log(`claims: ${JSON.stringify(user.customClaims)}`);

  const customToken = await auth.createCustomToken(uid);
  const resp = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken?key=${WEB_API_KEY}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ token: customToken, returnSecureToken: true }),
    },
  );
  const body = (await resp.json()) as { idToken?: string; error?: unknown };
  if (!body.idToken) {
    console.error('❌ token exchange failed:', JSON.stringify(body.error).slice(0, 300));
    process.exit(1);
  }
  const headers = { Authorization: `Bearer ${body.idToken}` };

  const me = (await (await fetch(`${API}/api/auth/me`, { headers })).json()) as {
    data?: Record<string, unknown>;
  };
  console.log(`/auth/me: ${JSON.stringify(me.data).slice(0, 260)}`);

  const prods = (await (await fetch(`${API}/api/products?limit=1`, { headers })).json()) as {
    pagination?: { total?: number };
  };
  console.log(`/products total: ${prods.pagination?.total}`);

  // POS DTO spot-check: tracked vs untracked stock flags must reach the grid.
  for (const search of ['jollof', 'coke']) {
    const pos = (await (
      await fetch(`${API}/api/pos/products?search=${search}`, { headers })
    ).json()) as {
      data?: Array<{ sku?: string | null; name: string; quantity: number; trackStock?: boolean }>;
    };
    const p = (pos.data ?? [])[0];
    if (p) {
      console.log(
        `/pos/products "${p.name}" (${p.sku ?? '-'}): quantity=${p.quantity} trackStock=${p.trackStock}`,
      );
    }
  }
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error('❌ Failed:', err);
    process.exit(1);
  });
