#!/usr/bin/env tsx
/**
 * One-time, idempotent migration to introduce the default "Main" branch.
 *
 * For each tenant (or one tenant via --tenant=<id>):
 *   1. Create branches/main (code MAIN) seeded from settings/store identity.
 *   2. Create settings/branching with multi-branch OFF (zero-friction default).
 *   3. Set every user's branchIds=[main] and allBranches=(role===ADMIN) if unset.
 *   4. Backfill branchId='main' on historical branch-scoped docs missing it
 *      (sales, sessions, delivery_orders, stock_adjustments, tables, kds,
 *      finance_transactions, daily_cash_records).
 *   5. Seed per-branch counters (main__receipts / main__sessions) from the
 *      existing tenant-wide counters so numbering doesn't reset when a tenant
 *      later enables multi-branch.
 *
 * Re-running is safe (each step checks before writing).
 *
 * Usage:
 *   cd server && npx tsx scripts/migrate-branches.ts            # all tenants
 *   cd server && npx tsx scripts/migrate-branches.ts --tenant=<tenantId>
 *   cd server && npx tsx scripts/migrate-branches.ts --dry-run
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS or
 * `gcloud auth application-default login`).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const DEFAULT_BRANCH_ID = 'main';
const BRANCH_SCOPED_COLLECTIONS = [
  'sales',
  'sessions',
  'delivery_orders',
  'stock_adjustments',
  'tables',
  'kds',
  'finance_transactions',
  // daily_cash_records is read with a `branchId ==` filter once multi-branch is
  // on; without the backfill, historical records (no branchId field) silently
  // drop off the Daily Cash list.
  'daily_cash_records',
];

const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const dryRun = process.argv.includes('--dry-run');

function tenantRoot(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

async function ensureBranchAndConfig(tenantId: string) {
  const root = tenantRoot(tenantId);
  const branchRef = root.collection('branches').doc(DEFAULT_BRANCH_ID);
  const branchSnap = await branchRef.get();
  if (!branchSnap.exists) {
    const store = (await root.collection('settings').doc('store').get()).data() as
      | Record<string, unknown>
      | undefined;
    if (!dryRun) {
      const now = FieldValue.serverTimestamp();
      await branchRef.set({
        name: (store?.name as string) || 'Main Branch',
        code: 'MAIN',
        address: store?.address ?? null,
        phone: store?.phone ?? null,
        email: store?.email ?? null,
        logo: store?.logo ?? null,
        receiptHeader: store?.receiptHeader ?? null,
        receiptFooter: store?.receiptFooter ?? null,
        isActive: true,
        createdAt: now,
        updatedAt: now,
      });
    }
    console.log(`    + branches/main created`);
  }

  const cfgRef = root.collection('settings').doc('branching');
  if (!(await cfgRef.get()).exists) {
    if (!dryRun) {
      await cfgRef.set({
        multiBranchEnabled: false,
        stockMode: 'SHARED',
        identityMode: 'CENTRAL',
        defaultBranchId: DEFAULT_BRANCH_ID,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    console.log(`    + settings/branching created`);
  }
}

async function backfillUsers(tenantId: string) {
  const snap = await tenantRoot(tenantId).collection('users').get();
  let updated = 0;
  let batch = appDb().batch();
  let ops = 0;
  for (const doc of snap.docs) {
    const d = doc.data() as { role?: string; branchIds?: unknown };
    if (Array.isArray(d.branchIds) && d.branchIds.length) continue; // already set
    updated++;
    if (!dryRun) {
      batch.update(doc.ref, {
        branchIds: [DEFAULT_BRANCH_ID],
        allBranches: d.role === 'ADMIN',
      });
      if (++ops >= 400) {
        await batch.commit();
        batch = appDb().batch();
        ops = 0;
      }
    }
  }
  if (!dryRun && ops > 0) await batch.commit();
  if (updated) console.log(`    ~ users backfilled: ${updated}`);
}

async function backfillCollection(tenantId: string, name: string) {
  const snap = await tenantRoot(tenantId).collection(name).get();
  let updated = 0;
  let batch = appDb().batch();
  let ops = 0;
  for (const doc of snap.docs) {
    if ((doc.data() as { branchId?: unknown }).branchId) continue;
    updated++;
    if (!dryRun) {
      batch.update(doc.ref, { branchId: DEFAULT_BRANCH_ID });
      if (++ops >= 400) {
        await batch.commit();
        batch = appDb().batch();
        ops = 0;
      }
    }
  }
  if (!dryRun && ops > 0) await batch.commit();
  if (updated) console.log(`    ~ ${name} backfilled: ${updated}`);
}

async function seedCounters(tenantId: string) {
  const counters = tenantRoot(tenantId).collection('counters');
  for (const base of ['receipts', 'sessions']) {
    const legacy = await counters.doc(base).get();
    const branchCounterRef = counters.doc(`${DEFAULT_BRANCH_ID}__${base}`);
    if (legacy.exists && !(await branchCounterRef.get()).exists) {
      if (!dryRun) await branchCounterRef.set(legacy.data() as Record<string, unknown>);
      console.log(`    + counter main__${base} seeded`);
    }
  }
}

async function migrateTenant(tenantId: string, slug?: string) {
  console.log(`  [${slug ?? tenantId}]`);
  await ensureBranchAndConfig(tenantId);
  await backfillUsers(tenantId);
  for (const c of BRANCH_SCOPED_COLLECTIONS) await backfillCollection(tenantId, c);
  await seedCounters(tenantId);
}

async function main() {
  console.log(`Branch migration${dryRun ? ' (DRY RUN)' : ''}`);
  if (argTenant) {
    const doc = await tenantRoot(argTenant).get();
    if (!doc.exists) throw new Error(`Tenant ${argTenant} not found`);
    await migrateTenant(argTenant, (doc.data() as { slug?: string }).slug);
  } else {
    const tenants = await appDb().collection('tenants').get();
    console.log(`Found ${tenants.size} tenant(s)`);
    for (const t of tenants.docs) {
      await migrateTenant(t.id, (t.data() as { slug?: string }).slug);
    }
  }
  console.log('Done.');
}

main().catch((err) => {
  console.error('Fatal error:', err);
  process.exit(1);
});
