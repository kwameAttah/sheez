#!/usr/bin/env tsx
/**
 * Turn the `system_update_channel` feature ON for tenants, so their users are
 * offered the latest published app release via the in-app "Update now" prompt
 * (optional, dismissible — unless the release itself is marked mandatory).
 *
 * Writes a per-tenant override (tenant_features) via featureService, which also
 * audit-logs the change. Idempotent. The platform_features catalog entry must
 * exist first (run scripts/ensure-system-update-feature.ts).
 *
 * Usage:
 *   cd server && npx tsx scripts/enable-update-channel.ts --tenant=<id>  # one
 *   cd server && npx tsx scripts/enable-update-channel.ts --all          # all
 *   add --dry-run to preview without writing.
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS → sheez SA JSON).
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { featureService } from '../src/services/super-admin/feature.service.js';

const KEY = 'system_update_channel';

async function featureId(): Promise<string> {
  const snap = await appDb()
    .collection('platform_features')
    .where('key', '==', KEY)
    .limit(1)
    .get();
  if (snap.empty) {
    throw new Error(
      `Platform feature "${KEY}" not found — run scripts/ensure-system-update-feature.ts first.`,
    );
  }
  return snap.docs[0].id;
}

async function main() {
  const dryRun = process.argv.includes('--dry-run');
  const all = process.argv.includes('--all');
  const tenantArg = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];

  if (!all && !tenantArg) {
    console.error('Specify --all or --tenant=<id>');
    process.exit(1);
  }

  const fid = await featureId();
  console.log(`Feature "${KEY}" id: ${fid}`);

  let tenantIds: string[];
  if (tenantArg) {
    tenantIds = [tenantArg];
  } else {
    const snap = await appDb().collection('tenants').get();
    tenantIds = snap.docs.map((d) => d.id);
  }
  console.log(
    `Enabling "${KEY}" for ${tenantIds.length} tenant(s)${dryRun ? ' (DRY RUN)' : ''}:`,
  );

  for (const tid of tenantIds) {
    console.log(`  • ${tid}`);
    if (!dryRun) await featureService.toggleTenantFeature(tid, fid, true, 'system');
  }
  console.log(dryRun ? 'DRY RUN — no writes.' : '✓ Done.');
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed to enable update channel:', err);
  process.exit(1);
});
