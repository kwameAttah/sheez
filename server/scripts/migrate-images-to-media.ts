#!/usr/bin/env tsx
/**
 * Migrate product images to Supabase Storage + Media library.
 *
 * Reads local image files from client/public/images/products/, uploads each
 * to Supabase Storage, creates a Media record, and updates the product's
 * image URL — all idempotently.
 *
 * Usage:
 *   server/node_modules/.bin/tsx server/scripts/migrate-images-to-media.ts
 */

import path from 'path';
import dotenv from 'dotenv';

// Load env files (server/.env first for ENCRYPTION_KEY, then root for fallback)
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import fs from 'fs';
import { PrismaClient } from '@prisma/client';
import { PrismaClient as CentralPrismaClient } from '../../node_modules/.prisma/central-client/index.js';
import { decrypt } from '../src/lib/encryption.js';
import { createClient } from '@supabase/supabase-js';

const TENANT_SLUG = 'somerton-valley-restaurant';
const MEDIA_BUCKET = 'media';
const IMAGES_DIR = path.resolve(__dirname, '..', '..', 'client', 'public', 'images', 'products');

function appendConnectionLimit(url: string): string {
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}connection_limit=1`;
}

async function main() {
  // 1. Look up tenant in central DB and decrypt its database URL
  // Use own central client with connection_limit=1 to avoid pool exhaustion
  const centralPrisma = new CentralPrismaClient({
    log: ['error'],
    datasources: { db: { url: appendConnectionLimit(process.env.CENTRAL_DATABASE_URL!) } },
  });

  const tenant = await centralPrisma.tenant.findUnique({
    where: { slug: TENANT_SLUG },
  });

  if (!tenant) {
    console.error(`Tenant "${TENANT_SLUG}" not found. Provision it first.`);
    process.exit(1);
  }

  const dbUrl = decrypt(tenant.dbUrl);

  // Disconnect central client to free up pooler connections before tenant connects
  await centralPrisma.$disconnect();

  const prisma = new PrismaClient({
    log: ['error'],
    datasources: { db: { url: appendConnectionLimit(dbUrl) } },
  });

  try {
    // 2. Verify Supabase is configured
    const supabaseUrl = process.env.SUPABASE_URL;
    const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

    if (!supabaseUrl || !supabaseKey) {
      console.error('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set in server/.env');
      process.exit(1);
    }

    const supabase = createClient(supabaseUrl, supabaseKey);

    // Ensure the media bucket exists (create if missing)
    const { data: buckets } = await supabase.storage.listBuckets();
    if (!buckets?.find(b => b.name === MEDIA_BUCKET)) {
      const { error: bucketError } = await supabase.storage.createBucket(MEDIA_BUCKET, {
        public: true,
        fileSizeLimit: 10 * 1024 * 1024, // 10 MB
      });
      if (bucketError) {
        console.error(`Failed to create bucket "${MEDIA_BUCKET}": ${bucketError.message}`);
        process.exit(1);
      }
      console.log(`🪣 Created storage bucket "${MEDIA_BUCKET}"`);
    }

    console.log('📸 Migrating product images to Supabase Storage + Media library\n');

    // Ensure Media table exists in tenant schema (may be missing if tenant was provisioned before media feature)
    const tenantSchema = 'tenant_' + TENANT_SLUG.replace(/-/g, '_');
    await prisma.$executeRawUnsafe(`
      CREATE TABLE IF NOT EXISTS "${tenantSchema}"."Media" (
        "id"           TEXT NOT NULL,
        "filename"     TEXT NOT NULL,
        "originalName" TEXT NOT NULL,
        "url"          TEXT NOT NULL,
        "mimeType"     TEXT NOT NULL,
        "size"         INTEGER NOT NULL,
        "width"        INTEGER,
        "height"       INTEGER,
        "alt"          TEXT,
        "folder"       TEXT NOT NULL DEFAULT '',
        "uploadedById" TEXT NOT NULL,
        "createdAt"    TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
        "updatedAt"    TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
        CONSTRAINT "Media_pkey" PRIMARY KEY ("id"),
        CONSTRAINT "Media_uploadedById_fkey" FOREIGN KEY ("uploadedById") REFERENCES "${tenantSchema}"."User"("id") ON DELETE RESTRICT ON UPDATE CASCADE
      )
    `);
    await prisma.$executeRawUnsafe(`CREATE INDEX IF NOT EXISTS "Media_folder_idx" ON "${tenantSchema}"."Media"("folder")`);
    await prisma.$executeRawUnsafe(`CREATE INDEX IF NOT EXISTS "Media_uploadedById_idx" ON "${tenantSchema}"."Media"("uploadedById")`);
    console.log('✅ Media table verified\n');

    // 3. Get admin user for media upload attribution
    const adminUser = await prisma.user.findFirst({ where: { role: 'ADMIN' } });
    if (!adminUser) {
      console.error('No ADMIN user found in tenant database.');
      process.exit(1);
    }

    // 4. Discover local image files
    if (!fs.existsSync(IMAGES_DIR)) {
      console.error(`Images directory not found: ${IMAGES_DIR}`);
      process.exit(1);
    }

    const imageFiles = fs.readdirSync(IMAGES_DIR).filter(f => f.endsWith('.jpg')).sort();
    console.log(`Found ${imageFiles.length} image files in ${IMAGES_DIR}\n`);

    // 5. Build SKU → Product map
    const allProducts = await prisma.product.findMany({ select: { id: true, sku: true, image: true } });
    const productBySku = new Map(allProducts.map(p => [p.sku, p]));

    // 6. Process each image
    let uploaded = 0;
    let skipped = 0;
    let failed = 0;

    for (const filename of imageFiles) {
      const sku = path.basename(filename, '.jpg');
      const product = productBySku.get(sku);

      if (!product) {
        console.log(`  ⏭️  ${filename} — no matching product for SKU "${sku}", skipping`);
        skipped++;
        continue;
      }

      const filePath = path.join(IMAGES_DIR, filename);
      const fileBuffer = fs.readFileSync(filePath);
      const storagePath = `${TENANT_SLUG}/products/${sku}.jpg`;

      // Upload to Supabase Storage (upsert)
      const { error: uploadError } = await supabase.storage
        .from(MEDIA_BUCKET)
        .upload(storagePath, fileBuffer, {
          contentType: 'image/jpeg',
          upsert: true,
        });

      if (uploadError) {
        console.warn(`  ❌ ${filename} — upload failed: ${uploadError.message}`);
        failed++;
        continue;
      }

      const { data: urlData } = supabase.storage
        .from(MEDIA_BUCKET)
        .getPublicUrl(storagePath);
      const imageUrl = urlData.publicUrl;

      // Upsert Media record (deterministic ID)
      await prisma.media.upsert({
        where: { id: `media-${sku}` },
        update: { url: imageUrl, size: fileBuffer.length },
        create: {
          id: `media-${sku}`,
          filename: storagePath,
          originalName: `${sku}.jpg`,
          url: imageUrl,
          mimeType: 'image/jpeg',
          size: fileBuffer.length,
          folder: 'products',
          uploadedById: adminUser.id,
        },
      });

      // Update product image URL
      await prisma.product.update({
        where: { id: product.id },
        data: { image: imageUrl },
      });

      console.log(`  ✅ ${filename} → ${imageUrl}`);
      uploaded++;
    }

    // 7. Summary
    console.log(`\n📊 Migration complete:`);
    console.log(`   Uploaded: ${uploaded}`);
    console.log(`   Skipped:  ${skipped}`);
    console.log(`   Failed:   ${failed}`);
  } finally {
    await prisma.$disconnect();
    await centralPrisma.$disconnect();
  }
}

main().catch((err) => {
  console.error('Migration failed:', err);
  process.exit(1);
});
