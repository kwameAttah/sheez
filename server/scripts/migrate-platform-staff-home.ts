#!/usr/bin/env tsx
/**
 * Move every platform-staff (SYSTEM_ADMIN) login OFF the customer store it was
 * created in and onto the platform's own tenant, then repair the store's
 * `lastActivityAt` that the operator's console traffic had been bumping.
 *
 * Background: `verifyUser` reads `tenants/{claims.tenantId}/users/{uid}`, so a
 * staff account has to be homed somewhere. Historically that was whichever
 * store the first operator was promoted inside (scripts/promote-system-admin.ts),
 * and every staffer minted from Console → Staff afterwards inherited it. See
 * src/lib/platform-tenant.ts for the three ways that leaked.
 *
 * ⚠ DEPLOY THE SERVER FIRST. The activity repair below is only durable once the
 * running server carries the `trackActivity` SYSTEM_ADMIN skip — otherwise the
 * next console request re-bumps the store you just repaired.
 *
 * Idempotent. DRY RUN by default — pass --commit to write.
 *
 * Usage (from server/):
 *   npx tsx scripts/migrate-platform-staff-home.ts
 *   npx tsx scripts/migrate-platform-staff-home.ts --commit
 *   npx tsx scripts/migrate-platform-staff-home.ts --commit --skip-activity-repair
 *
 * AFTER COMMITTING: every operator is signed out (their refresh tokens are
 * revoked so the new `tenantId` claim actually lands) and must log in again.
 *
 * Requires sheez ADC (owusuphilip98@gmail.com) or
 * GOOGLE_APPLICATION_CREDENTIALS pointing at a sheez service-account JSON.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import {
  ensurePlatformTenant,
  findPlatformTenant,
  isPlatformTenantData,
  PLATFORM_TENANT_ID,
  PLATFORM_TENANT_SLUG,
} from '../src/lib/platform-tenant.js';
import { platformStaffService } from '../src/services/platform-staff.service.js';

const commit = process.argv.includes('--commit');
const skipActivityRepair = process.argv.includes('--skip-activity-repair');
const tag = commit ? '' : '   (DRY RUN)';

interface Anchor {
  uid: string;
  email: string;
  tenantId: string;
  slug: string;
}

/** Every SYSTEM_ADMIN user doc that still lives inside a CUSTOMER store. */
async function findMisplacedStaff(): Promise<Anchor[]> {
  const tenants = await appDb().collection('tenants').get();
  const out: Anchor[] = [];
  for (const t of tenants.docs) {
    if (isPlatformTenantData(t.data())) continue;
    const snap = await t.ref.collection('users').where('role', '==', 'SYSTEM_ADMIN').get();
    for (const d of snap.docs) {
      out.push({
        uid: d.id,
        email: (d.data() as { email?: string }).email ?? '',
        tenantId: t.id,
        slug: (t.data() as { slug?: string }).slug ?? t.id,
      });
    }
  }
  return out;
}

const millis = (v: unknown): number =>
  v instanceof Timestamp ? v.toMillis() : 0;

/**
 * A store's REAL last activity, from the data the SHOP itself produces: its
 * most recent sale, its most recent online order, and the most recent staff
 * login. `lastActivityAt` is a denormalised cache that only ever moves forward,
 * so a value inflated by an operator's console session never self-corrects —
 * it has to be recomputed from the underlying records once.
 *
 * `excludeUids` matters: `/auth/touch` writes `lastLoginAt` onto the operator's
 * user doc, and that doc is sitting in this store's `users` collection — which
 * is the very thing we are here to undo. Reading it back would just launder the
 * operator's login into the "real" figure.
 */
async function realLastActivity(tenantId: string, excludeUids: string[]): Promise<Date | null> {
  const root = appDb().collection('tenants').doc(tenantId);
  const latest = async (col: string, field: string) => {
    try {
      const snap = await root.collection(col).orderBy(field, 'desc').limit(1).get();
      return snap.empty ? 0 : millis((snap.docs[0].data() as Record<string, unknown>)[field]);
    } catch {
      return 0; // collection absent / field never written — contributes nothing
    }
  };
  const latestShopLogin = async () => {
    try {
      const snap = await root
        .collection('users')
        .orderBy('lastLoginAt', 'desc')
        .limit(excludeUids.length + 1)
        .get();
      const shop = snap.docs.find((d) => !excludeUids.includes(d.id));
      return shop ? millis((shop.data() as Record<string, unknown>).lastLoginAt) : 0;
    } catch {
      return 0;
    }
  };
  const [sale, order, login, created] = await Promise.all([
    latest('sales', 'createdAt'),
    latest('delivery_orders', 'createdAt'),
    latestShopLogin(),
    root.get().then((d) => millis((d.data() as Record<string, unknown> | undefined)?.createdAt)),
  ]);
  const best = Math.max(sale, order, login, created);
  return best > 0 ? new Date(best) : null;
}

async function main() {
  console.log(`\n=== platform-staff home migration${tag} ===\n`);

  const existing = await findPlatformTenant();
  if (existing) {
    console.log(`Platform tenant: ${existing.slug} (${existing.id})`);
  } else if (commit) {
    const created = await ensurePlatformTenant();
    console.log(`Platform tenant CREATED: ${created.slug} (${created.id})`);
  } else {
    console.log(`Platform tenant: would CREATE ${PLATFORM_TENANT_SLUG} (${PLATFORM_TENANT_ID})`);
  }

  const misplaced = await findMisplacedStaff();
  if (!misplaced.length) {
    console.log('\nNo staff account is homed on a customer store. Nothing to do.');
    process.exit(0);
  }

  console.log(`\n${misplaced.length} staff account(s) to move:`);
  for (const a of misplaced) {
    console.log(`  ${a.email.padEnd(34)} uid=${a.uid}  ${a.slug} → ${PLATFORM_TENANT_SLUG}`);
  }

  // Stores being vacated — repair each one's activity signal afterwards.
  const vacated = [...new Map(misplaced.map((a) => [a.tenantId, a])).values()];
  const staffUidsIn = (tenantId: string) =>
    misplaced.filter((a) => a.tenantId === tenantId).map((a) => a.uid);

  if (!commit) {
    console.log('\nActivity repair (what --commit would write):');
    for (const v of vacated) {
      const doc = await appDb().collection('tenants').doc(v.tenantId).get();
      const current = (doc.data() as { lastActivityAt?: Timestamp } | undefined)?.lastActivityAt;
      const real = await realLastActivity(v.tenantId, staffUidsIn(v.tenantId));
      console.log(
        `  ${v.slug.padEnd(28)} lastActivityAt ${current?.toDate?.().toISOString() ?? '—'} → ` +
          `${real?.toISOString() ?? '(unchanged — no records found)'}`,
      );
    }
    console.log('\nDRY RUN — nothing written. Re-run with --commit to apply.');
    process.exit(0);
  }

  for (const a of misplaced) {
    const r = await platformStaffService.relocateHomeToPlatform(a.uid);
    console.log(
      r.moved
        ? `✓ moved ${r.email}: ${r.from} → ${r.to} (signed out; must log in again)`
        : `· ${r.email} already homed on ${r.to}`,
    );
  }

  if (skipActivityRepair) {
    console.log('\nActivity repair skipped (--skip-activity-repair).');
  } else {
    console.log('\nActivity repair:');
    for (const v of vacated) {
      const ref = appDb().collection('tenants').doc(v.tenantId);
      const doc = await ref.get();
      const current = (doc.data() as { lastActivityAt?: Timestamp } | undefined)?.lastActivityAt;
      const real = await realLastActivity(v.tenantId, staffUidsIn(v.tenantId));
      if (!real) {
        console.log(`  ${v.slug}: no records found — left as-is`);
        continue;
      }
      // Never blank the field, and never invent a value; just replace the
      // operator-inflated one with what the store's own records say.
      await ref.set({ lastActivityAt: Timestamp.fromDate(real) }, { merge: true });
      console.log(
        `  ${v.slug}: ${current?.toDate?.().toISOString() ?? '—'} → ${real.toISOString()}`,
      );
    }
  }

  // Sanity: nobody left behind, and every claim points at the platform tenant.
  const left = await findMisplacedStaff();
  const home = await findPlatformTenant();
  let claimsOk = 0;
  let claimsBad = 0;
  let pageToken: string | undefined;
  do {
    const page = await adminAuth().listUsers(1000, pageToken);
    for (const u of page.users) {
      const claims = (u.customClaims ?? {}) as { role?: string; tenantId?: string };
      if (claims.role !== 'SYSTEM_ADMIN') continue;
      if (claims.tenantId === home?.id) claimsOk++;
      else {
        claimsBad++;
        console.warn(`  ⚠ ${u.email} still claims tenantId=${claims.tenantId}`);
      }
    }
    pageToken = page.pageToken;
  } while (pageToken);

  console.log(
    `\nDone. ${left.length} staff doc(s) still in a customer store; ` +
      `${claimsOk} claim(s) on the platform tenant, ${claimsBad} not.` +
      '\nEvery operator must sign in again — their old tokens were revoked.',
  );
  process.exit(left.length || claimsBad ? 1 : 0);
}

main().catch((err) => {
  console.error('❌ Failed:', err);
  process.exit(1);
});
