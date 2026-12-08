/**
 * One-time migration: copy tenant rows from central Postgres into the
 * Firestore `tenants/{id}` doc. Idempotent — safe to re-run.
 *
 * Usage (from foodBase/server):
 *   GOOGLE_APPLICATION_CREDENTIALS=path/to/sa.json \
 *   CENTRAL_DATABASE_URL=postgres://... \
 *     yarn tsx scripts/migrate-super-admin-tenants-to-firestore.ts
 */

import 'dotenv/config';
import { Timestamp } from 'firebase-admin/firestore';
import centralPrisma from '../src/lib/central-prisma.js';
import { appDb } from '../src/lib/firestore.js';

async function main() {
  const tenants = await centralPrisma.tenant.findMany({
    orderBy: { createdAt: 'asc' },
  });

  console.log(`Found ${tenants.length} tenants in Postgres.`);

  let written = 0;
  for (const t of tenants) {
    const data: Record<string, unknown> = {
      id: t.id,
      slug: t.slug,
      name: t.name,
      status: t.status,
      ownerEmail: t.ownerEmail,
      maxUsers: t.maxUsers,
      maxProducts: t.maxProducts,
      schemaVersion: t.schemaVersion,
      trialEndsAt: t.trialEndsAt ? Timestamp.fromDate(t.trialEndsAt) : null,
      suspendedAt: t.suspendedAt ? Timestamp.fromDate(t.suspendedAt) : null,
      suspendedReason: t.suspendedReason ?? null,
      archivedAt: t.archivedAt ? Timestamp.fromDate(t.archivedAt) : null,
      lastActivityAt: t.lastActivityAt
        ? Timestamp.fromDate(t.lastActivityAt)
        : null,
      metadata: t.metadata ?? null,
      createdAt: Timestamp.fromDate(t.createdAt),
      updatedAt: Timestamp.fromDate(t.updatedAt),
    };

    // Profile fields not on the Postgres Tenant model — leave undefined so
    // merge:true doesn't clobber any value the admin portal may have set
    // since this script last ran.

    await appDb().collection('tenants').doc(t.id).set(data, { merge: true });
    written += 1;
    console.log(`  ${t.id}  ${t.slug}  (${t.name})`);
  }

  console.log(`\nMigrated ${written}/${tenants.length} tenants.`);
  await centralPrisma.$disconnect();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
