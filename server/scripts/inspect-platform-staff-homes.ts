#!/usr/bin/env tsx
/**
 * READ-ONLY diagnostic: where does every platform-staff (SYSTEM_ADMIN) account
 * actually LIVE?
 *
 * Staff accounts are anchored to a tenant because Auth claims have to point
 * somewhere (`verifyUser` reads `tenants/{claims.tenantId}/users/{uid}`). When
 * that anchor is a REAL customer store, the operator's console session leaks
 * into that store: `trackActivity` bumps its `lastActivityAt` on every request,
 * the staff user doc sits in its `users` collection, and any tenant-scoped call
 * made WITHOUT an `x-acting-tenant` header reads/writes the shop's live data.
 *
 * Prints, per staff account: the Auth custom claims, the tenant its user doc
 * lives in, the platform_staff registry row, and whether that home tenant is a
 * customer store (BAD) or the internal platform tenant (GOOD).
 *
 * Usage (from server/):
 *   npx tsx scripts/inspect-platform-staff-homes.ts
 *
 * Requires sheez ADC (owusuphilip98@gmail.com) or
 * GOOGLE_APPLICATION_CREDENTIALS pointing at a sheez service-account JSON.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';

const iso = (v: any) => v?.toDate?.()?.toISOString?.() ?? null;

async function main() {
  const db = appDb();

  // ---- tenants -------------------------------------------------------------
  const tenantsSnap = await db.collection('tenants').get();
  const tenants = tenantsSnap.docs.map((d) => {
    const t = d.data() as any;
    return {
      id: d.id,
      slug: t.slug ?? d.id,
      name: t.name ?? '',
      isPlatform: t.isPlatform === true,
      lastActivityAt: iso(t.lastActivityAt),
    };
  });
  const byId = new Map(tenants.map((t) => [t.id, t]));

  console.log(`\n=== tenants (${tenants.length}) ===`);
  for (const t of tenants) {
    console.log(
      `  ${t.slug.padEnd(28)} ${t.id.padEnd(24)} ` +
        `${t.isPlatform ? 'PLATFORM' : 'store   '}  lastActivityAt=${t.lastActivityAt ?? '—'}`,
    );
  }

  // ---- SYSTEM_ADMIN user docs, per tenant ----------------------------------
  console.log(`\n=== SYSTEM_ADMIN user docs (the anchor) ===`);
  const anchors: Array<{ uid: string; email: string; tenantId: string; slug: string }> = [];
  for (const t of tenants) {
    const snap = await db
      .collection('tenants')
      .doc(t.id)
      .collection('users')
      .where('role', '==', 'SYSTEM_ADMIN')
      .get();
    for (const d of snap.docs) {
      const u = d.data() as any;
      anchors.push({ uid: d.id, email: u.email ?? '', tenantId: t.id, slug: t.slug });
      console.log(
        `  ${(u.email ?? '?').padEnd(34)} uid=${d.id.padEnd(30)} ` +
          `home=${t.slug}${t.isPlatform ? '' : '   <-- CUSTOMER STORE'}`,
      );
    }
  }
  if (!anchors.length) console.log('  (none)');

  // ---- platform_staff registry --------------------------------------------
  const staffSnap = await db.collection('platform_staff').get();
  console.log(`\n=== platform_staff registry (${staffSnap.size}) ===`);
  for (const d of staffSnap.docs) {
    const s = d.data() as any;
    console.log(
      `  ${(s.email ?? '?').padEnd(34)} uid=${d.id.padEnd(30)} ` +
        `homeTenantSlug=${s.homeTenantSlug ?? '—'} superuser=${s.superuser === true} active=${s.isActive !== false}`,
    );
  }
  if (!staffSnap.size) console.log('  (none — every operator is a legacy superuser)');

  // ---- Auth custom claims (the thing middleware actually reads) -------------
  console.log(`\n=== Firebase Auth custom claims ===`);
  let pageToken: string | undefined;
  const seen = new Set<string>();
  let bad = 0;
  do {
    const page = await adminAuth().listUsers(1000, pageToken);
    for (const u of page.users) {
      const claims = (u.customClaims ?? {}) as any;
      if (claims.role !== 'SYSTEM_ADMIN') continue;
      seen.add(u.uid);
      const home = byId.get(claims.tenantId);
      const isCustomerStore = home ? !home.isPlatform : true;
      if (isCustomerStore) bad++;
      console.log(
        `  ${(u.email ?? '?').padEnd(34)} uid=${u.uid.padEnd(30)} ` +
          `claims.tenantId=${claims.tenantId ?? '—'} (${claims.tenantSlug ?? '—'})` +
          `${isCustomerStore ? '   <-- ANCHORED ON A CUSTOMER STORE' : '   [platform]'}` +
          `${u.disabled ? '  DISABLED' : ''}`,
      );
    }
    pageToken = page.pageToken;
  } while (pageToken);
  if (!seen.size) console.log('  (none)');

  console.log(
    `\nSummary: ${seen.size} SYSTEM_ADMIN login(s); ${bad} anchored on a customer store.` +
      (bad
        ? '\n  → their console traffic bumps that store\'s "Last active" and their user doc sits in its users collection.' +
          '\n  → fix: npx tsx scripts/migrate-platform-staff-home.ts --commit'
        : ''),
  );
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
