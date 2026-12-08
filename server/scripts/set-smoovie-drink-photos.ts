#!/usr/bin/env tsx
/**
 * Set Smoovie DRINK photos (July 2026).
 *
 * Context: every one of smoovie's product `image` URLs pointed at
 * gs://<bucket>/smoovie/products/<slug>.jpg — objects that were never actually
 * uploaded, so 167/172 product images 403'd in production (broken images on the
 * POS + storefront). This script fixes the 43 DRINKS.
 *
 * Provenance of the assets in scripts/assets/smoovie-ai/:
 *   - 19 house-made drinks (boba, milkshakes, juices, smoothies, 2 cocktails):
 *     ORIGINAL images generated with Gemini 2.5 Flash Image ("Nano Banana") from
 *     a studio food-photography prompt. Rights-clean, unbranded.
 *   - 24 branded SKUs (Coke, Fanta, Guinness, Alvaro, ...): the REAL product
 *     photo was sourced, then AI-retouched (label preserved pixel-faithfully,
 *     single unit isolated, clean studio background). Branded labels are NEVER
 *     AI-invented — a fabricated label would not match the product the customer
 *     is handed.
 *
 * For each drink it: (1) uploads scripts/assets/smoovie-ai/<slug>.jpg to
 * gs://<bucket>/smoovie/products/<slug>.jpg (overwrite + public), (2) points the
 * product (looked up by SKU) at a cache-busted public URL — the `?v=` bumps the
 * CDN/browser cache key so the previously-404ing path refreshes immediately —
 * and (3) upserts the tenant `media` document (keyed by GCS path) so the image
 * shows in the Media library and the product image picker.
 *
 * Idempotent — re-running re-uploads and updates the same product + media docs.
 *
 * Usage:
 *   cd server && DRY_RUN=1 npx tsx scripts/set-smoovie-drink-photos.ts   # check
 *   cd server && npx tsx scripts/set-smoovie-drink-photos.ts             # apply
 *   cd server && ONLY=coke,fanta npx tsx scripts/set-smoovie-drink-photos.ts
 *
 * Requires ADC for the sheez project with Firestore + Storage write access.
 */

import path from 'path';
import fs from 'fs';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../src/lib/firestore.js';

const TENANT_SLUG = 'smoovie';
const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
const SRC_DIR = path.resolve(__dirname, 'assets', 'smoovie-ai');
const DRY = process.env.DRY_RUN === '1';
const ONLY = (process.env.ONLY || '').split(',').map((s) => s.trim()).filter(Boolean);
const VERSION = Date.now();

// slug (asset filename) -> product SKU + display name (used as media alt).
// `origin: AI` = fully generated; `origin: RETOUCHED` = real product photo, AI-cleaned.
type Item = { slug: string; sku: string; name: string; origin: 'AI' | 'RETOUCHED' };

const ITEMS: Item[] = [
  // --- House-made: Boba ---
  { slug: 'taro-boba',                 sku: 'BOB001', name: 'Taro-tastic Dream',                              origin: 'AI' },
  { slug: 'strawberry-boba',           sku: 'BOB002', name: 'Pinky Boo (Strawberry)',                         origin: 'AI' },
  { slug: 'biscoff-boba',              sku: 'BOB003', name: 'Dɛdɛɛdɛ (Biscoff)',                              origin: 'AI' },
  { slug: 'mango-boba',                sku: 'BOB004', name: 'Ahoufe Dua (Mango)',                             origin: 'AI' },
  // --- House-made: Milkshakes ---
  { slug: 'oreo-milkshake',            sku: 'MLK001', name: 'Tumtum Broni (Oreo)',                            origin: 'AI' },
  { slug: 'white-chocolate-milkshake', sku: 'MLK002', name: 'Ohyinani Stubborn Proud (Vanilla White Chocolate)', origin: 'AI' },
  { slug: 'pistachio-milkshake',       sku: 'MLK003', name: 'San Bra Biom (Pistachio, Vanilla)',              origin: 'AI' },
  { slug: 'strawberry-milkshake',      sku: 'MLK004', name: 'Berry Akoma (Strawberry)',                       origin: 'AI' },
  // --- House-made: Natural Fresh Juice & Yoghurt ---
  { slug: 'watermelon-juice',          sku: 'JUC001', name: 'Watermelon',                                     origin: 'AI' },
  { slug: 'pineapple-juice',           sku: 'JUC002', name: 'Pineapple',                                      origin: 'AI' },
  { slug: 'sobolo',                    sku: 'JUC003', name: 'Sobolo',                                         origin: 'AI' },
  { slug: 'yoghurt-drink',             sku: 'JUC004', name: 'Yoghurt (Vanilla, Banana, Strawberry, Taro)',    origin: 'AI' },
  // --- House-made: Smoothies ---
  { slug: 'mixed-berry-smoothie',      sku: 'SMO001', name: 'Berry Interesting (Mixed Berries)',              origin: 'AI' },
  { slug: 'oats-banana-smoothie',      sku: 'SMO002', name: 'Sunshine Pleaser (Oats, Pineapple, Banana, Ice cream)', origin: 'AI' },
  { slug: 'mango-smoothie',            sku: 'SMO003', name: 'Mango Orgasm (Mango, Apple, Pineapple, Banana)', origin: 'AI' },
  { slug: 'blueberry-chia-smoothie',   sku: 'SMO004', name: 'Coconut Blues (Blueberries, Chia seeds)',        origin: 'AI' },
  { slug: 'blueberry-peach-smoothie',  sku: 'SMO005', name: 'Bleu Paradis (Blueberry, Peach)',                origin: 'AI' },
  // --- House-made: cocktails (unbranded glass shots) ---
  { slug: 'fanta-cocktail',            sku: 'DRK005', name: 'Fanta Cocktail',                                 origin: 'AI' },
  { slug: 'bb-cocktail',               sku: 'DRK006', name: 'Bb Cocktail',                                    origin: 'AI' },
  // --- Branded SKUs: real product photo, AI-retouched (label preserved) ---
  { slug: 'coke',                      sku: 'DRK001', name: 'Coke',                                           origin: 'RETOUCHED' },
  { slug: 'fanta',                     sku: 'DRK002', name: 'Fanta',                                          origin: 'RETOUCHED' },
  { slug: 'sprite',                    sku: 'DRK003', name: 'Sprite',                                         origin: 'RETOUCHED' },
  { slug: 'fanta-lemon',               sku: 'DRK004', name: 'Fanta Lemon',                                    origin: 'RETOUCHED' },
  { slug: 'alvaro',                    sku: 'DRK007', name: 'Alvaro',                                         origin: 'RETOUCHED' },
  { slug: 'darling-lemon',             sku: 'DRK008', name: 'Darling Lemon',                                  origin: 'RETOUCHED' },
  { slug: 'guinness-malt',             sku: 'DRK009', name: 'Guinness Malt',                                  origin: 'RETOUCHED' },
  { slug: 'beta-malt',                 sku: 'DRK010', name: 'Beta Malt',                                      origin: 'RETOUCHED' },
  { slug: 'star-beer',                 sku: 'DRK011', name: 'Star',                                           origin: 'RETOUCHED' },
  { slug: 'club-beer',                 sku: 'DRK012', name: 'Club',                                           origin: 'RETOUCHED' },
  { slug: 'guinness',                  sku: 'DRK013', name: 'Guinness',                                       origin: 'RETOUCHED' },
  { slug: 'ceres-juice',               sku: 'DRK014', name: 'Ceres 1 Litre',                                  origin: 'RETOUCHED' },
  { slug: 'vody',                      sku: 'DRK015', name: 'Vody',                                           origin: 'RETOUCHED' },
  { slug: 'tampico',                   sku: 'DRK016', name: 'Tampico',                                        origin: 'RETOUCHED' },
  { slug: 'smirnoff',                  sku: 'DRK017', name: 'Smirnoff',                                       origin: 'RETOUCHED' },
  { slug: 'shandy',                    sku: 'DRK018', name: 'Shandy',                                         origin: 'RETOUCHED' },
  { slug: 'savannah',                  sku: 'DRK019', name: 'Savannah',                                       origin: 'RETOUCHED' },
  { slug: 'panache',                   sku: 'DRK020', name: 'Panache',                                        origin: 'RETOUCHED' },
  { slug: 'origin-beer',               sku: 'DRK021', name: 'Origin',                                         origin: 'RETOUCHED' },
  { slug: 'kiss-drink',                sku: 'DRK023', name: 'Kiss',                                           origin: 'RETOUCHED' },
  { slug: 'hunters',                   sku: 'DRK024', name: 'Hunters',                                        origin: 'RETOUCHED' },
  { slug: 'heineken',                  sku: 'DRK025', name: 'Heineken',                                       origin: 'RETOUCHED' },
  { slug: 'gulder',                    sku: 'DRK026', name: 'Gulder',                                         origin: 'RETOUCHED' },
  // NOTE: DRK022 "Kiss Vody" is deliberately EXCLUDED — image search returns the
  // same "Cody's Vody" can as DRK015 "Vody", so we cannot tell which product it
  // really is. Confirm with the shop, then add it here.
];

let _storage: Storage | null = null;
function storage(): Storage {
  if (!_storage) _storage = new Storage();
  return _storage;
}

async function main() {
  const db = appDb();
  const tenantSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found in Firestore.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const root = db.collection('tenants').doc(tenantId);
  const mediaCol = root.collection('media');
  console.log(`${DRY ? '🧪 DRY RUN — ' : ''}tenants/${tenantId}  bucket=${BUCKET}  v=${VERSION}\n`);

  let ok = 0;
  let problems = 0;
  for (const it of ITEMS) {
    if (ONLY.length && !ONLY.includes(it.slug)) continue;
    const localFile = path.join(SRC_DIR, `${it.slug}.jpg`);
    if (!fs.existsSync(localFile)) {
      console.error(`  ✗ ${it.slug}: missing asset ${localFile}`);
      problems++;
      continue;
    }
    const buf = fs.readFileSync(localFile);
    const objectPath = `${TENANT_SLUG}/products/${it.slug}.jpg`;
    const cleanUrl = `https://storage.googleapis.com/${BUCKET}/${encodeURIComponent(objectPath)}`;
    const url = `${cleanUrl}?v=${VERSION}`;

    const prodSnap = await root.collection('products').where('sku', '==', it.sku).limit(1).get();
    if (prodSnap.empty) {
      console.error(`  ✗ ${it.slug}: product SKU ${it.sku} not found`);
      problems++;
      continue;
    }
    const existingMedia = await mediaCol.where('filename', '==', objectPath).limit(1).get();

    if (DRY) {
      console.log(
        `  • ${it.slug.padEnd(26)} ${(buf.length / 1024).toFixed(0).padStart(4)}KB → ` +
        `"${prodSnap.docs[0].get('name')}" (${it.sku})  [${it.origin}]  media ${existingMedia.empty ? 'CREATE' : 'UPDATE'}`,
      );
      ok++;
      continue;
    }

    // 1. Upload (overwrite) + public read.
    const gcsFile = storage().bucket(BUCKET).file(objectPath);
    await gcsFile.save(buf, {
      contentType: 'image/jpeg',
      resumable: false,
      metadata: { cacheControl: 'public, max-age=31536000' },
    });
    try {
      await gcsFile.makePublic();
    } catch {
      // uniform bucket-level access — rely on public IAM
    }

    // 2. Point the product at the cache-busted URL.
    await prodSnap.docs[0].ref.update({ image: url, updatedAt: FieldValue.serverTimestamp() });

    // 3. Upsert the media doc (one per GCS object) so it shows in the Media library.
    const mediaData = {
      filename: objectPath,
      originalName: `${it.slug}.jpg`,
      originalNameLower: `${it.slug}.jpg`,
      url,
      mimeType: 'image/jpeg',
      size: buf.length,
      alt: it.name,
      altLower: it.name.toLowerCase(),
      folder: 'products',
      uploadedById: '',
      uploadedByName: `Drinks photo set 2026-07 (${it.origin})`,
    };
    if (existingMedia.empty) {
      await mediaCol.doc().set({ ...mediaData, createdAt: FieldValue.serverTimestamp() });
      console.log(`  + ${it.slug.padEnd(26)} → ${it.sku}  (uploaded, product set, media created)`);
    } else {
      await existingMedia.docs[0].ref.update(mediaData);
      console.log(`  ↻ ${it.slug.padEnd(26)} → ${it.sku}  (uploaded, product set, media updated)`);
    }
    ok++;
  }

  console.log(`\n${DRY ? '🧪 dry run' : '✅ done'} — ${ok} ok, ${problems} problems`);
  if (problems > 0) process.exit(1);
}

main().catch((err) => {
  console.error('❌ set-smoovie-drink-photos failed:', err);
  process.exit(1);
});
