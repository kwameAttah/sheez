#!/usr/bin/env tsx
/**
 * Seed script for the Somerton Valley Restaurant tenant.
 *
 * Connects to the already-provisioned tenant schema and populates it with
 * the full demo dataset: categories, products, staff, customers, delivery zones,
 * POS sessions, sales, delivery orders, finance data, and more.
 *
 * Usage:
 *   server/node_modules/.bin/tsx server/scripts/seed-somerton-valley.ts
 */

import path from 'path';
import dotenv from 'dotenv';

// Load env files (server/.env first for ENCRYPTION_KEY, then root for fallback)
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import fs from 'fs';
import { PrismaClient } from '@prisma/client';
import bcrypt from 'bcryptjs';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';
import { createClient } from '@supabase/supabase-js';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function daysAgo(n: number, hours = 12, mins = 0): Date {
  const d = new Date();
  d.setDate(d.getDate() - n);
  d.setHours(hours, mins, 0, 0);
  return d;
}

function generateReceiptNumber(date: Date, index: number): string {
  const dateStr = date.toISOString().slice(0, 10).replace(/-/g, '');
  return `RCP-${dateStr}-${String(index).padStart(4, '0')}`;
}

function generateSessionNumber(date: Date, index: number): string {
  const dateStr = date.toISOString().slice(0, 10).replace(/-/g, '');
  return `${dateStr}-${String(index).padStart(3, '0')}`;
}

function generateOrderNumber(date: Date, index: number): string {
  const dateStr = date.toISOString().slice(0, 10).replace(/-/g, '');
  return `DEL-${dateStr}-${String(index).padStart(3, '0')}`;
}

function generateTransactionNumber(date: Date, index: number): string {
  const dateStr = date.toISOString().slice(0, 10).replace(/-/g, '');
  return `TXN-${dateStr}-${String(index).padStart(4, '0')}`;
}

function randomBetween(min: number, max: number): number {
  return Math.floor(Math.random() * (max - min + 1)) + min;
}

function pickRandom<T>(arr: T[]): T {
  return arr[Math.floor(Math.random() * arr.length)];
}

function pickRandomMultiple<T>(arr: T[], count: number): T[] {
  const shuffled = [...arr].sort(() => 0.5 - Math.random());
  return shuffled.slice(0, Math.min(count, arr.length));
}

const delay = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  // 1. Look up tenant in central DB and decrypt its database URL
  const tenant = await centralPrisma.tenant.findUnique({
    where: { slug: 'somerton-valley-restaurant' },
  });

  if (!tenant) {
    console.error('Tenant "somerton-valley-restaurant" not found. Provision it first.');
    process.exit(1);
  }

  const dbUrl = decrypt(tenant.dbUrl);
  const prisma = new PrismaClient({
    log: ['error'],
    datasources: { db: { url: dbUrl } },
  });

  try {
    console.log('🌱 Seeding Somerton Valley Restaurant tenant...\n');

    // ==================== CLEANUP ====================
    // Delete transactional/seed data, but preserve provisioned data
    // (users, storeSettings, permissions, feature flags, customer tiers, credit wallet, tax rates)
    console.log('Cleaning up existing seed data...');

    await prisma.orderStatusHistory.deleteMany();
    await prisma.deliveryOrderItem.deleteMany();
    await prisma.deliveryOrder.deleteMany();
    await prisma.salePayment.deleteMany();
    await prisma.saleItem.deleteMany();
    await prisma.sale.deleteMany();
    await prisma.pOSSession.deleteMany();
    await prisma.stockAdjustment.deleteMany();
    await prisma.kitchenIngredientStock.deleteMany();
    await prisma.wasteLog.deleteMany();
    await prisma.preparation.deleteMany();
    await prisma.recipeIngredient.deleteMany();
    await prisma.recipe.deleteMany();
    await prisma.ingredientPurchase.deleteMany();
    await prisma.ingredient.deleteMany();
    await prisma.kitchen.deleteMany();
    await prisma.productTaxRate.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
    await prisma.customerAddress.deleteMany();
    await prisma.customer.deleteMany();
    await prisma.driverShift.deleteMany();
    await prisma.deliveryZone.deleteMany();
    await prisma.financeTransaction.deleteMany();
    await prisma.financeCategory.deleteMany();
    await prisma.dailyCashRecord.deleteMany();
    await prisma.pettyCash.deleteMany();
    await prisma.financialPeriod.deleteMany();
    await prisma.vendorInvoicePayment.deleteMany();
    await prisma.vendorInvoiceItem.deleteMany();
    await prisma.vendorInvoice.deleteMany();
    await prisma.vendor.deleteMany();
    await prisma.budget.deleteMany();
    await prisma.taxCollected.deleteMany();
    await prisma.taxPeriodSummary.deleteMany();
    await prisma.table.deleteMany();

    console.log('  Existing seed data cleaned\n');

    // ==================== STORE SETTINGS ====================
    await prisma.storeSettings.update({
      where: { id: 'store' },
      data: {
        name: 'Somerton Valley Restaurant and Bar',
        address: 'Somerton Valley, Accra, Ghana',
        phone: '+233 30 254 8000',
        email: 'hello@somertonvalley.com',
        currency: 'GHS',
        currencySymbol: 'GH₵',
        taxRate: 15,
        taxEnabled: true,
        receiptHeader: 'Welcome to Somerton Valley Restaurant and Bar!',
        receiptFooter: 'Thank you for dining with us. Medaase!',
      },
    });
    console.log('✅ Store settings updated');

    // ==================== STAFF ====================
    const hashedPassword = await bcrypt.hash('password123', 10);

    const staffData = [
      { email: 'manager@foodbasedemo.com', name: 'Akosua Boateng', role: 'MANAGER' as const, phone: '+233 24 234 5678' },
      { email: 'cashier@foodbasedemo.com', name: 'Kofi Asante', role: 'CASHIER' as const, phone: '+233 24 345 6789' },
      { email: 'cashier2@foodbasedemo.com', name: 'Adwoa Osei', role: 'CASHIER' as const, phone: '+233 24 456 7890' },
      { email: 'driver@foodbasedemo.com', name: 'Yaw Darko', role: 'DRIVER' as const, phone: '+233 24 567 8901' },
    ];

    const staffUsers: Record<string, any> = {};
    for (const s of staffData) {
      const user = await prisma.user.upsert({
        where: { email: s.email },
        update: {},
        create: {
          email: s.email,
          name: s.name,
          role: s.role,
          password: hashedPassword,
          phone: s.phone,
          isActive: true,
          mustChangePassword: false,
        },
      });
      staffUsers[s.role] = user;
      // For second cashier, store separately
      if (s.email === 'cashier2@foodbasedemo.com') {
        staffUsers['CASHIER2'] = user;
      }
    }

    // Get admin user (created during provisioning)
    const admin = await prisma.user.findFirst({ where: { role: 'ADMIN' } });
    if (!admin) {
      console.error('No admin user found in tenant schema.');
      process.exit(1);
    }
    staffUsers['ADMIN'] = admin;
    console.log('✅ Staff created (4 users + existing admin)');

    const manager = staffUsers['MANAGER'];
    const cashier1 = staffUsers['CASHIER'];
    const cashier2 = staffUsers['CASHIER2'];
    const driver = staffUsers['DRIVER'];

    // ==================== SYNC EMAIL LOOKUPS ====================
    const allUsers = await prisma.user.findMany({
      select: { id: true, email: true, role: true, isActive: true },
    });

    for (const user of allUsers) {
      await centralPrisma.tenantEmailLookup.upsert({
        where: { email_tenantId: { email: user.email, tenantId: tenant.id } },
        update: { userId: user.id, role: user.role, isActive: user.isActive },
        create: {
          email: user.email,
          tenantId: tenant.id,
          userId: user.id,
          role: user.role,
          isActive: user.isActive,
        },
      });
    }
    console.log(`✅ Email lookups synced (${allUsers.length} users)`);

    // ==================== CATEGORIES ====================
    const categoryData = [
      { name: 'Local Mains', description: 'Jollof, Waakye, Fried Rice, and more', color: '#DC2626', sortOrder: 1 },
      { name: 'Continental Mains', description: 'Burgers, Pasta, Sandwiches', color: '#2563EB', sortOrder: 2 },
      { name: 'Soups & Stews', description: 'Light Soup, Groundnut Soup, Palm Nut Soup', color: '#D97706', sortOrder: 3 },
      { name: 'Sides & Swallows', description: 'Banku, Fufu, Kenkey, French Fries', color: '#059669', sortOrder: 4 },
      { name: 'Grills & Proteins', description: 'Tilapia, Chicken, Kebab', color: '#7C3AED', sortOrder: 5 },
      { name: 'Snacks & Appetizers', description: 'Meat Pie, Spring Rolls, Samosa', color: '#EC4899', sortOrder: 6 },
      { name: 'Beverages', description: 'Soft Drinks, Juices, Sobolo', color: '#0891B2', sortOrder: 7 },
      { name: 'Desserts', description: 'Ice Cream, Fruit Salad', color: '#F472B6', sortOrder: 8 },
    ];

    const categories: Record<string, any> = {};
    for (const cat of categoryData) {
      const category = await prisma.category.upsert({
        where: { name: cat.name },
        update: {},
        create: cat,
      });
      categories[cat.name] = category;
    }
    console.log('✅ Categories created (8)');

    // ==================== PRODUCTS (42) ====================
    const productData = [
      // Continental Mains (27 items) - Fried Rice dishes
      { name: 'Assorted Fried Rice with Tilapia', sku: 'CM001', costPrice: 48, sellingPrice: 120, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM001.jpg' },
      { name: 'Assorted Fried Rice with Chicken', sku: 'CM002', costPrice: 36, sellingPrice: 90, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM002.jpg' },
      { name: 'Fried Rice with Chicken & Plantains', sku: 'CM003', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM003.jpg' },
      { name: 'Fried Rice with Full Tilapia', sku: 'CM004', costPrice: 40, sellingPrice: 100, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM004.jpg' },
      { name: 'Fried Rice with Chicken', sku: 'CM005', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM005.jpg' },

      // Jollof Rice dishes
      { name: 'Assorted Jollof Rice with Tilapia', sku: 'CM006', costPrice: 48, sellingPrice: 120, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM006.jpg' },
      { name: 'Assorted Jollof with Chicken', sku: 'CM007', costPrice: 36, sellingPrice: 90, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM007.jpg' },
      { name: 'Gizzard Jollof with Chicken & Plantains', sku: 'CM008', costPrice: 40, sellingPrice: 100, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM008.jpg' },
      { name: 'Jollof Rice with Full Tilapia', sku: 'CM009', costPrice: 40, sellingPrice: 100, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM009.jpg' },
      { name: 'Jollof Rice with Chicken & Plantains', sku: 'CM010', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM010.jpg' },
      { name: 'Vegetables Jollof with Chicken', sku: 'CM011', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM011.jpg' },
      { name: 'Jollof Rice with Chicken', sku: 'CM012', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM012.jpg' },

      // Noodles/Pasta
      { name: 'Singapore Noodles with Plantain & Chicken', sku: 'CM013', costPrice: 40, sellingPrice: 100, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM013.jpg' },
      { name: 'Assorted Spaghetti with Chicken', sku: 'CM014', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM014.jpg' },
      { name: 'Assorted Indomie with Chicken', sku: 'CM015', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM015.jpg' },

      // Plain Rice Combos
      { name: 'Plain Rice with Eggs Stew & Protein', sku: 'CM016', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM016.jpg' },
      { name: 'Plain Rice with Palava Sauce & Protein', sku: 'CM017', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM017.jpg' },
      { name: 'Plain Rice with Tomatoes Stew & Protein', sku: 'CM018', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM018.jpg' },
      { name: 'Plain Rice with Beans Stew & Protein', sku: 'CM019', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM019.jpg' },
      { name: 'Plain Rice with Cabbage Stew & Protein', sku: 'CM020', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM020.jpg' },
      { name: 'Plain Rice with Goat Light Soup & Protein', sku: 'CM021', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM021.jpg' },
      { name: 'Beetroot Rice with Eggs Stew', sku: 'CM022', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM022.jpg' },
      { name: 'Brace Rice with Protein', sku: 'CM023', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM023.jpg' },

      // Salads & Sides
      { name: 'Chicken Salad', sku: 'CM024', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM024.jpg' },
      { name: 'Potatoes Salad', sku: 'CM025', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM025.jpg' },
      { name: 'Green Salad', sku: 'CM026', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM026.jpg' },
      { name: 'French Fries', sku: 'CM027', costPrice: 56, sellingPrice: 140, quantity: 50, categoryId: categories['Continental Mains'].id, image: '/images/products/CM027.jpg' },

      // Local Mains (15 items) - Yam & Plantain
      { name: 'Beans Stew with Fried Plantains', sku: 'LM001', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM001.jpg' },
      { name: 'Boiled Yam with Eggs Stew', sku: 'LM002', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM002.jpg' },
      { name: 'Boiled Yam with Palava Sauce', sku: 'LM003', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM003.jpg' },
      { name: 'Fried Yam Chips with Tilapia Sauce', sku: 'LM004', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM004.jpg' },
      { name: 'Fried Yam Chips with Chicken', sku: 'LM005', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM005.jpg' },

      // Banku
      { name: 'Banku with Tilapia', sku: 'LM006', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM006.jpg' },
      { name: 'Banku with Okra and Protein', sku: 'LM007', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM007.jpg' },
      { name: 'Banku with Soup, Okra and Protein', sku: 'LM008', costPrice: 24, sellingPrice: 60, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM008.jpg' },

      // Waakye
      { name: 'Waakye Assorted with Chicken', sku: 'LM009', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM009.jpg' },
      { name: 'Waakye Standard', sku: 'LM010', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM010.jpg' },

      // Traditional Swallows
      { name: 'Rice Balls with Groundnut Soup & Protein', sku: 'LM011', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM011.jpg' },
      { name: 'Konkontey with Groundnut Soup & Protein', sku: 'LM012', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM012.jpg' },
      { name: 'Fufu with Goat Light Soup and Protein', sku: 'LM013', costPrice: 32, sellingPrice: 80, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM013.jpg' },
      { name: 'Tuo-zaafi Special with Protein', sku: 'LM014', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM014.jpg' },
      { name: 'Eba with Egushi and Protein', sku: 'LM015', costPrice: 28, sellingPrice: 70, quantity: 50, categoryId: categories['Local Mains'].id, image: '/images/products/LM015.jpg' },
    ];

    // Upload product images to Supabase Storage (if configured)
    const supabaseUrl = process.env.SUPABASE_URL;
    const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
    const MEDIA_BUCKET = 'media';
    const tenantSlug = 'somerton-valley-restaurant';
    let supabase: ReturnType<typeof createClient> | null = null;

    if (supabaseUrl && supabaseKey) {
      supabase = createClient(supabaseUrl, supabaseKey);
      console.log('📸 Supabase Storage configured — will upload product images');
    } else {
      console.log('⚠️  SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY not set — skipping image uploads');
    }

    // Get admin user for media upload attribution
    const adminUser = await prisma.user.findFirst({ where: { role: 'ADMIN' } });

    const products: any[] = [];
    for (const p of productData) {
      let imageUrl = p.image; // fallback to local path

      if (supabase && adminUser) {
        const localImagePath = path.resolve(__dirname, '..', '..', 'client', 'public', p.image);
        if (fs.existsSync(localImagePath)) {
          const fileBuffer = fs.readFileSync(localImagePath);
          const storagePath = `${tenantSlug}/products/${p.sku}.jpg`;

          // Upload to Supabase Storage (upsert)
          const { error: uploadError } = await supabase.storage
            .from(MEDIA_BUCKET)
            .upload(storagePath, fileBuffer, {
              contentType: 'image/jpeg',
              upsert: true,
            });

          if (!uploadError) {
            const { data: urlData } = supabase.storage
              .from(MEDIA_BUCKET)
              .getPublicUrl(storagePath);
            imageUrl = urlData.publicUrl;

            // Create Media record
            await prisma.media.upsert({
              where: { id: `media-${p.sku}` },
              update: { url: imageUrl },
              create: {
                id: `media-${p.sku}`,
                filename: storagePath,
                originalName: `${p.sku}.jpg`,
                url: imageUrl,
                mimeType: 'image/jpeg',
                size: fileBuffer.length,
                folder: 'products',
                uploadedById: adminUser.id,
              },
            });
          } else {
            console.warn(`  ⚠️  Upload failed for ${p.sku}: ${uploadError.message}`);
          }
        }
      }

      const product = await prisma.product.upsert({
        where: { sku: p.sku },
        update: { image: imageUrl },
        create: { ...p, image: imageUrl },
      });
      products.push(product);
    }
    console.log(`✅ Products created (${products.length})${supabase ? ' with Supabase images' : ''}`);

    // ==================== KITCHEN & INGREDIENTS ====================
    const kitchen = await prisma.kitchen.upsert({
      where: { name: 'Main Kitchen' },
      update: {},
      create: {
        name: 'Main Kitchen',
        address: 'Plot 15, Spintex Road, Accra',
        isActive: true,
      },
    });

    const ingredientData = [
      { name: 'Rice (Jasmine)', unit: 'KG' as const, costPerUnit: 18 },
      { name: 'Tomatoes', unit: 'KG' as const, costPerUnit: 12 },
      { name: 'Onions', unit: 'KG' as const, costPerUnit: 8 },
      { name: 'Chicken (Whole)', unit: 'KG' as const, costPerUnit: 45 },
      { name: 'Tilapia (Fresh)', unit: 'KG' as const, costPerUnit: 65 },
      { name: 'Beef', unit: 'KG' as const, costPerUnit: 80 },
      { name: 'Goat Meat', unit: 'KG' as const, costPerUnit: 90 },
      { name: 'Vegetable Oil', unit: 'L' as const, costPerUnit: 25 },
      { name: 'Palm Oil', unit: 'L' as const, costPerUnit: 30 },
      { name: 'Groundnuts (Peanuts)', unit: 'KG' as const, costPerUnit: 22 },
      { name: 'Corn Dough', unit: 'KG' as const, costPerUnit: 8 },
      { name: 'Cassava Dough', unit: 'KG' as const, costPerUnit: 10 },
      { name: 'Plantain (Ripe)', unit: 'KG' as const, costPerUnit: 15 },
      { name: 'Pepper (Fresh)', unit: 'KG' as const, costPerUnit: 20 },
      { name: 'Garlic', unit: 'KG' as const, costPerUnit: 35 },
      { name: 'Ginger', unit: 'KG' as const, costPerUnit: 28 },
      { name: 'Salt', unit: 'KG' as const, costPerUnit: 3 },
      { name: 'Maggi Cubes', unit: 'PCS' as const, costPerUnit: 0.5 },
      { name: 'Black-eyed Beans', unit: 'KG' as const, costPerUnit: 16 },
      { name: 'Cabbage', unit: 'KG' as const, costPerUnit: 10 },
    ];

    for (const ing of ingredientData) {
      const ingredient = await prisma.ingredient.upsert({
        where: { name: ing.name },
        update: {},
        create: ing,
      });

      await prisma.kitchenIngredientStock.upsert({
        where: {
          kitchenId_ingredientId: {
            kitchenId: kitchen.id,
            ingredientId: ingredient.id,
          },
        },
        update: {},
        create: {
          kitchenId: kitchen.id,
          ingredientId: ingredient.id,
          currentStock: randomBetween(10, 50),
          minStock: 5,
        },
      });
    }
    console.log('✅ Kitchen & 20 ingredients created');

    // ==================== DELIVERY ZONES ====================
    const deliveryZoneData = [
      { name: 'Spintex', description: 'Spintex Road and surrounding areas', areas: ['Spintex Road', 'Baatsonaa', 'Shell Signboard'], deliveryFee: 15, minOrderAmount: 50, estimatedTime: 20, sortOrder: 1 },
      { name: 'Tema', description: 'Tema Community areas', areas: ['Community 1', 'Community 2', 'Community 4', 'Community 25'], deliveryFee: 35, minOrderAmount: 80, estimatedTime: 45, sortOrder: 2 },
      { name: 'Ashaley Botwe', description: 'Ashaley Botwe and nearby areas', areas: ['Ashaley Botwe', 'Lakeside', 'Adjiriganor'], deliveryFee: 25, minOrderAmount: 60, estimatedTime: 35, sortOrder: 3 },
      { name: 'Adenta', description: 'Adenta Municipality', areas: ['Adenta', 'Frafraha', 'Commandos'], deliveryFee: 30, minOrderAmount: 70, estimatedTime: 40, sortOrder: 4 },
      { name: 'Abokobi', description: 'Abokobi and surrounding areas', areas: ['Abokobi', 'Oyarifa', 'Teiman'], deliveryFee: 40, minOrderAmount: 100, estimatedTime: 50, sortOrder: 5 },
      { name: 'Ashoman', description: 'Ashoman Estate and nearby', areas: ['Ashoman Estate', 'Ability'], deliveryFee: 35, minOrderAmount: 80, estimatedTime: 45, sortOrder: 6 },
      { name: 'Pantang', description: 'Pantang and nearby areas', areas: ['Pantang', 'Kwabenya'], deliveryFee: 30, minOrderAmount: 70, estimatedTime: 40, sortOrder: 7 },
    ];

    const deliveryZones: any[] = [];
    for (const zone of deliveryZoneData) {
      const deliveryZone = await prisma.deliveryZone.upsert({
        where: { name: zone.name },
        update: {},
        create: zone,
      });
      deliveryZones.push(deliveryZone);
    }
    console.log('✅ Delivery zones created (7)');

    // ==================== CUSTOMERS ====================
    const customerData = [
      { name: 'Nana Ama Owusu', phone: '+233201234567', email: 'nana.owusu@email.com', zone: deliveryZones[0] },
      { name: 'Kwesi Appiah', phone: '+233202345678', email: 'kwesi.appiah@email.com', zone: deliveryZones[0] },
      { name: 'Akua Serwaa', phone: '+233203456789', email: 'akua.serwaa@email.com', zone: deliveryZones[1] },
      { name: 'Kofi Frimpong', phone: '+233204567890', email: 'kofi.frimpong@email.com', zone: deliveryZones[1] },
      { name: 'Abena Nyarko', phone: '+233205678901', email: 'abena.nyarko@email.com', zone: deliveryZones[2] },
      { name: 'Yaw Asare', phone: '+233206789012', email: null, zone: deliveryZones[2] },
      { name: 'Esi Mensah', phone: '+233207890123', email: 'esi.mensah@email.com', zone: deliveryZones[3] },
      { name: 'Kwabena Ofori', phone: '+233208901234', email: null, zone: deliveryZones[3] },
      { name: 'Adwoa Poku', phone: '+233209012345', email: 'adwoa.poku@email.com', zone: deliveryZones[4] },
      { name: 'Kojo Ansah', phone: '+233200123456', email: null, zone: deliveryZones[4] },
      { name: 'Afua Gyamfi', phone: '+233241234567', email: 'afua.gyamfi@email.com', zone: deliveryZones[5] },
      { name: 'Kwame Boateng', phone: '+233242345678', email: 'kwame.boateng@email.com', zone: deliveryZones[5] },
      { name: 'Akosua Dufie', phone: '+233243456789', email: null, zone: deliveryZones[6] },
      { name: 'Yaa Asantewaa', phone: '+233244567890', email: 'yaa.asantewaa@email.com', zone: deliveryZones[6] },
      { name: 'Papa Kwesi', phone: '+233245678901', email: null, zone: deliveryZones[0] },
    ];

    const customers: any[] = [];
    for (const c of customerData) {
      const customer = await prisma.customer.upsert({
        where: { phone: c.phone },
        update: {},
        create: {
          name: c.name,
          phone: c.phone,
          email: c.email,
          defaultAddress: `House ${randomBetween(1, 100)}, ${c.zone.name}`,
          landmark: pickRandom(['Near the church', 'Opposite the market', 'Behind the school', 'Next to the petrol station', 'By the junction']),
          totalOrders: randomBetween(1, 10),
          totalSpent: randomBetween(200, 2000),
        },
      });

      await prisma.customerAddress.create({
        data: {
          customerId: customer.id,
          label: 'Home',
          address: `House ${randomBetween(1, 100)}, ${c.zone.name}`,
          landmark: pickRandom(['Near the church', 'Opposite the market', 'Behind the school', 'Next to the petrol station']),
          deliveryZoneId: c.zone.id,
          isDefault: true,
        },
      });

      customers.push(customer);
    }
    console.log('✅ Customers created (15 with addresses)');

    // ==================== POS SESSIONS & SALES ====================
    console.log('Creating POS sessions and sales...');
    await delay(1000);

    const sessions: any[] = [];
    const allSales: any[] = [];
    let globalReceiptCounter = 1;
    let globalTxnCounter = 1;

    // Use relative dates (last 7 days) so the demo always looks fresh
    const sessionDates = [
      daysAgo(6, 0, 0),
      daysAgo(5, 0, 0),
      daysAgo(4, 0, 0),
      daysAgo(3, 0, 0),
      daysAgo(2, 0, 0),
      daysAgo(1, 0, 0),
      daysAgo(0, 0, 0),
    ];
    // Zero out time portion to get clean dates
    for (const d of sessionDates) {
      d.setHours(0, 0, 0, 0);
    }

    // Popular products for sales (higher weight)
    const popularProducts = products.filter(p =>
      ['CM001', 'CM002', 'CM006', 'CM007', 'CM012', 'LM001', 'LM006', 'LM009', 'LM013'].includes(p.sku)
    );
    const allProductsForSale = [...popularProducts, ...popularProducts, ...products];

    type PM = 'CASH' | 'MOBILE_MONEY' | 'CARD';
    type OT = 'DINE_IN' | 'TAKE_AWAY' | 'DELIVERY';

    for (let dayIndex = 0; dayIndex < sessionDates.length; dayIndex++) {
      const sessionDate = sessionDates[dayIndex];
      const isToday = dayIndex === sessionDates.length - 1;
      const cashier = dayIndex % 2 === 0 ? cashier1 : cashier2;

      const session = await prisma.pOSSession.create({
        data: {
          sessionNumber: generateSessionNumber(sessionDate, dayIndex + 1),
          status: isToday ? 'OPEN' : 'CLOSED',
          openedAt: new Date(sessionDate.getTime() + 8 * 60 * 60 * 1000),
          openingCash: 500,
          openedById: cashier.id,
          closedAt: isToday ? null : new Date(sessionDate.getTime() + 20 * 60 * 60 * 1000),
          closingCash: isToday ? null : randomBetween(2800, 3500),
          expectedCash: isToday ? null : randomBetween(2900, 3400),
          cashDifference: isToday ? null : randomBetween(-50, 50),
          closedById: isToday ? null : manager.id,
          closingNotes: isToday ? null : 'Session closed successfully',
          totalSales: 0,
          totalTransactions: 0,
        },
      });
      sessions.push(session);

      const numSales = isToday ? randomBetween(8, 12) : randomBetween(14, 20);
      let sessionTotal = 0;

      for (let saleIndex = 0; saleIndex < numSales; saleIndex++) {
        const isVoided = !isToday && saleIndex === numSales - 1 && dayIndex % 3 === 0;
        const numItems = randomBetween(1, 4);
        const saleProducts = pickRandomMultiple(allProductsForSale, numItems);

        let subtotal = 0;
        const saleItems: any[] = [];

        for (const prod of saleProducts) {
          const qty = randomBetween(1, 3);
          const unitPrice = Number(prod.sellingPrice);
          const itemTotal = qty * unitPrice;
          subtotal += itemTotal;

          saleItems.push({
            productId: prod.id,
            productName: prod.name,
            productSku: prod.sku,
            quantity: qty,
            unitPrice,
            total: itemTotal,
          });
        }

        const discount = subtotal > 200 ? randomBetween(0, 20) : 0;
        const taxableAmount = subtotal - discount;
        const tax = Math.round(taxableAmount * 0.15 * 100) / 100;
        const total = taxableAmount + tax;

        const paymentRand = Math.random();
        let paymentMethod: PM;
        if (paymentRand < 0.45) paymentMethod = 'CASH';
        else if (paymentRand < 0.80) paymentMethod = 'MOBILE_MONEY';
        else paymentMethod = 'CARD';

        const orderTypeRand = Math.random();
        let orderType: OT;
        if (orderTypeRand < 0.6) orderType = 'DINE_IN';
        else if (orderTypeRand < 0.85) orderType = 'TAKE_AWAY';
        else orderType = 'DELIVERY';

        const saleTime = new Date(sessionDate.getTime() + (8 + saleIndex * 0.7) * 60 * 60 * 1000);

        const sale = await prisma.sale.create({
          data: {
            receiptNumber: generateReceiptNumber(sessionDate, globalReceiptCounter++),
            subtotal,
            discount,
            discountType: discount > 0 ? 'fixed' : null,
            discountValue: discount > 0 ? discount : null,
            tax,
            total,
            paymentMethod,
            paymentStatus: isVoided ? 'REFUNDED' : 'COMPLETED',
            amountPaid: paymentMethod === 'CASH' ? Math.ceil(total / 10) * 10 : total,
            change: paymentMethod === 'CASH' ? Math.ceil(total / 10) * 10 - total : 0,
            isVoided,
            voidReason: isVoided ? pickRandom(['Customer changed mind', 'Duplicate order', 'Wrong items']) : null,
            voidedAt: isVoided ? new Date(saleTime.getTime() + 30 * 60 * 1000) : null,
            sessionId: session.id,
            userId: cashier.id,
            orderType,
            kitchenStatus: 'SERVED',
            kitchenSentAt: saleTime,
            kitchenReadyAt: new Date(saleTime.getTime() + 15 * 60 * 1000),
            isPickedUp: true,
            createdAt: saleTime,
            items: { create: saleItems },
            payments: {
              create: [{
                paymentMethod,
                amount: total,
                amountTendered: paymentMethod === 'CASH' ? Math.ceil(total / 10) * 10 : null,
                change: paymentMethod === 'CASH' ? Math.ceil(total / 10) * 10 - total : 0,
                reference: paymentMethod === 'MOBILE_MONEY' ? `MOMO-${Date.now()}` : paymentMethod === 'CARD' ? `CARD-${Date.now()}` : null,
              }],
            },
          },
        });

        if (!isVoided) {
          sessionTotal += total;
        }
        allSales.push(sale);
      }

      await prisma.pOSSession.update({
        where: { id: session.id },
        data: {
          totalSales: sessionTotal,
          totalTransactions: numSales,
        },
      });
    }
    console.log(`✅ ${sessions.length} POS sessions, ${allSales.length} sales created`);

    // ==================== STOCK ADJUSTMENTS ====================
    const stockAdjustments = [
      { type: 'PURCHASE' as const, sku: 'CM001', qty: 30, reason: 'Weekly restock - Assorted Fried Rice with Tilapia', daysAgo: 6 },
      { type: 'PURCHASE' as const, sku: 'CM006', qty: 40, reason: 'Weekly restock - Assorted Jollof Rice', daysAgo: 6 },
      { type: 'PURCHASE' as const, sku: 'LM001', qty: 25, reason: 'Beans stew ingredients restocked', daysAgo: 5 },
      { type: 'PURCHASE' as const, sku: 'LM006', qty: 20, reason: 'Fresh tilapia from Tema Fish Market', daysAgo: 4 },
      { type: 'PURCHASE' as const, sku: 'CM027', qty: 40, reason: 'French fries restocked', daysAgo: 3 },
      { type: 'DAMAGED' as const, sku: 'CM004', qty: -3, reason: 'Freezer malfunction - fish spoiled', daysAgo: 5 },
      { type: 'DAMAGED' as const, sku: 'LM004', qty: -2, reason: 'Tilapia sauce spoiled', daysAgo: 2 },
      { type: 'ADJUSTMENT' as const, sku: 'CM012', qty: -5, reason: 'Inventory count correction', daysAgo: 4 },
      { type: 'ADJUSTMENT' as const, sku: 'LM009', qty: 5, reason: 'Found extra waakye portions', daysAgo: 3 },
      { type: 'ADJUSTMENT' as const, sku: 'CM002', qty: -2, reason: 'Staff meal deduction', daysAgo: 1 },
    ];

    for (const adj of stockAdjustments) {
      const product = products.find((p: any) => p.sku === adj.sku);
      if (product) {
        const prevQty = product.quantity;
        const newQty = prevQty + adj.qty;

        await prisma.stockAdjustment.create({
          data: {
            type: adj.type,
            quantity: Math.abs(adj.qty),
            previousQty: prevQty,
            newQty: Math.max(0, newQty),
            reason: adj.reason,
            productId: product.id,
            userId: admin.id,
            createdAt: daysAgo(adj.daysAgo),
          },
        });
      }
    }
    console.log('✅ Stock adjustments created (10)');

    // ==================== DELIVERY ORDERS ====================
    console.log('Creating delivery orders...');
    await delay(1000);

    type DS = 'DELIVERED' | 'DISPATCHED' | 'READY' | 'PREPARING' | 'CONFIRMED' | 'PENDING' | 'CANCELLED';

    const deliveryStatuses: { status: DS; count: number }[] = [
      { status: 'DELIVERED', count: 14 },
      { status: 'DISPATCHED', count: 1 },
      { status: 'READY', count: 1 },
      { status: 'PREPARING', count: 1 },
      { status: 'CONFIRMED', count: 1 },
      { status: 'PENDING', count: 1 },
      { status: 'CANCELLED', count: 1 },
    ];

    let deliveryOrderCounter = 1;

    for (const statusGroup of deliveryStatuses) {
      for (let i = 0; i < statusGroup.count; i++) {
        const customer = pickRandom(customers);
        const zone = pickRandom(deliveryZones);
        const numItems = randomBetween(2, 5);
        const orderProducts = pickRandomMultiple(products, numItems);

        let subtotal = 0;
        const orderItems: any[] = [];

        for (const prod of orderProducts) {
          const qty = randomBetween(1, 2);
          const unitPrice = Number(prod.sellingPrice);
          const itemTotal = qty * unitPrice;
          subtotal += itemTotal;

          orderItems.push({
            productId: prod.id,
            productName: prod.name,
            productSku: prod.sku,
            quantity: qty,
            unitPrice,
            total: itemTotal,
          });
        }

        const deliveryFee = Number(zone.deliveryFee);
        const discount = subtotal > 300 ? randomBetween(10, 30) : 0;
        const taxableAmount = subtotal - discount;
        const tax = Math.round(taxableAmount * 0.15 * 100) / 100;
        const total = taxableAmount + tax + deliveryFee;

        const dayOffset = Math.floor(deliveryOrderCounter / 3);
        const orderDate = new Date(sessionDates[Math.min(dayOffset, sessionDates.length - 1)]);
        orderDate.setHours(10 + (deliveryOrderCounter % 10), randomBetween(0, 59), 0);

        const paymentMethod: PM = pickRandom(['CASH', 'MOBILE_MONEY', 'MOBILE_MONEY']);
        const isPaid = statusGroup.status === 'DELIVERED' || (paymentMethod === 'MOBILE_MONEY' && Math.random() > 0.3);

        const order = await prisma.deliveryOrder.create({
          data: {
            orderNumber: generateOrderNumber(orderDate, deliveryOrderCounter++),
            customerId: customer.id,
            deliveryAddress: `House ${randomBetween(1, 100)}, ${zone.name}`,
            landmark: pickRandom(['Near the church', 'Opposite the market', 'Behind the school']),
            deliveryZoneId: zone.id,
            channel: pickRandom(['PHONE', 'PHONE', 'ONLINE'] as const),
            status: statusGroup.status,
            confirmedAt: statusGroup.status === 'PENDING' ? null : new Date(orderDate.getTime() + 5 * 60 * 1000),
            preparingAt: ['PENDING', 'CONFIRMED'].includes(statusGroup.status) ? null : new Date(orderDate.getTime() + 10 * 60 * 1000),
            readyAt: ['PENDING', 'CONFIRMED', 'PREPARING'].includes(statusGroup.status) ? null : new Date(orderDate.getTime() + 25 * 60 * 1000),
            dispatchedAt: ['PENDING', 'CONFIRMED', 'PREPARING', 'READY'].includes(statusGroup.status) ? null : new Date(orderDate.getTime() + 30 * 60 * 1000),
            deliveredAt: statusGroup.status !== 'DELIVERED' ? null : new Date(orderDate.getTime() + 50 * 60 * 1000),
            cancelledAt: statusGroup.status !== 'CANCELLED' ? null : new Date(orderDate.getTime() + 15 * 60 * 1000),
            cancelReason: statusGroup.status === 'CANCELLED' ? 'Customer requested cancellation' : null,
            subtotal,
            deliveryFee,
            discount,
            tax,
            total,
            paymentMethod,
            paymentStatus: isPaid ? 'COMPLETED' : 'PENDING',
            amountPaid: isPaid ? total : 0,
            estimatedDeliveryTime: new Date(orderDate.getTime() + zone.estimatedTime * 60 * 1000),
            driverId: ['DISPATCHED', 'DELIVERED'].includes(statusGroup.status) ? driver.id : null,
            takenById: cashier1.id,
            customerNotes: Math.random() > 0.7 ? 'Please call when arriving' : null,
            createdAt: orderDate,
            items: { create: orderItems },
          },
        });

        // Create status history
        const statusHistory: { status: string; time: Date }[] = [
          { status: 'PENDING', time: orderDate },
        ];
        if (statusGroup.status !== 'PENDING') {
          statusHistory.push({ status: 'CONFIRMED', time: new Date(orderDate.getTime() + 5 * 60 * 1000) });
        }
        if (!['PENDING', 'CONFIRMED', 'CANCELLED'].includes(statusGroup.status)) {
          statusHistory.push({ status: 'PREPARING', time: new Date(orderDate.getTime() + 10 * 60 * 1000) });
        }
        if (!['PENDING', 'CONFIRMED', 'PREPARING', 'CANCELLED'].includes(statusGroup.status)) {
          statusHistory.push({ status: 'READY', time: new Date(orderDate.getTime() + 25 * 60 * 1000) });
        }
        if (['DISPATCHED', 'DELIVERED'].includes(statusGroup.status)) {
          statusHistory.push({ status: 'DISPATCHED', time: new Date(orderDate.getTime() + 30 * 60 * 1000) });
        }
        if (statusGroup.status === 'DELIVERED') {
          statusHistory.push({ status: 'DELIVERED', time: new Date(orderDate.getTime() + 50 * 60 * 1000) });
        }
        if (statusGroup.status === 'CANCELLED') {
          statusHistory.push({ status: 'CANCELLED', time: new Date(orderDate.getTime() + 15 * 60 * 1000) });
        }

        for (const hist of statusHistory) {
          await prisma.orderStatusHistory.create({
            data: {
              orderId: order.id,
              status: hist.status as any,
              changedById: cashier1.id,
              changedAt: hist.time,
            },
          });
        }
      }
    }
    console.log('✅ Delivery orders created (20)');

    // ==================== FINANCE CATEGORIES ====================
    const financeCategoryData = [
      { name: 'POS Sales', type: 'INCOME' as const, sortOrder: 1 },
      { name: 'Delivery Sales', type: 'INCOME' as const, sortOrder: 2 },
      { name: 'Food Ingredients', type: 'EXPENSE' as const, parentCategory: 'FOOD_PURCHASES' as const, sortOrder: 1 },
      { name: 'Beverages Stock', type: 'EXPENSE' as const, parentCategory: 'BEVERAGE_PURCHASES' as const, sortOrder: 2 },
      { name: 'Packaging Materials', type: 'EXPENSE' as const, parentCategory: 'PACKAGING' as const, sortOrder: 3 },
      { name: 'Utilities', type: 'EXPENSE' as const, parentCategory: 'UTILITIES_ELECTRIC' as const, sortOrder: 4 },
      { name: 'Fuel & Transport', type: 'EXPENSE' as const, parentCategory: 'DELIVERY_COSTS' as const, sortOrder: 5 },
      { name: 'Equipment Repair', type: 'EXPENSE' as const, parentCategory: 'EQUIPMENT_MAINTENANCE' as const, sortOrder: 6 },
    ];

    const financeCategories: Record<string, any> = {};
    for (const fc of financeCategoryData) {
      const financeCategory = await prisma.financeCategory.upsert({
        where: { name: fc.name },
        update: {},
        create: fc,
      });
      financeCategories[fc.name] = financeCategory;
    }
    console.log('✅ Finance categories created (8)');

    // ==================== VENDORS ====================
    const vendorData = [
      { name: 'Makola Market Suppliers', contactPerson: 'Maame Dufie', phone: '+233 24 111 2222', address: 'Makola Market, Accra', paymentTermDays: 7 },
      { name: 'CBC Distributors', contactPerson: 'Frank Asare', phone: '+233 24 333 4444', email: 'sales@cbcdist.gh', address: 'Industrial Area, Accra', paymentTermDays: 14 },
      { name: 'Packaging Ghana Ltd', contactPerson: 'Sarah Agyeman', phone: '+233 24 555 6666', email: 'orders@packaginggh.com', address: 'Tema Industrial Area', paymentTermDays: 30 },
      { name: 'Tema Fish Market', contactPerson: 'Captain Mensah', phone: '+233 24 777 8888', address: 'Tema Fishing Harbour', paymentTermDays: 0 },
      { name: 'Meat Suppliers Ltd', contactPerson: 'Alhaji Baba', phone: '+233 24 999 0000', address: 'Ashaiman Market', paymentTermDays: 7 },
    ];

    for (const v of vendorData) {
      await prisma.vendor.upsert({
        where: { name: v.name },
        update: {},
        create: v,
      });
    }
    console.log('✅ Vendors created (5)');

    // ==================== EXPENSES ====================
    const expenseData = [
      { category: 'Food Ingredients', amount: 850, desc: 'Weekly vegetables and spices from Makola', vendor: 'Makola Market Suppliers', daysAgo: 6 },
      { category: 'Food Ingredients', amount: 1200, desc: 'Rice and cooking oil purchase', vendor: 'Makola Market Suppliers', daysAgo: 6 },
      { category: 'Beverages Stock', amount: 680, desc: 'Soft drinks restock from CBC', vendor: 'CBC Distributors', daysAgo: 6 },
      { category: 'Packaging Materials', amount: 320, desc: 'Takeaway containers and bags', vendor: 'Packaging Ghana Ltd', daysAgo: 5 },
      { category: 'Food Ingredients', amount: 950, desc: 'Fresh tilapia batch', vendor: 'Tema Fish Market', daysAgo: 4 },
      { category: 'Food Ingredients', amount: 1100, desc: 'Goat meat and chicken', vendor: 'Meat Suppliers Ltd', daysAgo: 4 },
      { category: 'Utilities', amount: 450, desc: 'ECG electricity bill payment', vendor: null, daysAgo: 3 },
      { category: 'Fuel & Transport', amount: 280, desc: 'Delivery motorbike fuel', vendor: null, daysAgo: 3 },
      { category: 'Fuel & Transport', amount: 150, desc: 'Generator fuel', vendor: null, daysAgo: 2 },
      { category: 'Equipment Repair', amount: 380, desc: 'Freezer repair - compressor issue', vendor: null, daysAgo: 2 },
      { category: 'Beverages Stock', amount: 520, desc: 'Malt and juice restock', vendor: 'CBC Distributors', daysAgo: 1 },
      { category: 'Food Ingredients', amount: 680, desc: 'Plantain and groundnuts', vendor: 'Makola Market Suppliers', daysAgo: 1 },
      { category: 'Packaging Materials', amount: 180, desc: 'Paper bags and napkins', vendor: 'Packaging Ghana Ltd', daysAgo: 1 },
      { category: 'Utilities', amount: 120, desc: 'Ghana Water bill', vendor: null, daysAgo: 0 },
      { category: 'Fuel & Transport', amount: 200, desc: 'Weekly delivery fuel', vendor: null, daysAgo: 0 },
    ];

    for (const exp of expenseData) {
      const expDate = daysAgo(exp.daysAgo, 10, 0);
      await prisma.financeTransaction.create({
        data: {
          transactionNumber: generateTransactionNumber(expDate, globalTxnCounter++),
          type: 'EXPENSE',
          categoryId: financeCategories[exp.category].id,
          amount: exp.amount,
          description: exp.desc,
          vendor: exp.vendor,
          paymentMethod: exp.vendor ? 'MOBILE_MONEY' : 'CASH',
          isPaid: true,
          paidAt: expDate,
          transactionDate: expDate,
          userId: manager.id,
        },
      });
    }
    console.log('✅ Expense transactions created (15)');

    // ==================== DAILY CASH RECORDS ====================
    const dailyRecords = [
      { daysAgo: 6, opening: 500, posSales: 2850, deliverySales: 680, expenses: 2730, status: 'BALANCED' as const },
      { daysAgo: 5, opening: 2100, posSales: 3120, deliverySales: 520, expenses: 320, status: 'BALANCED' as const },
      { daysAgo: 4, opening: 3200, posSales: 3450, deliverySales: 890, expenses: 2050, status: 'VARIANCE' as const },
      { daysAgo: 3, opening: 2980, posSales: 2980, deliverySales: 450, expenses: 730, status: 'BALANCED' as const },
      { daysAgo: 2, opening: 3500, posSales: 3680, deliverySales: 720, expenses: 530, status: 'BALANCED' as const },
      { daysAgo: 1, opening: 4200, posSales: 3250, deliverySales: 580, expenses: 1380, status: 'VARIANCE' as const },
      { daysAgo: 0, opening: 3850, posSales: 1850, deliverySales: 320, expenses: 320, status: 'PENDING' as const },
    ];

    for (const record of dailyRecords) {
      const recordDate = daysAgo(record.daysAgo, 0, 0);
      recordDate.setHours(0, 0, 0, 0);

      const totalIncome = record.posSales + record.deliverySales;
      const expectedCash = record.opening + totalIncome - record.expenses;
      const variance = record.status === 'VARIANCE' ? randomBetween(-80, -20) : 0;
      const actualCash = record.status === 'PENDING' ? null : expectedCash + variance;

      await prisma.dailyCashRecord.upsert({
        where: { recordDate },
        update: {},
        create: {
          recordDate,
          openingCash: record.opening,
          posSales: record.posSales,
          deliverySales: record.deliverySales,
          otherIncome: 0,
          totalIncome,
          totalExpenses: record.expenses,
          expectedCash,
          actualCash,
          variance: actualCash !== null ? actualCash - expectedCash : null,
          status: record.status,
          notes: record.status === 'VARIANCE' ? 'Minor discrepancy noted, investigating' : null,
          reconciledById: record.status !== 'PENDING' ? manager.id : null,
          reconciledAt: record.status !== 'PENDING' ? daysAgo(record.daysAgo, 20, 30) : null,
        },
      });
    }
    console.log('✅ Daily cash records created (7)');

    // ==================== FEEDBACK FORM ====================
    // Clean up existing feedback data for idempotency
    await prisma.feedbackResponse.deleteMany();
    await prisma.feedbackSubmission.deleteMany();
    await prisma.feedbackOption.deleteMany();
    await prisma.feedbackQuestion.deleteMany();

    const feedbackForm = await prisma.feedbackForm.upsert({
      where: { id: 'sv-feedback-form' },
      update: {},
      create: {
        id: 'sv-feedback-form',
        title: 'How was your meal?',
        description: 'Quick feedback about your dining experience',
        status: 'ACTIVE',
      },
    });

    const q1 = await prisma.feedbackQuestion.create({
      data: {
        id: 'sv-fbq-food',
        formId: feedbackForm.id,
        text: 'How was your food?',
        type: 'ICON_CARDS',
        sortOrder: 0,
        isRequired: true,
      },
    });

    const q2 = await prisma.feedbackQuestion.create({
      data: {
        id: 'sv-fbq-service',
        formId: feedbackForm.id,
        text: 'How was the service?',
        type: 'ICON_CARDS',
        sortOrder: 1,
        isRequired: true,
      },
    });

    await prisma.feedbackOption.createMany({
      data: [
        { id: 'sv-fbo-food-amazing', questionId: q1.id, label: 'Amazing', iconName: 'heart', sortOrder: 0, sentiment: 'POSITIVE', action: 'NEXT_QUESTION', nextQuestionId: q2.id },
        { id: 'sv-fbo-food-good', questionId: q1.id, label: 'Good', iconName: 'smile', sortOrder: 1, sentiment: 'POSITIVE', action: 'NEXT_QUESTION', nextQuestionId: q2.id },
        { id: 'sv-fbo-food-okay', questionId: q1.id, label: 'Okay', iconName: 'meh', sortOrder: 2, sentiment: 'NEUTRAL', action: 'NEXT_QUESTION', nextQuestionId: q2.id },
        { id: 'sv-fbo-food-bad', questionId: q1.id, label: 'Bad', iconName: 'frown', sortOrder: 3, sentiment: 'NEGATIVE', action: 'FOLLOW_UP_TEXT', followUpPrompt: 'Sorry to hear that! What went wrong?' },
      ],
    });

    await prisma.feedbackOption.createMany({
      data: [
        { id: 'sv-fbo-svc-excellent', questionId: q2.id, label: 'Excellent', iconName: 'star', sortOrder: 0, sentiment: 'POSITIVE', action: 'THANK_YOU' },
        { id: 'sv-fbo-svc-good', questionId: q2.id, label: 'Good', iconName: 'thumbs-up', sortOrder: 1, sentiment: 'POSITIVE', action: 'THANK_YOU' },
        { id: 'sv-fbo-svc-average', questionId: q2.id, label: 'Average', iconName: 'minus', sortOrder: 2, sentiment: 'NEUTRAL', action: 'THANK_YOU' },
        { id: 'sv-fbo-svc-poor', questionId: q2.id, label: 'Poor', iconName: 'thumbs-down', sortOrder: 3, sentiment: 'NEGATIVE', action: 'FOLLOW_UP_TEXT', followUpPrompt: "We'd love to improve. What happened?" },
      ],
    });
    console.log('✅ Feedback form created (2 questions, 8 options)');

    // ==================== DONE ====================
    console.log('\n🎉 Somerton Valley Restaurant seed completed!\n');
    console.log('Summary:');
    console.log('  - Store: Somerton Valley Restaurant and Bar (GHS currency)');
    console.log('  - 5 users (admin, manager, 2 cashiers, 1 driver)');
    console.log(`  - 8 categories, ${products.length} products`);
    console.log('  - 20 ingredients with kitchen stock');
    console.log('  - 7 delivery zones, 15 customers');
    console.log(`  - ${sessions.length} POS sessions, ${allSales.length} sales`);
    console.log('  - 10 stock adjustments');
    console.log('  - 20 delivery orders');
    console.log('  - 8 finance categories, 5 vendors, 15 expenses');
    console.log('  - 7 daily cash records');
    console.log('  - 1 feedback form (2 questions)');
    console.log('\nLogin credentials (all use password: password123):');
    console.log('  Admin:    admin@foodbasedemo.com');
    console.log('  Manager:  manager@foodbasedemo.com');
    console.log('  Cashier:  cashier@foodbasedemo.com');
    console.log('  Cashier2: cashier2@foodbasedemo.com');
    console.log('  Driver:   driver@foodbasedemo.com');
    console.log('');
  } finally {
    await prisma.$disconnect();
    await centralPrisma.$disconnect();
  }
}

main().catch((err) => {
  console.error('❌ Seed failed:', err);
  process.exit(1);
});
