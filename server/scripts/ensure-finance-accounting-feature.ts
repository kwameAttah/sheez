#!/usr/bin/env tsx
/**
 * Ensure the `finance_accounting` platform feature exists — OFF by default.
 *
 * This is the per-tenant gate for the Finance accounting module (double-entry
 * ledger, chart of accounts, periods, manual journals + approvals, trial
 * balance, automatic posting of sales / voids / till closes / expenses). Every
 * `/api/accounting/*` route sits behind `featureGuard('finance_accounting')`,
 * the Flutter "Accounting" section is hidden without it, and the scheduled
 * ledger sweep skips any tenant that does not have it.
 *
 * Not to be confused with `finance_module` (default ON), which gates the older
 * Expenses / Daily Cash / Budgets / Vendors screens and is left untouched.
 *
 * It MUST exist in the platform_features catalog (with isDefault:false) so
 * resolveFeaturesForTenant() includes the key and the System console can toggle
 * it per store. Idempotent: re-running is a no-op if it already exists.
 *
 *   cd server && npx tsx scripts/ensure-finance-accounting-feature.ts [--dry-run]
 *
 * Requires sheez ADC (account owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const KEY = 'finance_accounting';
const DRY = process.argv.includes('--dry-run');

async function main() {
  const col = appDb().collection('platform_features');
  const existing = await col.where('key', '==', KEY).limit(1).get();

  if (!existing.empty) {
    const doc = existing.docs[0];
    const d = doc.data();
    console.log(`✓ Feature "${KEY}" already exists (id: ${doc.id}, isDefault: ${d.isDefault}). No changes.`);
    if (d.isDefault !== false) {
      console.warn(`! "${KEY}" has isDefault=${d.isDefault}. It is meant to be OFF by default — check the System console.`);
    }
    process.exit(0);
  }

  if (DRY) {
    console.log(`+ would create "${KEY}" (FINANCE, isDefault:false)`);
    process.exit(0);
  }

  const now = FieldValue.serverTimestamp();
  const ref = col.doc();
  await ref.set({
    key: KEY,
    name: 'Finance accounting (ledger)',
    description:
      'Double-entry books: chart of accounts, periods with close/lock, manual journals with four-eyes ' +
      'approval, trial balance and general ledger. Sales, voids, till closes and expenses post ' +
      'automatically from the start date chosen at set-up. When OFF the store sees no Accounting ' +
      'section and the /api/accounting routes return 403; nothing else changes.',
    group: 'FINANCE',
    isDefault: false, // off by default → only stores the super-admin enables see the module
    sortOrder: 75,
    createdAt: now,
    updatedAt: now,
  });

  console.log(`✓ Created feature "${KEY}" (id: ${ref.id}).`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed:', err);
  process.exit(1);
});
