#!/usr/bin/env tsx
/**
 * Verify the in-app update gating end-to-end (read-only): for each tenant prints
 * whether `system_update_channel` resolves ON and whether a client on a sample
 * old version would be offered the published release.
 *
 *   cd server && npx tsx scripts/check-update-channel.ts [--sample=1.0.3]
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { featureService } from '../src/services/super-admin/feature.service.js';
import { appReleaseService, semverGt } from '../src/services/super-admin/app-release.service.js';

async function main() {
  const sample =
    process.argv.find((a) => a.startsWith('--sample='))?.split('=')[1] ?? '1.0.3';
  const release = await appReleaseService.getRelease('web');
  console.log(`web release: latest=${release.latestVersion} mandatory=${release.mandatory}`);
  const snap = await appDb().collection('tenants').get();
  for (const t of snap.docs) {
    const flags = await featureService.resolveFeaturesForTenant(t.id);
    const onChannel = flags['system_update_channel'] === true;
    const updateAvailable = onChannel && semverGt(release.latestVersion, sample);
    console.log(
      `  ${t.id}: channel=${onChannel} updateAvailable(@${sample})=${updateAvailable}`,
    );
  }
  process.exit(0);
}

main().catch((err) => {
  console.error('check failed:', err);
  process.exit(1);
});
