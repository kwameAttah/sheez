#!/usr/bin/env tsx
/**
 * Publish (or update) the "latest released app version" for a platform — the
 * doc (`platform_app_releases/{platform}`) that drives the in-app "Update now"
 * prompt. A tenant is only OFFERED it when its `system_update_channel` flag is
 * ON (see scripts/enable-update-channel.ts); this script just sets what "latest"
 * is. Optional & non-blocking unless --mandatory is passed.
 *
 * Usage:
 *   cd server && npx tsx scripts/publish-app-release.ts \
 *     --version=1.0.5 --notes="What's new …" [--platform=web] \
 *     [--mandatory] [--min=1.0.0] [--dry-run]
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS → sheez SA JSON).
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appReleaseService } from '../src/services/super-admin/app-release.service.js';

function arg(name: string): string | undefined {
  const hit = process.argv.find((a) => a.startsWith(`--${name}=`));
  return hit ? hit.slice(name.length + 3) : undefined;
}
const has = (name: string) => process.argv.includes(`--${name}`);

async function main() {
  const platform = arg('platform') ?? 'web';
  const version = arg('version');
  const notes = arg('notes') ?? '';
  const mandatory = has('mandatory');
  const min = arg('min');
  const dryRun = has('dry-run');

  if (!version) {
    console.error('Missing --version=x.y.z');
    process.exit(1);
  }

  const before = await appReleaseService.getRelease(platform);
  console.log(
    `Current ${platform} release: v${before.latestVersion} ` +
      `(mandatory=${before.mandatory}, min=${before.minSupportedVersion})`,
  );
  console.log(`→ Publish v${version} (mandatory=${mandatory}${min ? `, min=${min}` : ''})`);
  if (notes) console.log(`   notes: ${notes.replace(/\n/g, '\n          ')}`);

  if (dryRun) {
    console.log('DRY RUN — no write.');
    process.exit(0);
  }

  const after = await appReleaseService.setRelease(
    platform,
    {
      latestVersion: version,
      releaseNotes: notes,
      mandatory,
      ...(min ? { minSupportedVersion: min } : {}),
    },
    'system',
  );
  console.log(`✓ Published ${platform} v${after.latestVersion}.`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed to publish app release:', err);
  process.exit(1);
});
