#!/usr/bin/env tsx
/**
 * Update the Smoovie "Daily Menu" dishes with the real prices + descriptions
 * from the July 2026 WhatsApp daily-menu flyers (7 days x 5 dishes).
 *
 * The dishes were originally seeded (seed-smoovie-menu.ts) as `privateOnly`
 * products at price 0. This patches each one — matched by its stable SKU
 * (DLYSUN1..DLYSAT5) — with sellingPriceCents (= costPriceCents, matching the
 * tenant's cost==selling convention) and the flyer's subtitle description.
 *
 * Safe + idempotent: only touches the 35 daily-menu products, only sets price +
 * description, leaves everything else (day assignments, links, orders) alone.
 *
 * Usage:
 *   cd server && npx tsx scripts/update-smoovie-daily-prices.ts --dry-run
 *   cd server && npx tsx scripts/update-smoovie-daily-prices.ts
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS -> SA JSON).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { toCents } from '../src/lib/money.js';

const TENANT_SLUG = 'smoovie';
const dryRun = process.argv.includes('--dry-run');

/** SKU -> { price in GHS, flyer subtitle }. Keyed by the seed's daily SKUs. */
const DAILY: Record<string, { price: number; description: string }> = {
  // Sunday
  DLYSUN1: { price: 60, description: 'Wele, crab, salmon & beef' },
  DLYSUN2: { price: 100, description: 'Goat or chicken, with salmon or dry fish' },
  DLYSUN3: { price: 60, description: 'Cow meat, chicken wings & yamuade' },
  DLYSUN4: { price: 100, description: 'Goat, salmon, dry fish, amane & chicken' },
  DLYSUN5: { price: 60, description: 'No meat — cocoyam mash' },
  // Monday
  DLYMON1: { price: 60, description: 'Chicken, with boiled egg & sausage' },
  DLYMON2: { price: 60, description: 'Honey-glazed chicken wings' },
  DLYMON3: { price: 100, description: 'Goat or chicken, with salmon or dry fish' },
  DLYMON4: { price: 60, description: 'Salmon, sausage & chicken' },
  DLYMON5: { price: 100, description: 'Grilled tilapia' },
  // Tuesday
  DLYTUE1: { price: 60, description: 'Grilled chicken' },
  DLYTUE2: { price: 60, description: 'Cow meat, chicken wings & yamuade' },
  DLYTUE3: { price: 60, description: 'Wele, cow meat & boiled egg' },
  DLYTUE4: { price: 60, description: 'Goat meat, with boiled egg' },
  DLYTUE5: { price: 60, description: 'Poku, boiled egg, salmon & cow meat' },
  // Wednesday
  DLYWED1: { price: 60, description: 'Chicken' },
  DLYWED2: { price: 60, description: 'Beef & yamuade' },
  DLYWED3: { price: 60, description: 'Beef' },
  DLYWED4: { price: 100, description: 'Goat, salmon, dry fish, amane & chicken' },
  DLYWED5: { price: 60, description: 'Cow meat, chicken wings, salmon & yamuade' },
  // Thursday
  DLYTHU1: { price: 60, description: 'Chicken, beef & sausage' },
  DLYTHU2: { price: 60, description: 'Wele, crab, salmon & beef' },
  DLYTHU3: { price: 60, description: 'Salmon, pear & boiled egg' },
  DLYTHU4: { price: 60, description: 'Salmon, pear & boiled egg' },
  DLYTHU5: { price: 60, description: 'BBQ wings & turkey tail' },
  // Friday
  DLYFRI1: { price: 60, description: 'Wele, cow meat & boiled egg' },
  DLYFRI2: { price: 60, description: 'Salmon & boiled egg' },
  DLYFRI3: { price: 60, description: 'Fried egg & turkey tail' },
  DLYFRI4: { price: 100, description: 'Snail, crab, dry fish & cow meat' },
  DLYFRI5: { price: 60, description: 'Salmon, boiled egg & beef' },
  // Saturday
  DLYSAT1: { price: 60, description: 'Fried fish & chicken' },
  DLYSAT2: { price: 100, description: 'Tilapia, tolobeef & dry fish' },
  DLYSAT3: { price: 100, description: 'Goat, salmon, dry fish, amane & chicken' },
  DLYSAT4: { price: 60, description: 'Wele, cow meat & boiled egg' },
  DLYSAT5: { price: 60, description: 'Grilled chicken' },
};

async function main() {
  const db = appDb();

  const tenantSnap = await db
    .collection('tenants')
    .where('slug', '==', TENANT_SLUG)
    .limit(1)
    .get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const products = db.collection('tenants').doc(tenantId).collection('products');
  console.log(
    `💰 Updating Smoovie daily-menu prices → tenants/${tenantId}${dryRun ? ' (DRY RUN — no writes)' : ''}\n`,
  );

  // Load all daily-menu products once (privateOnly), key by SKU.
  const snap = await products.where('privateOnly', '==', true).get();
  const bySku = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
  for (const doc of snap.docs) {
    const sku = (doc.data() as { sku?: string }).sku;
    if (sku) bySku.set(sku, doc);
  }
  console.log(`Found ${snap.size} private-only products (${bySku.size} with a SKU).\n`);

  let updated = 0;
  const missing: string[] = [];
  for (const [sku, { price, description }] of Object.entries(DAILY)) {
    const doc = bySku.get(sku);
    if (!doc) {
      missing.push(sku);
      continue;
    }
    const data = doc.data() as { name?: string; sellingPriceCents?: number };
    const cents = toCents(price);
    const was = ((data.sellingPriceCents ?? 0) / 100).toFixed(2);
    console.log(
      `  ${sku.padEnd(8)} ${(data.name ?? '').padEnd(42)} GH¢${was} → GH¢${price.toFixed(2)}  "${description}"`,
    );
    if (!dryRun) {
      await doc.ref.update({
        sellingPriceCents: cents,
        costPriceCents: cents,
        description,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    updated++;
  }

  console.log(`\n${dryRun ? 'Would update' : 'Updated'} ${updated}/${Object.keys(DAILY).length} dishes.`);
  if (missing.length) {
    console.log(`⚠️  ${missing.length} SKUs not found (re-run seed-smoovie-menu.ts?): ${missing.join(', ')}`);
  }
  console.log(`\n🎉 Done${dryRun ? ' (DRY RUN — nothing written)' : ''}.`);
}

main().catch((err) => {
  console.error('❌ Update failed:', err);
  process.exit(1);
});
