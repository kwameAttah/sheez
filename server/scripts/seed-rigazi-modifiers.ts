#!/usr/bin/env tsx
/**
 * Seed modifiers for the Rigazi Bites tenant.
 * 1. Syncs schema (creates ModifierGroup, Modifier, ProductModifierGroup tables)
 * 2. Seeds 3 modifier groups with 11 options
 * 3. Assigns all groups to all products
 * 4. Enables modifiersEnabled in StoreSettings
 */

import path from 'path';
import { execSync } from 'child_process';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { PrismaClient } from '@prisma/client';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';

const TENANT_SLUG = 'rigazi-bites';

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
    console.log('🌱 Seeding modifiers for Rigazi Bites...\n');

    // --- 1. Schema sync via db push ---
    console.log('📦 Syncing schema (db push)...');
    const projectRoot = path.resolve(__dirname, '..', '..');
    const prismaBin = path.join(projectRoot, 'node_modules', '.bin', 'prisma');
    const schemaPath = path.join(projectRoot, 'server', 'prisma', 'schema.prisma');

    execSync(
      `"${prismaBin}" db push --schema="${schemaPath}" --accept-data-loss --skip-generate`,
      {
        env: { ...process.env, DATABASE_URL: dbUrl },
        cwd: projectRoot,
        stdio: 'pipe',
        timeout: 120_000,
      },
    );
    console.log('✅ Schema synced\n');

    // --- 2. Idempotency check ---
    const existingGroups = await prisma.modifierGroup.count();
    if (existingGroups > 0) {
      console.log(`Already has ${existingGroups} modifier groups. Skipping creation.`);
    } else {
      // --- 3. Create modifier groups with modifiers ---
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

      console.log('✅ Modifier groups created (3 groups, 11 modifiers)');

      // --- 4. Assign groups to all products ---
      const allProducts = await prisma.product.findMany({ select: { id: true } });
      const productIds = allProducts.map((p) => p.id);
      const groupIds = [spiceLevel.id, sauceLevel.id, fillings.id];

      for (const productId of productIds) {
        for (const modifierGroupId of groupIds) {
          await prisma.productModifierGroup.create({
            data: { productId, modifierGroupId },
          });
        }
      }
      console.log(`✅ Assigned 3 groups to ${productIds.length} products`);
    }

    // --- 5. Enable modifiers in StoreSettings ---
    await prisma.storeSettings.update({
      where: { id: 'store' },
      data: { modifiersEnabled: true },
    });
    console.log('✅ modifiersEnabled = true');

    console.log('\n🎉 Rigazi Bites modifier seeding complete!');
  } finally {
    await prisma.$disconnect();
    await centralPrisma.$disconnect();
  }
}

main().catch(console.error);
