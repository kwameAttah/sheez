#!/usr/bin/env tsx
/**
 * Create tenant staff accounts (Firebase Auth user + custom claims + Firestore
 * user doc + role) via the app's own `userService.create`, so each account is
 * wired exactly like the in-app "Add user" button: `{tenantId, tenantSlug, role}`
 * claims for login, `isActive: true`, and `mustChangePassword: true` (the temp
 * password is force-reset on first login).
 *
 * Idempotent-ish: an email that already has an account is reported and skipped
 * (never duplicated). Emails are passed as args, NOT hardcoded (staff PII stays
 * out of git).
 *
 * Credentials: needs sheez Firestore + Auth admin access (ADC or
 * GOOGLE_APPLICATION_CREDENTIALS). Repo tsx transform is CJS — no top-level await.
 *
 * Usage (from foodBase-flutter/server):
 *   npx tsx scripts/create-tenant-users.ts --tenant=smoovie \
 *     --user="owner@x.com,OWNER,Smoovie Owner" \
 *     --user="mgr@x.com,MANAGER" \
 *     [--password=Shared@Temp] [--dry-run]
 *
 * --user=<email>,<ROLE>[,<Display Name>]   (repeatable)
 *   ROLE ∈ OWNER|ADMIN|MANAGER|CASHIER|KITCHEN|DRIVER  (SYSTEM_ADMIN blocked)
 *   Name defaults to a title-cased version of the email local part.
 * --password=<pw>   use this temp password for everyone (else a strong random
 *                   temp is generated per user and printed).
 * --dry-run         validate + show the plan (incl. which emails are already taken); no writes.
 */

import 'dotenv/config';
import crypto from 'crypto';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import { userService } from '../src/services/user.service.js';
import { UserRole } from '../src/constants/enums.js';

interface UserSpec { email: string; role: string; name: string; password?: string }

function parseArgs(argv: string[]) {
  const out: { tenant?: string; password?: string; dryRun: boolean; users: UserSpec[] } = {
    dryRun: false,
    users: [],
  };
  for (const a of argv) {
    if (a === '--dry-run') out.dryRun = true;
    else if (a.startsWith('--tenant=')) out.tenant = a.slice('--tenant='.length);
    else if (a.startsWith('--password=')) out.password = a.slice('--password='.length);
    else if (a.startsWith('--user=')) {
      const [email, role, ...nameParts] = a.slice('--user='.length).split(',');
      out.users.push({
        email: (email ?? '').trim(),
        role: (role ?? '').trim().toUpperCase(),
        name: nameParts.join(',').trim(),
      });
    }
  }
  return out;
}

function titleFromEmail(email: string): string {
  const local = email.split('@')[0].replace(/[._+-]+/g, ' ').trim();
  return local.replace(/\b\w/g, (c) => c.toUpperCase()) || email;
}

// Readable, distinct temp password with upper+lower+digit. Force-changed on first login.
function tempPassword(): string {
  const U = 'ABCDEFGHJKLMNPQRSTUVWXYZ', L = 'abcdefghijkmnpqrstuvwxyz', D = '23456789';
  const pick = (s: string, n: number) =>
    Array.from({ length: n }, () => s[crypto.randomInt(s.length)]).join('');
  return `Smoovie-${pick(U, 1)}${pick(L, 3)}${pick(D, 3)}`;
}

async function resolveTenant(arg: string): Promise<{ tenantId: string; tenantSlug: string }> {
  const bySlug = await appDb().collection('tenants').where('slug', '==', arg).limit(1).get();
  if (!bySlug.empty) return { tenantId: bySlug.docs[0].id, tenantSlug: arg };
  const byId = await appDb().collection('tenants').doc(arg).get();
  if (byId.exists) return { tenantId: byId.id, tenantSlug: (byId.data() as { slug?: string })?.slug ?? arg };
  throw new Error(`Tenant not found by slug or id: "${arg}"`);
}

async function emailTaken(email: string): Promise<boolean> {
  return adminAuth().getUserByEmail(email).then(() => true).catch(() => false);
}

async function main() {
  const { tenant, password, dryRun, users } = parseArgs(process.argv.slice(2));
  if (!tenant || users.length === 0) {
    console.error('Usage: tsx scripts/create-tenant-users.ts --tenant=<slug|id> --user="email,ROLE[,Name]" [...] [--password=<pw>] [--dry-run]');
    process.exit(1);
  }
  const VALID = new Set([UserRole.OWNER, UserRole.ADMIN, UserRole.MANAGER, UserRole.CASHIER, UserRole.KITCHEN, UserRole.DRIVER] as string[]);
  for (const u of users) {
    if (!u.email || !u.email.includes('@')) throw new Error(`Bad email in --user: "${u.email}"`);
    if (!VALID.has(u.role)) throw new Error(`Invalid role "${u.role}" for ${u.email}. Allowed: ${[...VALID].join(', ')}`);
    if (!u.name) u.name = titleFromEmail(u.email);
    u.password = password || tempPassword();
  }

  const { tenantId, tenantSlug } = await resolveTenant(tenant);
  console.log(`Tenant : ${tenantSlug} (${tenantId})`);
  console.log(`Mode   : ${dryRun ? 'DRY RUN (no writes)' : 'CREATE'}\n`);

  await tenantStorage.run({ tenantId, tenantSlug }, async () => {
    for (const u of users) {
      const taken = await emailTaken(u.email);
      if (dryRun) {
        console.log(`  ${taken ? 'EXISTS ' : 'create '} ${u.role.padEnd(8)} ${u.email.padEnd(38)} name="${u.name}"  pw=${u.password}`);
        continue;
      }
      if (taken) {
        console.log(`  SKIP   ${u.role.padEnd(8)} ${u.email}  — Auth account already exists`);
        continue;
      }
      try {
        const created = await userService.create({
          email: u.email,
          password: u.password!,
          name: u.name,
          role: u.role as UserRole,
        });
        console.log(`  OK     ${u.role.padEnd(8)} ${u.email.padEnd(38)} uid=${created.id}  pw=${u.password}`);
      } catch (e) {
        console.log(`  FAIL   ${u.role.padEnd(8)} ${u.email}  — ${e instanceof Error ? e.message : e}`);
      }
    }
  });
}

main().then(() => process.exit(0)).catch((e) => { console.error('\nError:', e instanceof Error ? e.message : e); process.exit(1); });
