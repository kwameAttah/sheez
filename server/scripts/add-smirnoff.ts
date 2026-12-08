#!/usr/bin/env tsx
/**
 * Add the Smirnoff (Ice) product to the Crispy Crust Beer menu (from the updated
 * drinks PDF) with its bottle photo. Idempotent: creates the product if missing,
 * otherwise updates it; uploads the image and upserts the media doc.
 *
 * Usage: cd server && npx tsx scripts/add-smirnoff.ts
 */
import path from 'path';
import fs from 'fs';
import dotenv from 'dotenv';
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });
import { FieldValue } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../src/lib/firestore.js';

const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
const SLUG = 'smirnoff';
const SKU = 'BER006';
const NAME = 'Smirnoff';
const PRICE = 35;
const DESCRIPTION = 'Smirnoff Ice — chilled vodka mix drink with a pineapple finish.';
const SRC = path.resolve(__dirname, 'assets', 'crispy-crust-ai', `${SLUG}.jpg`);
const VERSION = Date.now();

let _storage: Storage | null = null;
const storage = () => (_storage ??= new Storage());

async function main() {
  const db = appDb();
  const t = await db.collection('tenants').where('slug', '==', 'crispy-crust').limit(1).get();
  if (t.empty) { console.error('tenant not found'); process.exit(1); }
  const root = db.collection('tenants').doc(t.docs[0].id);

  const catSnap = await root.collection('categories').where('name', '==', 'Beer').limit(1).get();
  if (catSnap.empty) { console.error('Beer category not found'); process.exit(1); }
  const cat = catSnap.docs[0];

  // 1. Upload image.
  const objectPath = `crispy-crust/products/${SLUG}.jpg`;
  const gcsFile = storage().bucket(BUCKET).file(objectPath);
  await gcsFile.save(fs.readFileSync(SRC), {
    contentType: 'image/jpeg', resumable: false,
    metadata: { cacheControl: 'public, max-age=31536000' },
  });
  try { await gcsFile.makePublic(); } catch {}
  const url = `https://storage.googleapis.com/${BUCKET}/${encodeURIComponent(objectPath)}?v=${VERSION}`;

  // 2. Create or update the product (match seed-crispy-crust.ts shape).
  const data = {
    name: NAME,
    nameLower: NAME.toLowerCase(),
    sku: SKU,
    skuLower: SKU.toLowerCase(),
    barcode: null,
    barcodeLower: null,
    description: DESCRIPTION,
    costPriceCents: PRICE * 100,
    sellingPriceCents: PRICE * 100,
    quantity: 100,
    minStock: 8,
    categoryId: cat.id,
    categoryName: 'Beer',
    categoryColor: (cat.data() as { color?: string }).color ?? '#CA8A04',
    isActive: true,
    giftOnly: false,
    image: url,
    updatedAt: FieldValue.serverTimestamp(),
  };
  const existing = await root.collection('products').where('sku', '==', SKU).limit(1).get();
  if (existing.empty) {
    await root.collection('products').doc().set({ ...data, createdAt: FieldValue.serverTimestamp() });
    console.log(`+ created product ${NAME} (${SKU}) in Beer @ GH₵${PRICE}`);
  } else {
    await existing.docs[0].ref.update(data);
    console.log(`↻ updated existing ${NAME} (${SKU})`);
  }

  // 3. Upsert media doc.
  const media = root.collection('media');
  const m = {
    filename: objectPath, originalName: `${SLUG}.jpg`, originalNameLower: `${SLUG}.jpg`,
    url, mimeType: 'image/jpeg', size: fs.statSync(SRC).size, alt: NAME, altLower: NAME.toLowerCase(),
    folder: 'products', uploadedById: '', uploadedByName: 'AI photo set 2026-06',
  };
  const em = await media.where('filename', '==', objectPath).limit(1).get();
  if (em.empty) await media.doc().set({ ...m, createdAt: FieldValue.serverTimestamp() });
  else await em.docs[0].ref.update(m);
  console.log('media doc upserted; image:', url);
}
main().catch((e) => { console.error(e); process.exit(1); });
