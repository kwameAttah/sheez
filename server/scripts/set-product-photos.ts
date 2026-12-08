#!/usr/bin/env tsx
/**
 * Set Crispy Crust product photos from the curated dish sheet (June 2026).
 *
 * For each dish it: (1) uploads the crop in assets/crispy-crust-ai/<slug>.jpg to
 * gs://<bucket>/crispy-crust/products/<slug>.jpg (overwrites + makes public),
 * (2) points the matching product (looked up by SKU) at a cache-busted public
 * URL — the `?v=` bumps the browser/CDN cache key so REPLACED images refresh
 * immediately instead of serving the year-cached old photo, and (3) upserts the
 * tenant `media` document (one per object, keyed by GCS path) so the image shows
 * in the Media library and product image picker.
 *
 * Idempotent — re-running re-uploads and updates the same product + media docs.
 *
 * Usage:
 *   cd server && npx tsx scripts/set-product-photos.ts            # apply
 *   cd server && DRY_RUN=1 npx tsx scripts/set-product-photos.ts  # check only
 *
 * Requires Application Default Credentials for the sheez project with
 * Firestore + Storage write access (same as seed-crispy-crust.ts), e.g.
 *   GOOGLE_APPLICATION_CREDENTIALS=<sheez service-account.json>
 *   (or `gcloud auth application-default login`).
 */

import path from 'path';
import fs from 'fs';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../src/lib/firestore.js';

const TENANT_SLUG = 'crispy-crust';
const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
const SRC_DIR = path.resolve(__dirname, 'assets', 'crispy-crust-ai');
const DRY = process.env.DRY_RUN === '1';
// Optional comma-separated slug allowlist (e.g. ONLY=tuna-egg-salad,turkey-stew)
// to re-apply just a subset without re-uploading everything.
const ONLY = (process.env.ONLY || '').split(',').map((s) => s.trim()).filter(Boolean);
const VERSION = Date.now();

// slug (asset filename) -> product SKU + display name (used as media alt).
// Batch 2 — curated dish/drink sheets (June 2026). Excludes wrong-content
// AI images: Crispy Classic (fried chicken), Bee's Nest & Crispy Sunrise
// (food, not cocktails) — those keep their existing photos.
const ITEMS: { slug: string; sku: string; name: string }[] = [
  // --- Food ---
  { slug: 'crispy-potato-salad',          sku: 'SLD001', name: 'Crispy Potato Salad' },
  { slug: 'french-fries',                 sku: 'EXT002', name: 'French Fries' },
  { slug: 'fried-sweet-potatoes',         sku: 'EXT003', name: 'Fried Sweet Potatoes' },
  { slug: 'yam-chips',                    sku: 'EXT007', name: 'Yam Chips' },
  { slug: 'boiled-yam',                   sku: 'EXT008', name: 'Boiled Yam' },
  { slug: 'crispy-fried-rice',            sku: 'EXT005', name: 'Crispy Fried Rice' },
  { slug: 'garden-egg-stew',              sku: 'GHA002', name: 'Garden Egg Stew' },
  { slug: 'goat-suya',                    sku: 'MNS004', name: 'Goat Suya' },
  { slug: 'kelewele-aioli',               sku: 'STR004', name: 'Kelewele Aioli' },
  { slug: 'kokonte-groundnut-soup',       sku: 'WKD002', name: 'Kokonte & Groundnut / Palmnut Soup' },
  { slug: 'kyebom',                       sku: 'BRK004', name: 'Kyebɔm' },
  { slug: 'lamb-chops',                   sku: 'MNS007', name: 'Lamb Chops' },
  { slug: 'plain-rice',                   sku: 'EXT006', name: 'Plain Rice' },
  { slug: 'pork',                         sku: 'MNS003', name: 'Pork' },
  { slug: 'banku-tilapia',                sku: 'MNS005', name: 'Banku & Tilapia' },
  { slug: 'pork-feet-stew',               sku: 'CHF002', name: 'Pork Feet Stew' },
  { slug: 'tomato-egg-stew',              sku: 'CHF001', name: 'Tomato Egg Stew' },
  { slug: 'rice-balls-groundnut-soup',    sku: 'WKD001', name: 'Rice Balls & Groundnut / Palmnut Soup' },
  { slug: 'samosa',                       sku: 'STR001', name: 'Samosa' },
  { slug: 'spicy-wele-sauce',             sku: 'CHF003', name: 'Spicy Wele Sauce' },
  { slug: 'banku',                        sku: 'EXT001', name: 'Banku' },
  { slug: 'etor',                         sku: 'GHA003', name: 'Etor' },
  { slug: 'palava-sauce',                 sku: 'GHA001', name: 'Palava Sauce' },
  { slug: 'banku-okro-stew',              sku: 'GHA004', name: 'Banku & Okro Stew' },
  { slug: 'jollof-rice',                  sku: 'EXT004', name: 'Jollof Rice' },
  { slug: 'spicy-fried-chicken',          sku: 'MNS002', name: 'Spicy Fried Chicken' },
  { slug: 'sunrise-chop-up',              sku: 'BRK003', name: 'Sunrise Chop Up' },
  { slug: 'suya-tacos',                   sku: 'STR002', name: 'Suya Tacos' },
  { slug: 'the-brunch-board',             sku: 'BRK001', name: 'The Brunch Board' },
  { slug: 'crispy-classic',               sku: 'BRK002', name: 'Crispy Classic' },
  { slug: 'tuna-egg-salad',               sku: 'SLD003', name: 'Tuna-Egg Salad' },
  { slug: 'turkey-stew',                  sku: 'PST005', name: 'Turkey Stew' },
  { slug: 'cabbage-stew',                 sku: 'PST004', name: 'Cabbage Stew' },
  { slug: 'turkey-wings',                 sku: 'MNS006', name: 'Turkey Wings' },
  // --- Drinks ---
  { slug: 'agavita-tequila',              sku: 'TEQ002', name: 'Agavita Tequila' },
  { slug: 'ascondi-agor',                 sku: 'WIN007', name: 'Ascondi Agor (Bottle)' },
  { slug: 'bees-nest',                    sku: 'COC001', name: "Bee's Nest" },
  { slug: 'blue-lagoon',                  sku: 'COC004', name: 'Blue Lagoon' },
  { slug: 'blue-lagoon-mocktail',         sku: 'MOC003', name: 'Blue Lagoon (Mocktail)' },
  { slug: 'ceres',                        sku: 'SFT004', name: 'Ceres' },
  { slug: 'club-beer',                    sku: 'BER002', name: 'Club Beer' },
  { slug: 'coca-cola',                    sku: 'SFT001', name: 'Coca-Cola' },
  { slug: 'corona-beer',                  sku: 'BER001', name: 'Corona Beer' },
  { slug: 'crispy-sunrise',               sku: 'COC003', name: 'Crispy Sunrise' },
  { slug: 'crispy-sunrise-mocktail',      sku: 'MOC002', name: 'Crispy Sunrise (Mocktail)' },
  { slug: 'fireball',                     sku: 'LIQ006', name: 'Fireball' },
  { slug: 'freixenet',                    sku: 'PRO001', name: 'Freixenet (Bottle)' },
  { slug: 'gibbons',                      sku: 'LIQ005', name: "Gibbon's" },
  { slug: 'guinness',                     sku: 'BER005', name: 'Guinness' },
  { slug: 'heineken-beer',                sku: 'BER004', name: 'Heineken Beer' },
  { slug: 'house-wine-glass',             sku: 'WIN001', name: 'House Wine (Glass)' },
  { slug: 'itinera',                      sku: 'PRO002', name: 'Itinera (Bottle)' },
  { slug: 'jack-daniels',                 sku: 'LIQ002', name: "Jack Daniel's" },
  { slug: 'jagermeister',                 sku: 'LIQ001', name: 'Jägermeister' },
  { slug: 'johnnie-walker',               sku: 'LIQ003', name: 'Johnnie Walker' },
  { slug: 'johnnie-walker-black-label',   sku: 'LIQ004', name: 'Johnnie Walker Black Label' },
  { slug: 'long-mountain',                sku: 'WIN004', name: 'Long Mountain (Bottle)' },
  { slug: 'malt',                         sku: 'SFT002', name: 'Malt' },
  { slug: 'mini-club',                    sku: 'BER003', name: 'Mini Club' },
  { slug: 'mosketto',                     sku: 'WIN002', name: 'Mosketto (Bottle)' },
  { slug: 'nederburg',                    sku: 'WIN006', name: 'Nederburg (Bottle)' },
  { slug: 'olmeca-tequila',               sku: 'TEQ001', name: 'Olmeca Tequila' },
  { slug: 'red-bull',                     sku: 'SFT005', name: 'Red Bull' },
  { slug: 'shirley-temple',               sku: 'MOC001', name: 'Shirley Temple' },
  { slug: 'silk-and-spice',               sku: 'WIN005', name: 'Silk & Spice (Bottle)' },
  { slug: 'skinny-spritz',                sku: 'COC002', name: 'Skinny Spritz' },
  { slug: 'sprite',                       sku: 'SFT003', name: 'Sprite' },
  { slug: 'vilena',                       sku: 'WIN003', name: 'Vilena (Bottle)' },
  { slug: 'water-500ml',                  sku: 'SFT006', name: 'Water (500ml)' },
  { slug: 'water-750ml',                  sku: 'SFT007', name: 'Water (750ml)' },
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

    // Find the product by SKU up front (also validates the mapping in dry run).
    const prodSnap = await root.collection('products').where('sku', '==', it.sku).limit(1).get();
    if (prodSnap.empty) {
      console.error(`  ✗ ${it.slug}: product SKU ${it.sku} not found`);
      problems++;
      continue;
    }
    const existingMedia = await mediaCol.where('filename', '==', objectPath).limit(1).get();

    if (DRY) {
      console.log(
        `  • ${it.slug}: ${(buf.length / 1024).toFixed(0)}KB → product "${prodSnap.docs[0].get('name')}" (${it.sku}), ` +
        `media ${existingMedia.empty ? 'CREATE' : 'UPDATE'}`,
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

    // 3. Upsert the media doc (one per GCS object).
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
      uploadedByName: 'AI photo set 2026-06',
    };
    if (existingMedia.empty) {
      await mediaCol.doc().set({ ...mediaData, createdAt: FieldValue.serverTimestamp() });
      console.log(`  + ${it.slug}  → ${it.sku}  (uploaded, product set, media created)`);
    } else {
      await existingMedia.docs[0].ref.update(mediaData);
      console.log(`  ↻ ${it.slug}  → ${it.sku}  (uploaded, product set, media updated)`);
    }
    ok++;
  }

  console.log(`\n${DRY ? '🧪 dry run' : '✅ done'} — ${ok} ok, ${problems} problems`);
  if (problems > 0) process.exit(1);
}

main().catch((err) => {
  console.error('❌ set-product-photos failed:', err);
  process.exit(1);
});
