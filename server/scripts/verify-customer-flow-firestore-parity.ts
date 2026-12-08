/**
 * Parity check: compare Firestore vs Postgres counts for the collections
 * that customer-facing flows touch. A non-zero delta means data is stale
 * in Firestore and must be backfilled before we cut public.routes.ts off
 * Postgres.
 *
 * Usage (from foodBase/server):
 *   GOOGLE_APPLICATION_CREDENTIALS=path/to/sa.json \
 *   CENTRAL_DATABASE_URL=postgres://... \
 *   DATABASE_URL=postgres://... \
 *     yarn tsx scripts/verify-customer-flow-firestore-parity.ts
 *
 * Note: each tenant has its own per-tenant Postgres schema (legacy). The
 * tenant connection URL is decrypted from the central Tenant.dbUrl row.
 * Firestore data lives at /tenants/{tenantId}/<collection>.
 */

import 'dotenv/config';
import { PrismaClient } from '@prisma/client';
import centralPrisma from '../src/lib/central-prisma.js';
import { decrypt } from '../src/lib/encryption.js';
import { appDb } from '../src/lib/firestore.js';

const COLLECTIONS = [
  // collection name              postgres table          notes
  ['products',                    'Product',              'menu items'],
  ['categories',                  'Category',             'product categories'],
  ['customers',                   'Customer',             'guest customers'],
  ['delivery_orders',             'DeliveryOrder',        'all orders'],
  ['gift_packages',               'GiftPackage',          'gift bundle catalog'],
  ['modifier_groups',             'ModifierGroup',        'product modifier groups'],
  ['product_modifier_links',      'ProductModifierGroup', 'product↔modifier assignments'],
] as const;

interface TenantRow {
  id: string;
  slug: string;
  name: string;
  dbUrl: string;
}

async function listTenants(): Promise<TenantRow[]> {
  const rows = await centralPrisma.tenant.findMany({
    select: { id: true, slug: true, name: true, dbUrl: true },
    orderBy: { createdAt: 'asc' },
  });
  return rows
    .filter((r) => r.dbUrl && r.dbUrl !== 'pending')
    .map((r) => ({ id: r.id, slug: r.slug, name: r.name, dbUrl: r.dbUrl }));
}

async function countFirestore(
  tenantId: string,
  collection: string,
): Promise<number | null> {
  try {
    const snap = await appDb()
      .collection('tenants')
      .doc(tenantId)
      .collection(collection)
      .count()
      .get();
    return snap.data().count;
  } catch (err) {
    console.error(`  [firestore] ${collection} count failed:`, err instanceof Error ? err.message : err);
    return null;
  }
}

async function countPostgres(
  tenantPrisma: PrismaClient,
  table: string,
): Promise<number | null> {
  try {
    const sql = `SELECT COUNT(*)::int AS count FROM "${table}"`;
    const rows = (await tenantPrisma.$queryRawUnsafe(sql)) as Array<{ count: number }>;
    return rows[0]?.count ?? 0;
  } catch (err) {
    // Table may not exist on every tenant schema — treat as N/A.
    return null;
  }
}

async function main() {
  const tenants = await listTenants();
  console.log(`Inspecting ${tenants.length} tenants.\n`);

  for (const t of tenants) {
    console.log(`━━━ ${t.slug}  (${t.name})  ${t.id} ━━━`);
    let tenantPrisma: PrismaClient | null = null;
    try {
      const dbUrl = decrypt(t.dbUrl);
      const sep = dbUrl.includes('?') ? '&' : '?';
      tenantPrisma = new PrismaClient({
        log: ['error'],
        datasources: { db: { url: `${dbUrl}${sep}connection_limit=1` } },
      });
      // Probe connectivity
      await tenantPrisma.$queryRawUnsafe('SELECT 1');
    } catch (err) {
      console.log(
        `  [postgres] cannot connect: ${err instanceof Error ? err.message : err}`,
      );
      tenantPrisma = null;
    }

    const headers = ['collection'.padEnd(28), 'postgres'.padStart(10), 'firestore'.padStart(10), 'delta'.padStart(8)];
    console.log('  ' + headers.join('  '));
    console.log('  ' + headers.map((h) => '-'.repeat(h.length)).join('  '));

    for (const [col, table] of COLLECTIONS) {
      const [pg, fs] = await Promise.all([
        tenantPrisma ? countPostgres(tenantPrisma, table) : Promise.resolve(null),
        countFirestore(t.id, col),
      ]);
      const pgDisp = pg === null ? 'n/a'.padStart(10) : String(pg).padStart(10);
      const fsDisp = fs === null ? 'n/a'.padStart(10) : String(fs).padStart(10);
      const deltaDisp =
        pg === null || fs === null
          ? '—'.padStart(8)
          : (pg === fs ? '✓' : `${fs - pg}`).padStart(8);
      console.log(`  ${col.padEnd(28)}  ${pgDisp}  ${fsDisp}  ${deltaDisp}`);
    }

    if (tenantPrisma) await tenantPrisma.$disconnect();
    console.log('');
  }

  await centralPrisma.$disconnect();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
