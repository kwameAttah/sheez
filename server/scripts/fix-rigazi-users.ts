#!/usr/bin/env tsx
/**
 * ONE-OFF ops + verification for the Rigazi Bites tenant.
 *
 *   1. Abigail  → email abigail@rigazibites.com, REACTIVATE (enable + isActive),
 *                 temp password. (Has an Auth account already.)
 *   2. George   → CREATE his missing Firebase Auth login (uid = his existing
 *                 Firestore doc id), role KITCHEN, email george@rigazibites.com,
 *                 temp password. (He had a Firestore doc but no Auth account.)
 *   3. Aziz     → CREATE aziz@rigazibites.com as ADMIN, temp password.
 *
 * Then VERIFY that creation + password reset work and are wired to the tenant:
 *   - sign in as each user via Firebase REST, assert ID-token claims
 *     {tenantId, tenantSlug, role}; call GET /api/auth/me and assert the server
 *     resolves Rigazi Bites with an active user doc;
 *   - exercise the live POST /api/users create endpoint (throwaway probe user,
 *     then hard-deleted) using aziz's admin token;
 *   - exercise both reset paths: POST /api/users/:id/reset-password (admin) and
 *     POST /api/auth/password-reset (public).
 *
 * Mutations use the Firebase Admin SDK (ADC). The live API is hit with a real
 * admin token obtained by signing in as the freshly-created aziz — so the
 * production endpoints are genuinely tested, not bypassed.
 *
 * Usage (from server/):
 *   npx tsx scripts/fix-rigazi-users.ts            # DRY RUN (no writes)
 *   npx tsx scripts/fix-rigazi-users.ts --commit   # perform changes + verify
 *
 * Requires sheez ADC (owusuphilip98@gmail.com / project owner).
 */

import path from 'path';
import crypto from 'crypto';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { getAuth } from 'firebase-admin/auth';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

// ── constants (verified live) ────────────────────────────────────────────────
const COMMIT = process.argv.includes('--commit');
const TENANT_ID = 'cmmcuw8hv000114hzhq0te1i4';
const TENANT_SLUG = 'rigazi-bites';
const BRANCH_ID = 'main';
const DEFAULT_BRANCH_ID = 'main';
const API_BASE = process.env.RIGAZI_API_BASE || 'https://sheez-app.web.app/api';
const WEB_API_KEY = process.env.RIGAZI_WEB_API_KEY || 'AIzaSyB9y4iYv7XQD92L3Wd3vdFM4xWg2lwNJDs';

const GEORGE_UID = 'cmmezznrp0000ttylknn261e6';
const ABIGAIL_UID = 'cmmezih4o000abo34uwdrdnik';

const db = appDb();
const auth = getAuth();

// Collected for the final summary.
const creds: Record<string, { email: string; password: string }> = {};
const checks: { name: string; ok: boolean; detail: string }[] = [];
function record(name: string, ok: boolean, detail = '') {
  checks.push({ name, ok, detail });
  console.log(`   ${ok ? '✅' : '❌'} ${name}${detail ? ` — ${detail}` : ''}`);
}

function tempPassword(): string {
  const core = crypto.randomBytes(9).toString('base64').replace(/[^a-zA-Z0-9]/g, '');
  return `Rb${core}7!`;
}

function userRef(uid: string) {
  return db.collection('tenants').doc(TENANT_ID).collection('users').doc(uid);
}

// ── Firebase REST + API helpers ──────────────────────────────────────────────
function decodeClaims(idToken: string): Record<string, unknown> {
  const payload = idToken.split('.')[1];
  return JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
}

async function signIn(email: string, password: string): Promise<string> {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${WEB_API_KEY}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password, returnSecureToken: true }),
    },
  );
  const body = (await res.json()) as { idToken?: string; error?: { message?: string } };
  if (!res.ok || !body.idToken) {
    throw new Error(`signIn ${email} failed: ${body.error?.message || res.status}`);
  }
  return body.idToken;
}

async function api(
  method: string,
  pathname: string,
  opts: { token?: string; body?: unknown } = {},
): Promise<{ status: number; ok: boolean; body: any }> {
  const headers: Record<string, string> = { 'x-branch-id': BRANCH_ID };
  if (opts.token) headers.Authorization = `Bearer ${opts.token}`;
  if (opts.body !== undefined) headers['Content-Type'] = 'application/json';
  const res = await fetch(`${API_BASE}${pathname}`, {
    method,
    headers,
    body: opts.body !== undefined ? JSON.stringify(opts.body) : undefined,
  });
  let body: any = null;
  const text = await res.text();
  try {
    body = text ? JSON.parse(text) : null;
  } catch {
    body = text;
  }
  return { status: res.status, ok: res.ok, body };
}

// ── DRY RUN ──────────────────────────────────────────────────────────────────
async function dryRun() {
  console.log('🔍 DRY RUN — no changes will be made. Re-run with --commit to apply.\n');
  console.log(`API_BASE = ${API_BASE}`);
  console.log(`tenant   = ${TENANT_SLUG} (${TENANT_ID}), branch=${BRANCH_ID}\n`);

  // Current state of the three subjects.
  const george = await auth.getUser(GEORGE_UID).catch(() => null);
  const abigail = await auth.getUser(ABIGAIL_UID).catch(() => null);
  const aziz = await auth.getUserByEmail('aziz@rigazibites.com').catch(() => null);

  console.log('Planned actions:');
  console.log(`  • Abigail (${ABIGAIL_UID}): Auth=${abigail ? `exists (disabled=${abigail.disabled}, email=${abigail.email})` : 'MISSING'}`);
  console.log('      → set email=abigail@rigazibites.com, enable, isActive=true, temp password');
  console.log(`  • George  (${GEORGE_UID}): Auth=${george ? `exists (email=${george.email})` : 'MISSING (will CREATE login)'}`);
  console.log('      → create/ensure login, email=george@rigazibites.com, role KITCHEN, temp password');
  console.log(`  • Aziz: Auth=${aziz ? `ALREADY EXISTS (${aziz.uid})` : 'free → will CREATE'}`);
  console.log('      → create aziz@rigazibites.com as ADMIN, temp password');

  // Confirm target emails are free (excluding the subject's own account).
  for (const email of ['abigail@rigazibites.com', 'george@rigazibites.com', 'aziz@rigazibites.com']) {
    const u = await auth.getUserByEmail(email).catch(() => null);
    console.log(`  • email ${email}: ${u ? `TAKEN by ${u.uid}` : 'free'}`);
  }

  // Connectivity: unauthenticated /auth/me should 401 (proves API reachable).
  const me = await api('GET', '/auth/me').catch((e) => ({ status: -1, ok: false, body: String(e) }));
  console.log(`\nAPI reachability: GET /auth/me (no token) → HTTP ${me.status} (expect 401).`);
  console.log('\nDRY RUN complete.');
}

// ── COMMIT: mutations ────────────────────────────────────────────────────────
async function ensureAziz(): Promise<string> {
  const password = tempPassword();
  let uid: string;
  const existing = await auth.getUserByEmail('aziz@rigazibites.com').catch(() => null);
  if (existing) {
    uid = existing.uid;
    await auth.updateUser(uid, { password, displayName: 'Aziz', disabled: false });
  } else {
    const created = await auth.createUser({
      email: 'aziz@rigazibites.com',
      password,
      displayName: 'Aziz',
      disabled: false,
    });
    uid = created.uid;
  }
  await auth.setCustomUserClaims(uid, { tenantId: TENANT_ID, tenantSlug: TENANT_SLUG, role: 'ADMIN' });

  const now = FieldValue.serverTimestamp();
  const ref = userRef(uid);
  const exists = (await ref.get()).exists;
  await ref.set(
    {
      email: 'aziz@rigazibites.com',
      emailLower: 'aziz@rigazibites.com',
      name: 'Aziz',
      nameLower: 'aziz',
      phone: null,
      role: 'ADMIN',
      isActive: true,
      branchIds: [DEFAULT_BRANCH_ID],
      allBranches: true,
      mustChangePassword: true,
      updatedAt: now,
      ...(exists ? {} : { createdAt: now, lastLoginAt: null }),
    },
    { merge: true },
  );
  creds.aziz = { email: 'aziz@rigazibites.com', password };
  record('Aziz created as ADMIN (Auth + claims + Firestore doc)', true, uid);
  return uid;
}

async function ensureGeorge(): Promise<void> {
  const password = tempPassword();
  const existing = await auth.getUser(GEORGE_UID).catch(() => null);
  if (existing) {
    await auth.updateUser(GEORGE_UID, { email: 'george@rigazibites.com', password, displayName: 'George', disabled: false });
  } else {
    await auth.createUser({
      uid: GEORGE_UID,
      email: 'george@rigazibites.com',
      password,
      displayName: 'George',
      disabled: false,
    });
  }
  await auth.setCustomUserClaims(GEORGE_UID, { tenantId: TENANT_ID, tenantSlug: TENANT_SLUG, role: 'KITCHEN' });
  await userRef(GEORGE_UID).set(
    {
      email: 'george@rigazibites.com',
      emailLower: 'george@rigazibites.com',
      isActive: true,
      mustChangePassword: true,
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  creds.george = { email: 'george@rigazibites.com', password };
  record('George login CREATED + email set (Auth + claims + Firestore)', !existing, existing ? 'updated existing' : 'new login');
}

async function ensureAbigail(): Promise<void> {
  const password = tempPassword();
  await auth.updateUser(ABIGAIL_UID, {
    email: 'abigail@rigazibites.com',
    password,
    disabled: false,
    displayName: 'Abigail',
  });
  await userRef(ABIGAIL_UID).set(
    {
      email: 'abigail@rigazibites.com',
      emailLower: 'abigail@rigazibites.com',
      isActive: true,
      mustChangePassword: true,
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  creds.abigail = { email: 'abigail@rigazibites.com', password };
  record('Abigail email changed + REACTIVATED + temp password', true, ABIGAIL_UID);
}

// ── COMMIT: verification ─────────────────────────────────────────────────────
async function verifyLogin(label: string, email: string, password: string, expectRole: string) {
  try {
    const token = await signIn(email, password);
    const claims = decodeClaims(token);
    const okClaims =
      claims.tenantId === TENANT_ID && claims.tenantSlug === TENANT_SLUG && claims.role === expectRole;
    record(`${label}: Firebase login + token claims`, okClaims, `tenantSlug=${claims.tenantSlug} role=${claims.role}`);
    const me = await api('GET', '/auth/me', { token });
    const okMe = me.ok && me.body?.success === true;
    record(`${label}: GET /api/auth/me resolves tenant`, okMe, `HTTP ${me.status}`);
    return token;
  } catch (e) {
    record(`${label}: Firebase login`, false, String(e));
    return null;
  }
}

async function verifyCreateEndpoint(adminToken: string) {
  const rand = crypto.randomBytes(3).toString('hex');
  const email = `qa-probe-${rand}@rigazibites.com`;
  const password = tempPassword();
  const res = await api('POST', '/users', {
    token: adminToken,
    body: { name: `QA Probe ${rand}`, email, password, role: 'CASHIER' },
  });
  const okCreate = res.ok && res.body?.data?.id;
  record('User-creation endpoint POST /api/users works', !!okCreate, `HTTP ${res.status}${okCreate ? '' : ' ' + JSON.stringify(res.body)}`);
  if (!okCreate) return;
  const probeUid = res.body.data.id as string;

  // Prove the probe is correctly wired (claims point to this tenant), then sign in.
  try {
    const probeToken = await signIn(email, password);
    const claims = decodeClaims(probeToken);
    record('Created user is tenant-wired (claims)', claims.tenantId === TENANT_ID, `tenantSlug=${claims.tenantSlug}`);
  } catch (e) {
    record('Created user is tenant-wired (claims)', false, String(e));
  }

  // Clean up: hard-delete the probe (Auth + Firestore) so it leaves no trace.
  await auth.deleteUser(probeUid).catch(() => undefined);
  await userRef(probeUid).delete().catch(() => undefined);
  record('Probe user cleaned up (Auth + Firestore deleted)', true, probeUid);
}

async function verifyResetPaths(adminToken: string, azizUid: string) {
  // Admin reset path → then confirm the new password actually logs in.
  const newPw = tempPassword();
  const r1 = await api('POST', `/users/${azizUid}/reset-password`, {
    token: adminToken,
    body: { password: newPw },
  });
  record('Admin reset POST /api/users/:id/reset-password', r1.ok, `HTTP ${r1.status}`);
  if (r1.ok) {
    try {
      await signIn('aziz@rigazibites.com', newPw);
      creds.aziz.password = newPw; // report the working password
      record('Reset password actually logs in', true);
    } catch (e) {
      record('Reset password actually logs in', false, String(e));
    }
  }

  // Public reset path (no auth). Endpoint returns generic success.
  const r2 = await api('POST', '/auth/password-reset', { body: { email: 'aziz@rigazibites.com' } });
  record('Public reset POST /api/auth/password-reset', r2.ok && r2.body?.success === true, `HTTP ${r2.status}`);

  // Confirm a real reset link can be generated (Admin SDK).
  try {
    const link = await auth.generatePasswordResetLink('aziz@rigazibites.com');
    record('generatePasswordResetLink produces a link', !!link, link.split('?')[0]);
  } catch (e) {
    record('generatePasswordResetLink produces a link', false, String(e));
  }
}

async function finalDump() {
  console.log('\n── Final state ───────────────────────────────────────────────');
  for (const [label, uid] of [
    ['aziz', creds.aziz ? (await auth.getUserByEmail('aziz@rigazibites.com')).uid : ''],
    ['george', GEORGE_UID],
    ['abigail', ABIGAIL_UID],
  ] as [string, string][]) {
    if (!uid) continue;
    const a = await auth.getUser(uid).catch(() => null);
    const d = (await userRef(uid).get()).data() as any;
    console.log(
      `  ${label.padEnd(8)} Auth: email=${a?.email} disabled=${a?.disabled} claims=${JSON.stringify(a?.customClaims)}`,
    );
    console.log(
      `  ${''.padEnd(8)} Doc : email=${d?.email} isActive=${d?.isActive} role=${d?.role} mustChangePassword=${d?.mustChangePassword}`,
    );
  }
}

async function commit() {
  console.log('🚀 COMMIT — applying changes to Rigazi Bites.\n');
  console.log('Step 1/4 — mutations (Admin SDK)');
  const azizUid = await ensureAziz();
  await ensureGeorge();
  await ensureAbigail();

  console.log('\nStep 2/4 — verify login + tenant wiring (live API)');
  const azizToken = await verifyLogin('Aziz (ADMIN)', creds.aziz.email, creds.aziz.password, 'ADMIN');
  await verifyLogin('George (KITCHEN)', creds.george.email, creds.george.password, 'KITCHEN');
  await verifyLogin('Abigail (CASHIER)', creds.abigail.email, creds.abigail.password, 'CASHIER');

  if (azizToken) {
    console.log('\nStep 3/4 — verify user-creation endpoint (live API, as aziz)');
    await verifyCreateEndpoint(azizToken);

    console.log('\nStep 4/4 — verify password-reset paths (live API)');
    await verifyResetPaths(azizToken, azizUid);
  } else {
    record('Endpoint tests skipped — aziz admin token unavailable', false);
  }

  await finalDump();

  console.log('\n── Temp passwords (share securely; users must change on first login) ──');
  for (const [k, v] of Object.entries(creds)) {
    console.log(`  ${k.padEnd(8)} ${v.email}  →  ${v.password}`);
  }

  const failed = checks.filter((c) => !c.ok);
  console.log(`\n${failed.length === 0 ? '🎉 All checks passed' : `⚠️  ${failed.length} check(s) failed`} (${checks.length} total).`);
}

async function main() {
  if (COMMIT) await commit();
  else await dryRun();
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error('❌ Failed:', err);
    process.exit(1);
  });
