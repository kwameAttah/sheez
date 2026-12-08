#!/usr/bin/env tsx
/**
 * Ensure the `whatsapp_inbox` platform feature exists — OFF by default.
 *
 * This is the per-store gate for the WhatsApp inbox (the shop's own WhatsApp
 * number, read and answered inside the app). Every `/api/whatsapp-inbox/*` route
 * sits behind `featureGuard('whatsapp_inbox')`, the Flutter "WhatsApp inbox"
 * item is hidden without it, and an incoming message for a store that does not
 * have it is acknowledged and NOT stored — exactly as before.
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

const KEY = 'whatsapp_inbox';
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
    console.log(`+ would create "${KEY}" (MARKETING, isDefault:false)`);
    process.exit(0);
  }

  const now = FieldValue.serverTimestamp();
  const ref = col.doc();
  await ref.set({
    key: KEY,
    name: 'WhatsApp inbox',
    description:
      "Read and answer the store's WhatsApp inside the app: incoming messages with photos and " +
      'documents, replies with attachments, and a lookup of who the sender is. Needs a linked ' +
      'WhatsApp number and the secure webhook registered for the store. When OFF the store sees ' +
      'no inbox, the /api/whatsapp-inbox routes return 403 and incoming messages are not stored.',
    group: 'MARKETING',
    isDefault: false, // off by default → only stores platform staff enable see it
    sortOrder: 76,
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
