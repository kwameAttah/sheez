#!/usr/bin/env tsx
/**
 * Ensure the `meal_programmes` platform feature exists — OFF by default.
 *
 * This is the per-store gate for Meal programmes (schools and companies a
 * store feeds: their programmes, members, guardians and list uploads). Every
 * `/api/meal-programmes/*` route sits behind `featureGuard('meal_programmes')`
 * and the Flutter "Meal programmes" item is hidden without it.
 *
 * It MUST exist in the platform_features catalog (with isDefault:false) so
 * resolveFeaturesForTenant() includes the key and the System console can toggle
 * it per store. Idempotent: re-running is a no-op if it already exists.
 *
 *   cd server && npx tsx scripts/ensure-whatsapp-inbox-feature.ts [--dry-run]
 *
 * Requires sheez ADC (account owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const KEY = 'meal_programmes';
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
    console.log(`+ would create "${KEY}" (ORDERING, isDefault:false)`);
    process.exit(0);
  }

  const now = FieldValue.serverTimestamp();
  const ref = col.doc();
  await ref.set({
    key: KEY,
    name: 'Meal programmes',
    description:
      'Feed schools and companies on agreed arrangements: set up each school or company, its ' +
      'programmes, meal slots and prices, and keep the list of pupils or staff and their ' +
      'guardians current from an uploaded file. When OFF the store sees no Meal programmes ' +
      'section and the /api/meal-programmes routes return 403; nothing else changes.',
    group: 'ORDERING',
    isDefault: false, // off by default → only stores platform staff enable see it
    sortOrder: 77,
    createdAt: now,
    updatedAt: now,
  });
  console.log(`+ created "${KEY}" (id: ${ref.id}) — OFF by default`);
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
