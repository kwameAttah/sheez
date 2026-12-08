#!/usr/bin/env tsx
/**
 * Set Smoovie PARTY PACK (Soups & Buckets) photos — July 2026.
 *
 * Companion to set-smoovie-drink-photos.ts. Same root cause: smoovie's
 * `products.image` URLs pointed at gs://<bucket>/smoovie/products/<slug>.jpg
 * objects that were never uploaded, so every Party Pack image 403'd in
 * production. This fixes all 30.
 *
 * Assets (scripts/assets/smoovie-ai/) are ORIGINAL images generated with
 * Gemini 2.5 Flash Image from a studio food-photography prompt describing each
 * Ghanaian dish. Nothing branded here, so all 16 are fully AI-generated.
 *
 * ONE IMAGE → MANY SKUS: the 3L and 5L variants of a dish are the same food in
 * different quantities, so they share an image (this mirrors the slug scheme the
 * seed already used). 30 products map onto 16 distinct images.
 *
 * NOTE — two slugs were SPLIT versus the seed's original scheme, because the seed
 * conflated genuinely different dishes onto one image:
 *   - seed `light-soup`   served BOTH Dry Fish Light Soup and Meat Light Soup
 *     → split into `light-soup-dryfish` (SOU010) and `light-soup-meat` (SOU012)
 *   - seed `palmnut-soup` served BOTH Palmnut Soup and Dry Fish Palm Soup
 *     → split into `palmnut-soup` (SOU009) and `palm-soup-dryfish` (SOU011)
 *   A customer ordering Dry Fish Light Soup should not see a bowl of beef.
 *
 * Idempotent — re-running re-uploads and updates the same product + media docs.
 *
 * Usage:
 *   cd server && DRY_RUN=1 npx tsx scripts/set-smoovie-partypack-photos.ts
 *   cd server && npx tsx scripts/set-smoovie-partypack-photos.ts
 *   cd server && ONLY=okro-soup npx tsx scripts/set-smoovie-partypack-photos.ts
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

// One image (slug) -> every SKU that should use it. 3L/5L share the same dish photo.
type Item = { slug: string; skus: string[]; name: string };

const ITEMS: Item[] = [
  { slug: 'palava-sauce',         skus: ['SOU001A', 'SOU001B'], name: 'Palava Sauce' },
  { slug: 'tomato-stew',          skus: ['SOU002A', 'SOU002B'], name: 'Cowleg Tomato Stew' },
  { slug: 'cabbage-stew',         skus: ['SOU003A', 'SOU003B'], name: 'Cabbage Stew' },
  { slug: 'goat-stew',            skus: ['SOU004A', 'SOU004B'], name: 'Goat Meat Stew' },
  { slug: 'beef-stew',            skus: ['SOU005A', 'SOU005B'], name: 'Cow Meat Stew' },
  { slug: 'fish-stew',            skus: ['SOU006A', 'SOU006B'], name: 'Fish Stew' },
  { slug: 'okro-soup',            skus: ['SOU007A', 'SOU007B'], name: 'Okro Soup' },
  { slug: 'groundnut-soup',       skus: ['SOU008A', 'SOU008B'], name: 'Groundnut Soup' },
  { slug: 'palmnut-soup',         skus: ['SOU009A', 'SOU009B'], name: 'Palmnut Soup' },
  { slug: 'light-soup-dryfish',   skus: ['SOU010A', 'SOU010B'], name: 'Dry Fish Light Soup' },
  { slug: 'palm-soup-dryfish',    skus: ['SOU011A', 'SOU011B'], name: 'Dry Fish Palm Soup' },
  { slug: 'light-soup-meat',      skus: ['SOU012A', 'SOU012B'], name: 'Meat Light Soup' },
  { slug: 'chicken-soup',         skus: ['SOU013A', 'SOU013B'], name: 'Chicken Light Soup' },
  { slug: 'green-soup',           skus: ['SOU014A', 'SOU014B'], name: 'Green Soup' },
  { slug: 'assorted-jollof',      skus: ['SOU015'],             name: 'Jollof Rice with Goat Meat' },
  { slug: 'fried-chicken-bucket', skus: ['SOU016'],             name: 'Fried Chicken' },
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

  let products = 0;
  let images = 0;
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

    // Resolve every SKU up front (also validates the mapping in dry run).
    const refs: FirebaseFirestore.DocumentReference[] = [];
    const names: string[] = [];
    for (const sku of it.skus) {
      const snap = await root.collection('products').where('sku', '==', sku).limit(1).get();
      if (snap.empty) {
        console.error(`  ✗ ${it.slug}: product SKU ${sku} not found`);
        problems++;
        continue;
      }
      refs.push(snap.docs[0].ref);
      names.push(snap.docs[0].get('name'));
    }
    if (refs.length === 0) continue;

    const existingMedia = await mediaCol.where('filename', '==', objectPath).limit(1).get();

    if (DRY) {
      console.log(
        `  • ${it.slug.padEnd(22)} ${(buf.length / 1024).toFixed(0).padStart(4)}KB → ` +
        `${refs.length} product(s): ${names.join(' | ')}   media ${existingMedia.empty ? 'CREATE' : 'UPDATE'}`,
      );
      images++;
      products += refs.length;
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

    // 2. Point every SKU sharing this dish at the cache-busted URL.
    for (const ref of refs) {
      await ref.update({ image: url, updatedAt: FieldValue.serverTimestamp() });
    }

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
      uploadedByName: 'Party pack photo set 2026-07 (AI)',
    };
    if (existingMedia.empty) {
      await mediaCol.doc().set({ ...mediaData, createdAt: FieldValue.serverTimestamp() });
    } else {
      await existingMedia.docs[0].ref.update(mediaData);
    }
    console.log(`  + ${it.slug.padEnd(22)} → ${refs.length} product(s) [${it.skus.join(', ')}]`);
    images++;
    products += refs.length;
  }

  console.log(
    `\n${DRY ? '🧪 dry run' : '✅ done'} — ${images} images → ${products} products, ${problems} problems`,
  );
  if (problems > 0) process.exit(1);
}

main().catch((err) => {
  console.error('❌ set-smoovie-partypack-photos failed:', err);
  process.exit(1);
});
