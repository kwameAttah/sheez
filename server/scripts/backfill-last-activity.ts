#!/usr/bin/env tsx
/**
 * One-time script: backfill lastActivityAt for existing tenants.
 *
 * For each tenant with lastActivityAt = NULL, queries the tenant's DB
 * for the most recent Sale, DeliveryOrder, or SmsMessage createdAt,
 * then updates centralPrisma.tenant.lastActivityAt.
 *
 * Usage:
 *   node server/node_modules/.bin/tsx server/scripts/backfill-last-activity.ts
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { PrismaClient } from '@prisma/client';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';

async function main() {
  const tenants = await centralPrisma.tenant.findMany({
    where: { lastActivityAt: null },
    select: { id: true, slug: true, dbUrl: true, createdAt: true },
  });

  console.log(`Found ${tenants.length} tenant(s) with lastActivityAt = NULL`);

  for (const tenant of tenants) {
    let dbUrl: string;
    try {
      dbUrl = decrypt(tenant.dbUrl);
    } catch {
      console.warn(`  [${tenant.slug}] Could not decrypt dbUrl — skipping`);
      continue;
    }

    const tenantPrisma = new PrismaClient({ datasources: { db: { url: dbUrl } } });

    try {
      const dates: Date[] = [];

      // Query most recent dates from activity tables (catch individually for missing tables)
      const queries = [
        tenantPrisma.$queryRaw<[{ max: Date | null }]>`SELECT MAX("createdAt") as max FROM "Sale"`,
        tenantPrisma.$queryRaw<[{ max: Date | null }]>`SELECT MAX("createdAt") as max FROM "DeliveryOrder"`,
        tenantPrisma.$queryRaw<[{ max: Date | null }]>`SELECT MAX("createdAt") as max FROM "SmsMessage"`,
      ];

      const results = await Promise.allSettled(queries);
      for (const r of results) {
        if (r.status === 'fulfilled' && r.value[0]?.max) {
          dates.push(new Date(r.value[0].max));
        }
      }

      // Pick the most recent date, fall back to tenant.createdAt
      const lastActivity = dates.length > 0
        ? new Date(Math.max(...dates.map(d => d.getTime())))
        : tenant.createdAt;

      await centralPrisma.tenant.update({
        where: { id: tenant.id },
        data: { lastActivityAt: lastActivity },
      });

      console.log(`  [${tenant.slug}] → ${lastActivity.toISOString()}`);
    } catch (err) {
      console.error(`  [${tenant.slug}] Error:`, err);
    } finally {
      await tenantPrisma.$disconnect();
    }
  }

  await centralPrisma.$disconnect();
  console.log('Done.');
}

main().catch((err) => {
  console.error('Fatal error:', err);
  process.exit(1);
});
