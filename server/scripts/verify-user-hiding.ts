#!/usr/bin/env tsx
/**
 * THROWAWAY QA — verify SYSTEM_ADMIN accounts are hidden from non-SYSTEM_ADMIN
 * callers on GET /api/users. Read-only against the live API (mints a custom
 * token for an EXISTING user, exchanges it for an ID token, calls the endpoint).
 * Delete after use.
 *
 *   npx tsx scripts/verify-user-hiding.ts --find-admin=<tenantId>
 *   npx tsx scripts/verify-user-hiding.ts --uid=<uid> [--url=<serviceUrl>] [--key=<webApiKey>]
 */
import { initializeApp, applicationDefault, getApps } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { appDb } from '../src/lib/firestore.js';

const arg = (n: string) => process.argv.find((a) => a.startsWith(`--${n}=`))?.split('=')[1];

// createCustomToken must SIGN a JWT. User ADC has no private key, so sign via
// the IAM signBlob API as the Firebase Admin SDK service account (owner ADC is
// authorized to do this) — a dedicated app carries the serviceAccountId.
const SIGNER_SA = 'firebase-adminsdk-fbsvc@sheez-app.iam.gserviceaccount.com';
function signerAuth() {
  const existing = getApps().find((a) => a.name === 'signer');
  const app =
    existing ??
    initializeApp(
      { credential: applicationDefault(), projectId: 'sheez-app', serviceAccountId: SIGNER_SA },
      'signer',
    );
  return getAuth(app);
}

const DEFAULT_URL = 'https://sheez-api-143770629649.us-central1.run.app';
const WEB_API_KEY = arg('key') || process.env.WEB_API_KEY || 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs';

async function findAdmin(tenantId: string) {
  const snap = await appDb()
    .collection('tenants')
    .doc(tenantId)
    .collection('users')
    .limit(50)
    .get();
  const rows = snap.docs
    .map((d) => ({ uid: d.id, ...(d.data() as { role?: string; email?: string; isActive?: boolean }) }))
    .filter((u) => u.role !== 'SYSTEM_ADMIN');
  console.log(`Non-SYSTEM_ADMIN users in tenant ${tenantId} (${rows.length}):`);
  for (const u of rows) {
    console.log(`  uid=${u.uid}  role=${String(u.role).padEnd(8)} active=${u.isActive}  ${u.email}`);
  }
}

async function checkUid(uid: string, url: string) {
  const customToken = await signerAuth().createCustomToken(uid);
  const exch = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken?key=${WEB_API_KEY}`,
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ token: customToken, returnSecureToken: true }),
    },
  );
  const exchJson = (await exch.json()) as { idToken?: string; error?: unknown };
  if (!exchJson.idToken) {
    console.error('Failed to exchange custom token:', JSON.stringify(exchJson));
    process.exit(1);
  }
  const res = await fetch(`${url}/api/users`, {
    headers: { Authorization: `Bearer ${exchJson.idToken}` },
  });
  const body = (await res.json().catch(() => ({}))) as { data?: Array<{ email: string; role: string }> };
  const data = body?.data ?? [];
  const sysAdmins = data.filter((u) => u.role === 'SYSTEM_ADMIN');
  console.log(`\nGET /api/users as uid ${uid} → HTTP ${res.status}, ${data.length} users`);
  for (const u of data) console.log(`  ${String(u.role).padEnd(13)} ${u.email}`);
  console.log(
    `\n  >>> SYSTEM_ADMIN accounts visible to this caller: ${sysAdmins.length}` +
      (sysAdmins.length ? ` → ${sysAdmins.map((u) => u.email).join(', ')}` : ''),
  );
}

async function main() {
  const tenantId = arg('find-admin');
  const uid = arg('uid');
  const url = arg('url') || DEFAULT_URL;
  if (tenantId) return findAdmin(tenantId);
  if (uid) return checkUid(uid, url);
  console.error('Usage: --find-admin=<tenantId> | --uid=<uid> [--url=<serviceUrl>] [--key=<webApiKey>]');
  process.exit(1);
}

main().catch((e) => {
  console.error('❌', e);
  process.exit(1);
});
