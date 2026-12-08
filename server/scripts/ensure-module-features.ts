#!/usr/bin/env tsx
/**
 * Seed the module feature flags the System Console toggles per tenant, and
 * flip `gift_packages` + `feedback_system` to isDefault:true so the TEMP
 * force-enable hardcode in feature.service.ts can be removed without changing
 * behaviour.
 *
 * MUST run BEFORE deploying the API build that removes the hardcode:
 *   - While the old API is live this script is inert (the hardcode shadows the
 *     isDefault flip, and the three new keys have no consumer yet).
 *   - If the new API deployed first, gift/feedback would resolve to
 *     isDefault:false for every tenant without an override and both modules
 *     would vanish until this ran.
 *
 * New flags (all isDefault:true — no tenant loses anything at rollout; a
 * System Admin turns them OFF per tenant from the in-app System Console):
 *   - sms_marketing   → hides the SMS marketing module (campaigns/templates/
 *                       wallet UI); transactional order SMS is unaffected
 *   - delivery_module → hides the Delivery admin page; storefront/POS delivery
 *                       order flow keeps working
 *   - finance_module  → entitlement AND-ed with the tenant's own
 *                       financeModuleEnabled store setting
 *
 * Also REPORTS any existing tenant_features override with enabled:false for
 * gift_packages/feedback_system: those were ignored while the hardcode was in
 * place and become live once it is removed — review the list before deploying.
 *
 * Idempotent; supports --dry-run.
 *
 * Usage:
 *   cd server && npx tsx scripts/ensure-module-features.ts [--dry-run]
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS or `gcloud auth
 * application-default login` as owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const DRY_RUN = process.argv.includes('--dry-run');

const NEW_FEATURES = [
  {
    key: 'sms_marketing',
    name: 'SMS Marketing',
    description:
      'When ON, the SMS marketing module (campaigns, templates, wallet UI) is available. When OFF, it is hidden from the tenant. Transactional order/receipt SMS keeps sending either way.',
    group: 'MARKETING',
    isDefault: true,
    sortOrder: 10,
  },
  {
    key: 'delivery_module',
    name: 'Delivery',
    description:
      'When ON, the Delivery admin page is available. When OFF, it is hidden from the tenant; storefront and POS delivery orders keep working server-side.',
    group: 'ORDERING',
    isDefault: true,
    sortOrder: 40,
  },
  {
    key: 'finance_module',
    name: 'Finance / Expenses',
    description:
      'Platform entitlement for the Finance module (expenses, daily cash, budgets, vendors). Effective only when the tenant also enables Finance in its own store settings (financeModuleEnabled).',
    group: 'FINANCE',
    isDefault: true,
    sortOrder: 10,
  },
];

// Previously force-enabled for all tenants by a TEMP hardcode in
// feature.service.ts (removed alongside this script's rollout).
const FLIP_TO_DEFAULT_ON = [
  {
    key: 'gift_packages',
    name: 'Gift Packages',
    description:
      'When ON, the Gift packages module (admin catalog + storefront gift flow) is available. When OFF, it is hidden from the tenant and the admin API returns 403. Storefront visibility additionally needs the publicShowGift toggle.',
    group: 'MARKETING',
    isDefault: true,
    sortOrder: 20,
  },
  {
    key: 'feedback_system',
    name: 'Feedback',
    description:
      'When ON, the Feedback module (forms + responses) is available. When OFF, it is hidden from the tenant and the admin API returns 403. Storefront visibility additionally needs the publicShowFeedback toggle.',
    group: 'MARKETING',
    isDefault: true,
    sortOrder: 30,
  },
];

async function main() {
  console.log(DRY_RUN ? '🔍 DRY RUN — no writes.\n' : '🚀 Applying…\n');
  const col = appDb().collection('platform_features');
  const now = FieldValue.serverTimestamp();
  const keyToId = new Map<string, string>();

  // 1. Seed brand-new feature flags (never clobber an existing doc).
  for (const f of NEW_FEATURES) {
    const existing = await col.where('key', '==', f.key).limit(1).get();
    if (!existing.empty) {
      keyToId.set(f.key, existing.docs[0].id);
      console.log(`✓ "${f.key}" already exists (id: ${existing.docs[0].id}) — untouched.`);
      continue;
    }
    if (DRY_RUN) {
      console.log(`+ would create "${f.key}" (${f.group}, isDefault:true)`);
      continue;
    }
    const ref = col.doc();
    await ref.set({ ...f, description: f.description, createdAt: now, updatedAt: now });
    keyToId.set(f.key, ref.id);
    console.log(`+ created "${f.key}" (id: ${ref.id})`);
  }

  // 2. Flip gift/feedback to isDefault:true (create defensively if missing).
  for (const f of FLIP_TO_DEFAULT_ON) {
    const existing = await col.where('key', '==', f.key).limit(1).get();
    if (existing.empty) {
      if (DRY_RUN) {
        console.log(`+ would create missing "${f.key}" with isDefault:true`);
        continue;
      }
      const ref = col.doc();
      await ref.set({ ...f, createdAt: now, updatedAt: now });
      keyToId.set(f.key, ref.id);
      console.log(`+ created missing "${f.key}" (id: ${ref.id}, isDefault:true)`);
      continue;
    }
    const doc = existing.docs[0];
    keyToId.set(f.key, doc.id);
    const isDefault = (doc.data() as { isDefault?: boolean }).isDefault === true;
    if (isDefault) {
      console.log(`✓ "${f.key}" already isDefault:true — untouched.`);
      continue;
    }
    if (DRY_RUN) {
      console.log(`~ would set "${f.key}" (id: ${doc.id}) isDefault:false → true`);
      continue;
    }
    await doc.ref.set({ isDefault: true, updatedAt: now }, { merge: true });
    console.log(`~ set "${f.key}" (id: ${doc.id}) isDefault → true`);
  }

  // 3. Report enabled:false overrides for gift/feedback — ignored while the
  //    hardcode was live, they take effect once the new API deploys.
  console.log('\nOverrides that become LIVE when the force-enable hardcode is removed:');
  let found = 0;
  for (const key of ['gift_packages', 'feedback_system']) {
    const featureId = keyToId.get(key);
    if (!featureId) continue;
    const overrides = await appDb()
      .collection('tenant_features')
      .where('platformFeatureId', '==', featureId)
      .where('enabled', '==', false)
      .get();
    for (const d of overrides.docs) {
      found++;
      console.log(`  ⚠ tenant ${(d.data() as { tenantId?: string }).tenantId} has ${key} OFF (${d.id})`);
    }
  }
  if (found === 0) console.log('  (none — no tenant loses gifts/feedback at rollout)');

  console.log(`\n${DRY_RUN ? 'DRY RUN complete.' : 'Done.'}`);
  process.exit(0);
}

main().catch((err) => {
  console.error('Failed to ensure module features:', err);
  process.exit(1);
});
