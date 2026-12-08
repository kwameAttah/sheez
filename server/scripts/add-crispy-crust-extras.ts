#!/usr/bin/env tsx
/**
 * Additive seed for the Crispy Crust tenant — adds 5 new "Extras" menu items
 * requested by the client (WhatsApp, 2026-06-08), WITHOUT touching anything else.
 *
 * Unlike seed-crispy-crust.ts (which clears and rebuilds the whole menu), this
 * script is additive and idempotent: it resolves the existing "Extras" category
 * and inserts only products that aren't already present (matched by sku OR name).
 * Safe to re-run — existing items are skipped.
 *
 * Items added (prices in GHS, stored as cents):
 *   Extra Boiled Eggs (EXT009) 8 · Omelette (EXT010) 18 · Oil Rice (EXT011) 100
 *   Extra Chicken (EXT012) 30 · Extra Beef (EXT013) 25
 *
 * Usage:
 *   cd server && npx tsx scripts/add-crispy-crust-extras.ts
 *
 * Requires Application Default Credentials for the sheez project with
 * Firestore write access, e.g.
 *   GOOGLE_APPLICATION_CREDENTIALS=<sheez service-account.json>
 * Optional: FIRESTORE_DB_ID (defaults to "default").
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { toCents, fromCents } from '../src/lib/money.js';

const TENANT_SLUG = 'crispy-crust';
const CATEGORY_NAME = 'Extras';
const CATEGORY_COLOR = '#6B7280'; // matches the existing Extras category in the seed
const CATEGORY_DESCRIPTION = 'Sides and add-ons';

interface NewExtra {
  name: string;
  sku: string;
  price: number; // GHS
  description: string;
}

// Continues the EXT001–EXT008 sequence already used by the Extras category.
const NEW_EXTRAS: NewExtra[] = [
  { name: 'Extra Boiled Eggs', sku: 'EXT009', price: 8, description: 'Extra portion of boiled eggs.' },
  { name: 'Omelette', sku: 'EXT010', price: 18, description: 'Omelette.' },
  { name: 'Oil Rice', sku: 'EXT011', price: 100, description: 'Oil rice.' },
  { name: 'Extra Chicken', sku: 'EXT012', price: 30, description: 'Extra portion of chicken.' },
  { name: 'Extra Beef', sku: 'EXT013', price: 25, description: 'Extra portion of beef.' },
];

async function main() {
  const db = appDb();

  // 1. Resolve the tenant by slug (same query resolveTenant.ts / the main seed use).
  const tenantSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found in Firestore. Provision it first.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const root = db.collection('tenants').doc(tenantId);
  console.log(`🌱 Adding Extras → tenants/${tenantId}\n`);

  // 2. Resolve (or defensively create) the "Extras" category.
  const catSnap = await root.collection('categories').where('name', '==', CATEGORY_NAME).limit(1).get();
  let cat: { id: string; name: string; color: string | null };
  if (!catSnap.empty) {
    const d = catSnap.docs[0];
    cat = { id: d.id, name: (d.get('name') as string) ?? CATEGORY_NAME, color: (d.get('color') as string) ?? CATEGORY_COLOR };
    console.log(`📂 Found category "${cat.name}" (${cat.id})`);
  } else {
    const sortOrder = (await root.collection('categories').get()).size;
    const ref = root.collection('categories').doc();
    await ref.set({
      name: CATEGORY_NAME,
      description: CATEGORY_DESCRIPTION,
      color: CATEGORY_COLOR,
      sortOrder,
      isActive: true,
      group: 'Food',
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    cat = { id: ref.id, name: CATEGORY_NAME, color: CATEGORY_COLOR };
    console.log(`📂 Created category "${cat.name}" (${cat.id})`);
  }

  // 3. Build the set of existing products (by sku + name) for idempotency.
  const allProducts = await root.collection('products').get();
  const existingSkus = new Set<string>();
  const existingNames = new Set<string>();
  for (const d of allProducts.docs) {
    const sku = d.get('skuLower') as string | null;
    const name = d.get('nameLower') as string | null;
    if (sku) existingSkus.add(sku);
    if (name) existingNames.add(name);
  }

  // 4. Insert each new item if not already present.
  let added = 0;
  let skipped = 0;
  for (const item of NEW_EXTRAS) {
    const skuLower = item.sku.toLowerCase();
    const nameLower = item.name.toLowerCase();
    if (existingSkus.has(skuLower) || existingNames.has(nameLower)) {
      console.log(`   = skip ${item.name} (${item.sku}) — already exists`);
      skipped++;
      continue;
    }
    await root.collection('products').doc().set({
      name: item.name,
      nameLower,
      sku: item.sku,
      skuLower,
      barcode: null,
      barcodeLower: null,
      description: item.description,
      costPriceCents: toCents(item.price),
      sellingPriceCents: toCents(item.price),
      quantity: 100,
      minStock: 8,
      categoryId: cat.id,
      categoryName: cat.name,
      categoryColor: cat.color,
      isActive: true,
      giftOnly: false,
      image: null,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    console.log(`   + ${item.name} (${item.sku}) — GHS ${item.price}`);
    added++;
  }
  console.log(`\n✅ Added ${added}, skipped ${skipped}.`);

  // 5. Verify: list every product currently in the Extras category.
  const extrasNow = await root.collection('products').where('categoryId', '==', cat.id).get();
  console.log(`\n📋 "${cat.name}" now has ${extrasNow.size} products:`);
  const rows = extrasNow.docs
    .map((d) => ({
      sku: (d.get('sku') as string | null) ?? '—',
      name: d.get('name') as string,
      price: fromCents((d.get('sellingPriceCents') as number) ?? 0),
    }))
    .sort((a, b) => a.sku.localeCompare(b.sku));
  for (const r of rows) {
    console.log(`   ${r.sku.padEnd(8)} ${r.name.padEnd(28)} GHS ${r.price}`);
  }

  console.log('\n🎉 Done.');
}

main().catch((err) => {
  console.error('❌ Add-extras failed:', err);
  process.exit(1);
});
