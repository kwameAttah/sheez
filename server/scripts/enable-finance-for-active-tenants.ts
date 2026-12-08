#!/usr/bin/env tsx
/**
 * One-time, idempotent migration: turn the Expenses (finance) module ON for
 * tenants that already use it.
 *
 * The new `financeModuleEnabled` settings key defaults to OFF (menu hidden),
 * which would take the finance menu away from tenants already holding
 * finance_transactions data. For each tenant (or one via --tenant=<id>):
 *   1. settings/store doc missing → skip with a warning (a skeletal doc would
 *      stop settingsService.get() from backfilling DEFAULTS for that tenant).
 *   2. `financeModuleEnabled` key already present (true OR false) → skip
 *      (idempotent; respects an admin's explicit OFF on re-runs).
 *   3. Otherwise probe finance_transactions (limit 1): non-empty → merge-write
 *      { financeModuleEnabled: true, updatedAt }; empty → write nothing (the
 *      module stays default-OFF until an admin enables it in Settings).
 *
 * Re-running is safe (each step checks before writing).
 *
 * Usage:
 *   cd server && npx tsx scripts/enable-finance-for-active-tenants.ts            # all tenants
 *   cd server && npx tsx scripts/enable-finance-for-active-tenants.ts --tenant=<tenantId>
 *   cd server && npx tsx scripts/enable-finance-for-active-tenants.ts --dry-run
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

const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const dryRun = process.argv.includes('--dry-run');

const summary = { enabled: 0, alreadySet: 0, noData: 0, missingSettingsDoc: 0 };

function tenantRoot(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

async function migrateTenant(tenantId: string, slug?: string) {
  const label = slug ?? tenantId;
  const root = tenantRoot(tenantId);

  const storeRef = root.collection('settings').doc('store');
  const storeSnap = await storeRef.get();
  if (!storeSnap.exists) {
    // Do NOT create a skeletal doc here — settingsService.get() only backfills
    // DEFAULTS while the doc is missing, so writing one key would freeze this
    // tenant's defaults forever.
    console.warn(`  [${label}] WARNING: settings/store doc missing — skipped`);
    summary.missingSettingsDoc++;
    return;
  }

  const store = storeSnap.data() as Record<string, unknown>;
  if ('financeModuleEnabled' in store) {
    console.log(`  [${label}] financeModuleEnabled already ${store.financeModuleEnabled} — skipped`);
    summary.alreadySet++;
    return;
  }

  const txProbe = await root.collection('finance_transactions').limit(1).get();
  if (txProbe.empty) {
    console.log(`  [${label}] no finance_transactions — left OFF (default)`);
    summary.noData++;
    return;
  }

  if (!dryRun) {
    await storeRef.set(
      { financeModuleEnabled: true, updatedAt: FieldValue.serverTimestamp() },
      { merge: true }
    );
  }
  console.log(`  [${label}] has finance_transactions → financeModuleEnabled=true`);
  summary.enabled++;
}

async function main() {
  console.log(`Finance-module enable migration${dryRun ? ' (DRY RUN)' : ''}`);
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
  console.log(
    `Done. enabled=${summary.enabled} already-set=${summary.alreadySet} ` +
      `no-data=${summary.noData} missing-settings-doc=${summary.missingSettingsDoc}`
  );
}

main().catch((err) => {
  console.error('Fatal error:', err);
  process.exit(1);
});
