#!/usr/bin/env tsx
/**
 * Seed script for the Rigazi Bites tenant.
 * Creates categories and products for a shawarma/loaded-fries restaurant.
 * Downloads product images from Pexels and uploads them to Supabase Storage.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { PrismaClient } from '@prisma/client';
import { createClient } from '@supabase/supabase-js';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';

const TENANT_SLUG = 'rigazi-bites';
const MEDIA_BUCKET = 'media';

const supabase = createClient(
  process.env.SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

// Pexels CDN image URLs (free stock photos, compressed to 800px width)
const IMAGE_SOURCES: Record<string, string> = {
  'shawarma-1.jpeg': 'https://images.pexels.com/photos/18177335/pexels-photo-18177335.jpeg?auto=compress&cs=tinysrgb&w=800',
  'shawarma-2.jpeg': 'https://images.pexels.com/photos/28897047/pexels-photo-28897047.jpeg?auto=compress&cs=tinysrgb&w=800',
  'shawarma-3.jpeg': 'https://images.pexels.com/photos/9980764/pexels-photo-9980764.jpeg?auto=compress&cs=tinysrgb&w=800',
  'loaded-fries-1.jpeg': 'https://images.pexels.com/photos/5695616/pexels-photo-5695616.jpeg?auto=compress&cs=tinysrgb&w=800',
  'loaded-fries-2.jpeg': 'https://images.pexels.com/photos/115740/pexels-photo-115740.jpeg?auto=compress&cs=tinysrgb&w=800',
};

async function downloadImage(url: string): Promise<Buffer> {
  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(`Failed to download ${url}: ${response.status} ${response.statusText}`);
  }
  const arrayBuffer = await response.arrayBuffer();
  return Buffer.from(arrayBuffer);
}

async function uploadToSupabase(filename: string, buffer: Buffer): Promise<string> {
  const storagePath = `${TENANT_SLUG}/products/${Date.now()}-${filename}`;

  const { error } = await supabase.storage
    .from(MEDIA_BUCKET)
    .upload(storagePath, buffer, {
      contentType: 'image/jpeg',
      upsert: false,
    });

  if (error) {
    throw new Error(`Upload failed for ${filename}: ${error.message}`);
  }

  const { data: urlData } = supabase.storage
    .from(MEDIA_BUCKET)
    .getPublicUrl(storagePath);

  return urlData.publicUrl;
}

async function main() {
  const tenant = await centralPrisma.tenant.findUnique({
    where: { slug: TENANT_SLUG },
  });

  if (!tenant) {
    console.error(`Tenant "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }

  const dbUrl = decrypt(tenant.dbUrl);
  const prisma = new PrismaClient({
    log: ['error'],
    datasources: { db: { url: dbUrl } },
  });

  try {
    console.log('🌱 Seeding Rigazi Bites tenant...\n');

    // Idempotency check — skip product seeding if already done
    const existingProducts = await prisma.product.count();
    const skipProducts = existingProducts > 0;
    if (skipProducts) {
      console.log(`Already has ${existingProducts} products. Skipping product seeding.`);
    }

    if (!skipProducts) {
    // --- Download and upload images ---
    console.log('📸 Downloading images from Pexels...');
    const imageUrls: Record<string, string> = {};

    for (const [filename, sourceUrl] of Object.entries(IMAGE_SOURCES)) {
      try {
        const buffer = await downloadImage(sourceUrl);
        console.log(`  Downloaded ${filename} (${(buffer.length / 1024).toFixed(0)} KB)`);
        const publicUrl = await uploadToSupabase(filename, buffer);
        imageUrls[filename] = publicUrl;
        console.log(`  Uploaded → ${publicUrl.split('/').slice(-1)[0]}`);
      } catch (err: any) {
        console.warn(`  ⚠️  Failed ${filename}: ${err.message}`);
        imageUrls[filename] = '';
      }
    }
    console.log('✅ Images uploaded\n');

    // --- Update Store Settings ---
    await prisma.storeSettings.upsert({
      where: { id: 'store' },
      update: {
        name: 'Rigazi Bites',
        currency: 'GHS',
        currencySymbol: 'GH₵',
      },
      create: {
        id: 'store',
        name: 'Rigazi Bites',
        currency: 'GHS',
        currencySymbol: 'GH₵',
      },
    });
    console.log('✅ Store settings updated (Rigazi Bites, GHS)');

    // --- Categories ---
    const categoryData = [
      { name: 'Shawarma', description: 'Signature shawarma wraps in multiple sizes', sortOrder: 0 },
      { name: 'Loaded Fries', description: 'Loaded fries with shawarma toppings', sortOrder: 1 },
    ];

    const categories: Record<string, string> = {};
    for (const c of categoryData) {
      const cat = await prisma.category.upsert({
        where: { name: c.name },
        update: {},
        create: c,
      });
      categories[c.name] = cat.id;
    }
    console.log('✅ Categories created (2)');

    // --- Products ---
    const productData = [
      { name: 'Small Shawarma', sku: 'SHW001', costPrice: 20, sellingPrice: 50, quantity: 50, categoryId: categories['Shawarma'], image: imageUrls['shawarma-1.jpeg'] },
      { name: 'Medium Shawarma', sku: 'SHW002', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Shawarma'], image: imageUrls['shawarma-2.jpeg'] },
      { name: 'Large Shawarma', sku: 'SHW003', costPrice: 28, sellingPrice: 70, quantity: 40, categoryId: categories['Shawarma'], image: imageUrls['shawarma-3.jpeg'] },
      { name: 'Extra Large Shawarma', sku: 'SHW004', costPrice: 32, sellingPrice: 80, quantity: 30, categoryId: categories['Shawarma'], image: imageUrls['shawarma-1.jpeg'] },
      { name: 'Went For Fries', sku: 'LDF001', costPrice: 28, sellingPrice: 70, quantity: 40, categoryId: categories['Loaded Fries'], image: imageUrls['loaded-fries-1.jpeg'] },
      { name: 'Really Needed Fries', sku: 'LDF002', costPrice: 40, sellingPrice: 100, quantity: 30, categoryId: categories['Loaded Fries'], image: imageUrls['loaded-fries-2.jpeg'] },
    ];

    // Get admin user for Media records
    const adminUser = await prisma.user.findFirst({
      where: { role: 'ADMIN' },
      select: { id: true },
    });

    for (const p of productData) {
      const product = await prisma.product.create({
        data: {
          name: p.name,
          sku: p.sku,
          costPrice: p.costPrice,
          sellingPrice: p.sellingPrice,
          quantity: p.quantity,
          categoryId: p.categoryId,
          image: p.image || null,
          isActive: true,
        },
      });

      // Create corresponding Media record if we have an image and an admin user
      if (p.image && adminUser) {
        const filename = p.image.split('/').pop() || p.sku + '.jpeg';
        await prisma.media.create({
          data: {
            filename: `${TENANT_SLUG}/products/${filename}`,
            originalName: `${p.name.toLowerCase().replace(/\s+/g, '-')}.jpeg`,
            url: p.image,
            mimeType: 'image/jpeg',
            size: 0,
            alt: p.name,
            folder: 'products',
            uploadedById: adminUser.id,
          },
        });
      }
    }
    console.log(`✅ Products created (${productData.length})`);

    // --- Enable Modifiers ---
    await prisma.storeSettings.update({
      where: { id: 'store' },
      data: { modifiersEnabled: true },
    });
    console.log('✅ Modifiers enabled');

    // --- Modifier Groups ---
    const allProducts = await prisma.product.findMany({ select: { id: true } });
    const productIds = allProducts.map((p) => p.id);

    const spiceLevel = await prisma.modifierGroup.create({
      data: {
        name: 'Spice Level',
        description: 'Choose your spice preference',
        required: false,
        multiSelect: false,
        minSelections: 0,
        maxSelections: 1,
        sortOrder: 0,
        modifiers: {
          create: [
            { name: 'More Spicy', priceAdjustment: 0, sortOrder: 0 },
            { name: 'Less Spicy (less pepper)', priceAdjustment: 0, sortOrder: 1 },
          ],
        },
      },
    });

    const sauceLevel = await prisma.modifierGroup.create({
      data: {
        name: 'Sauce Level',
        description: 'Choose your sauce preference',
        required: false,
        multiSelect: false,
        minSelections: 0,
        maxSelections: 1,
        sortOrder: 1,
        modifiers: {
          create: [
            { name: 'More Juicy', priceAdjustment: 0, sortOrder: 0 },
            { name: 'Less Juicy (less ketchup & mayo)', priceAdjustment: 0, sortOrder: 1 },
          ],
        },
      },
    });

    const fillings = await prisma.modifierGroup.create({
      data: {
        name: 'Fillings',
        description: 'Customize your fillings',
        required: false,
        multiSelect: true,
        minSelections: 0,
        maxSelections: 0,
        sortOrder: 2,
        modifiers: {
          create: [
            { name: 'Want Everything', priceAdjustment: 0, sortOrder: 0 },
            { name: 'Want Fries', priceAdjustment: 0, sortOrder: 1 },
            { name: 'No Fries', priceAdjustment: 0, sortOrder: 2 },
            { name: 'Want Lettuce', priceAdjustment: 0, sortOrder: 3 },
            { name: 'No Lettuce', priceAdjustment: 0, sortOrder: 4 },
            { name: 'Want Onions', priceAdjustment: 0, sortOrder: 5 },
            { name: 'No Onions', priceAdjustment: 0, sortOrder: 6 },
          ],
        },
      },
    });

    // Assign all 3 groups to all products
    const groupIds = [spiceLevel.id, sauceLevel.id, fillings.id];
    for (const productId of productIds) {
      for (const modifierGroupId of groupIds) {
        await prisma.productModifierGroup.create({
          data: { productId, modifierGroupId },
        });
      }
    }
    console.log(`✅ Modifier groups created (3 groups, 11 modifiers, assigned to ${productIds.length} products)`);
    } // end skipProducts

    // --- Feedback Form ---
    const existingForm = await prisma.feedbackForm.findUnique({
      where: { id: 'rigazi-feedback-form' },
    });

    if (existingForm) {
      console.log('✅ Feedback form already exists. Skipping.');
    } else {
      const form = await prisma.feedbackForm.create({
        data: {
          id: 'rigazi-feedback-form',
          title: 'How was your order?',
          status: 'ACTIVE',
          questions: {
            create: [
              {
                id: 'rigazi-q1',
                text: 'How was your experience today?',
                type: 'ICON_CARDS',
                sortOrder: 0,
                isRequired: true,
                options: {
                  create: [
                    { id: 'rigazi-opt-1', label: 'Loved it', iconName: 'heart', sortOrder: 0, sentiment: 'POSITIVE', action: 'THANK_YOU' },
                    { id: 'rigazi-opt-2', label: 'It was good', iconName: 'smile', sortOrder: 1, sentiment: 'POSITIVE', action: 'THANK_YOU' },
                    { id: 'rigazi-opt-3', label: 'It was okay', iconName: 'meh', sortOrder: 2, sentiment: 'NEUTRAL', action: 'FOLLOW_UP_TEXT', followUpPrompt: 'What could we do better?' },
                    { id: 'rigazi-opt-4', label: 'Not great', iconName: 'frown', sortOrder: 3, sentiment: 'NEGATIVE', action: 'FOLLOW_UP_TEXT', followUpPrompt: 'Sorry to hear that. What went wrong?' },
                  ],
                },
              },
            ],
          },
        },
      });
      console.log('✅ Feedback form created');
    }

    console.log('\n🎉 Rigazi Bites seeding complete!');
  } finally {
    await prisma.$disconnect();
    await centralPrisma.$disconnect();
  }
}

main().catch(console.error);
