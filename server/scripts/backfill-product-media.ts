#!/usr/bin/env tsx
/**
 * Backfill the Media library from existing product images (Firestore).
 *
 * The Crispy Crust seed (seed-crispy-crust.ts) writes each product's image URL
 * directly onto the product doc but never creates a document in the tenant's
 * `media` collection — so the Media library page shows "No media yet" and the
 * product image picker (which reads the same collection) is empty.
 *
 * This script reads every product for a tenant, collects the DISTINCT `image`
 * URLs (real Crispy Crust photos AND Unsplash stock fallbacks), and creates a
 * matching `media` document for any URL not already present. It is idempotent —
 * dedupes by `url`, skips URLs that already have a media doc — so it's safe to
 * re-run, including after a re-seed.
 *
 * Media doc shape matches mediaService.upload() (server/src/services/media.service.ts).
 *
 * Usage:
 *   cd server && npx tsx scripts/backfill-product-media.ts [tenant-slug]
 *   (tenant-slug defaults to "crispy-crust")
 *
 * Requires Application Default Credentials for the sheez project with
 * Firestore write + Storage read access (same as the seed), e.g.
 *   GOOGLE_APPLICATION_CREDENTIALS=<sheez service-account.json>
 *   (or `gcloud auth application-default login`).
 * Optional: SHEEZ_MEDIA_BUCKET (defaults to sheez-app.firebasestorage.app),
 *           FIRESTORE_DB_ID (defaults to "default").
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../src/lib/firestore.js';

const TENANT_SLUG = process.argv[2] || 'crispy-crust';
const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
const STORAGE_PREFIX = `https://storage.googleapis.com/${BUCKET}/`;

let _storage: Storage | null = null;
function storage() {
  if (!_storage) _storage = new Storage();
  return _storage;
}

/** The GCS object path for a bucket-hosted URL, or null for external URLs. */
function objectPathFor(url: string): string | null {
  if (!url.startsWith(STORAGE_PREFIX)) return null;
  return decodeURIComponent(url.slice(STORAGE_PREFIX.length));
}

/** Display name from a URL: decoded basename without query string. */
function originalNameFor(url: string, objectPath: string | null): string {
  const source = objectPath ?? url.split('?')[0];
  const base = source.split('/').pop() || source;
  return decodeURIComponent(base);
}

function mimeTypeFor(name: string): string {
  if (/\.png$/i.test(name)) return 'image/png';
  if (/\.webp$/i.test(name)) return 'image/webp';
  if (/\.gif$/i.test(name)) return 'image/gif';
  return 'image/jpeg';
}

/** GCS object size in bytes, or 0 when unknown / external. */
async function sizeFor(objectPath: string | null): Promise<number> {
  if (!objectPath) return 0;
  try {
    const [meta] = await storage().bucket(BUCKET).file(objectPath).getMetadata();
    return Number(meta.size) || 0;
  } catch {
    return 0;
  }
}

async function main() {
  const db = appDb();

  // 1. Resolve the tenant by slug (same query as resolveTenant.ts / the seed).
  const tenantSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found in Firestore. Provision it first.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const root = db.collection('tenants').doc(tenantId);
  console.log(`🗂️  Backfilling media for "${TENANT_SLUG}" → tenants/${tenantId}\n`);

  // 2. Collect distinct product image URLs → first referencing product name.
  const productSnap = await root.collection('products').get();
  const urlToProductName = new Map<string, string>();
  for (const doc of productSnap.docs) {
    const data = doc.data() as { image?: string | null; name?: string };
    const url = (data.image ?? '').trim();
    if (!url) continue;
    if (!urlToProductName.has(url)) urlToProductName.set(url, data.name ?? '');
  }
  console.log(
    `📦 ${productSnap.size} products → ${urlToProductName.size} distinct image URLs`,
  );

  // 3. Create a media doc per distinct URL that doesn't already have one.
  const media = root.collection('media');
  let created = 0;
  let skipped = 0;
  let errors = 0;

  for (const [url, productName] of urlToProductName) {
    try {
      const existing = await media.where('url', '==', url).limit(1).get();
      if (!existing.empty) {
        skipped++;
        continue;
      }

      const objectPath = objectPathFor(url);
      const originalName = originalNameFor(url, objectPath);
      const alt = productName || null;

      await media.doc().set({
        filename: objectPath ?? url,
        originalName,
        originalNameLower: originalName.toLowerCase(),
        url,
        mimeType: mimeTypeFor(originalName),
        size: await sizeFor(objectPath),
        alt,
        altLower: alt ? alt.toLowerCase() : null,
        folder: 'products',
        uploadedById: '',
        uploadedByName: 'Seed import',
        createdAt: FieldValue.serverTimestamp(),
      });
      created++;
      console.log(`   + ${originalName}${alt ? `  (${alt})` : ''}`);
    } catch (err) {
      errors++;
      console.error(`   ✗ ${url}:`, err instanceof Error ? err.message : 'unknown error');
    }
  }

  console.log(`\n✅ Done — created ${created}, skipped ${skipped}, errors ${errors}`);
  if (errors > 0) process.exit(1);
}

main().catch((err) => {
  console.error('❌ Backfill failed:', err);
  process.exit(1);
});
