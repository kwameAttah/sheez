#!/usr/bin/env tsx
/**
 * ONE-OFF migration. The pre-order custom SMS message used to live in
 * `poConfig.notifications.sms.template` (a single message for both the pay-later
 * and paid confirmations). Pre-order messages now live in the per-type
 * `sms_templates` editor like every other notification, so this seeds any
 * existing custom message into the PRIVATE_ORDER_PAY_LATER + PRIVATE_ORDER_PAID
 * docs so nobody loses their wording.
 *
 * Idempotent: skips a type that already has a custom template. Requires the
 * sheez Admin SDK credentials (same as publish-app-release.ts).
 *
 *   cd server && npx tsx scripts/migrate-preorder-sms-template.ts [--tenant=<id>] [--dry-run]
 */
import path from 'path';
import dotenv from 'dotenv';
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { privateOrderConfigService } from '../src/services/private-order-config.service.js';
import { smsTemplateService } from '../src/services/sms-template.service.js';

const arg = (n: string) =>
  process.argv.find((a) => a.startsWith(`--${n}=`))?.slice(n.length + 3);
const dryRun = process.argv.includes('--dry-run');
const onlyTenant = arg('tenant');

const TYPES = ['PRIVATE_ORDER_PAY_LATER', 'PRIVATE_ORDER_PAID'] as const;

async function migrateTenant(tenantId: string, slug: string) {
  await tenantStorage.run({ tenantId, tenantSlug: slug }, async () => {
    let template: string | null | undefined;
    try {
      const poConfig = await privateOrderConfigService.get();
      template = poConfig?.notifications?.sms?.template;
    } catch {
      return; // no pre-order config for this tenant
    }
    const msg = (template ?? '').trim();
    if (!msg) return;

    for (const type of TYPES) {
      const existing = await smsTemplateService.getByType(type);
      if (existing) {
        console.log(`  [${tenantId}] ${type}: already customized — skip`);
        continue;
      }
      if (dryRun) {
        console.log(`  [${tenantId}] ${type}: WOULD migrate the pre-order message`);
      } else {
        await smsTemplateService.upsertOrderTemplate(type, msg, 'migration');
        console.log(`  [${tenantId}] ${type}: migrated`);
      }
    }
  });
}

async function main() {
  console.log(dryRun ? 'DRY RUN — no writes\n' : 'LIVE — writing sms_templates\n');
  if (onlyTenant) {
    await migrateTenant(onlyTenant, onlyTenant);
  } else {
    const snap = await appDb().collection('tenants').get();
    console.log(`${snap.size} tenants\n`);
    for (const d of snap.docs) {
      const slug = (d.data() as { slug?: string }).slug || d.id;
      await migrateTenant(d.id, slug);
    }
  }
  console.log('\nDone.');
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
