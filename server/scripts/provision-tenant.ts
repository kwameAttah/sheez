#!/usr/bin/env tsx
/**
 * CLI script for provisioning a new tenant.
 *
 * Usage:
 *   tsx server/scripts/provision-tenant.ts \
 *     --slug=acme-foods \
 *     --name="Acme Foods" \
 *     --email=owner@acme.com \
 *     --password=securepass \
 *     --plan=FREE
 *
 *   tsx server/scripts/provision-tenant.ts --list-schemas
 */

import path from 'path';
import dotenv from 'dotenv';

// Load .env from server/ first (has ENCRYPTION_KEY), then project root for fallback
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import centralPrisma from '../src/lib/central-prisma.js';
import { tenantProvisioningService } from '../src/services/super-admin/tenant-provisioning.service.js';

// ---------------------------------------------------------------------------
// Argument parsing
// ---------------------------------------------------------------------------

function parseArgs(argv: string[]): Record<string, string> {
  const args: Record<string, string> = {};
  for (const arg of argv.slice(2)) {
    if (arg.startsWith('--')) {
      const eqIdx = arg.indexOf('=');
      if (eqIdx === -1) {
        args[arg.slice(2)] = 'true';
      } else {
        args[arg.slice(2, eqIdx)] = arg.slice(eqIdx + 1);
      }
    }
  }
  return args;
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------

async function listSchemas() {
  const result = await centralPrisma.$queryRaw<{ schema_name: string }[]>`
    SELECT schema_name
    FROM information_schema.schemata
    WHERE schema_name LIKE 'tenant_%'
    ORDER BY schema_name
  `;

  if (result.length === 0) {
    console.log('No tenant schemas found.');
  } else {
    console.log(`Found ${result.length} tenant schema(s):\n`);
    for (const row of result) {
      console.log(`  - ${row.schema_name}`);
    }
  }
}

async function provisionTenant(args: Record<string, string>) {
  const { slug, name, email, password, plan } = args;

  if (!slug || !name || !email || !password) {
    console.error('Missing required arguments.');
    console.error('Usage:');
    console.error(
      '  tsx server/scripts/provision-tenant.ts --slug=acme-foods --name="Acme Foods" --email=owner@acme.com --password=securepass --plan=FREE',
    );
    process.exit(1);
  }

  // Look up plan by tier (default to FREE)
  const planTier = (plan || 'FREE').toUpperCase();
  const planRecord = await centralPrisma.plan.findFirst({
    where: { tier: planTier as any, isActive: true },
  });

  if (!planRecord) {
    console.error(`No active plan found with tier "${planTier}".`);
    console.error('Available plans:');
    const plans = await centralPrisma.plan.findMany({
      where: { isActive: true },
      select: { tier: true, name: true },
    });
    for (const p of plans) {
      console.error(`  - ${p.tier} (${p.name})`);
    }
    process.exit(1);
  }

  console.log('Provisioning tenant...');
  console.log(`  Slug:    ${slug}`);
  console.log(`  Name:    ${name}`);
  console.log(`  Email:   ${email}`);
  console.log(`  Plan:    ${planRecord.name} (${planRecord.tier})`);
  console.log('');

  // Use a fixed super admin ID for CLI provisioning
  let superAdmin = await centralPrisma.superAdmin.findFirst({ orderBy: { createdAt: 'asc' } });
  if (!superAdmin) {
    console.error('No super admin found in central DB. Please create one first.');
    process.exit(1);
  }

  const result = await tenantProvisioningService.provisionTenant(
    {
      slug,
      name,
      ownerEmail: email,
      ownerName: name,
      ownerPassword: password,
      planId: planRecord.id,
    },
    superAdmin.id,
  );

  console.log('Tenant provisioned successfully!\n');
  console.log(`  Tenant ID:    ${result.id}`);
  console.log(`  Status:       ${result.status}`);
  console.log(`  Trial ends:   ${result.trialEndsAt}`);
  console.log(`  Login email:  ${email}`);
  console.log(`  Login URL:    https://${slug}.yourdomain.com`);
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  const args = parseArgs(process.argv);

  try {
    if (args['list-schemas']) {
      await listSchemas();
    } else {
      await provisionTenant(args);
    }
  } catch (err: any) {
    console.error('\nProvisioning failed:');
    console.error(err.message || err);
    process.exit(1);
  } finally {
    await centralPrisma.$disconnect();
  }
}

main();
