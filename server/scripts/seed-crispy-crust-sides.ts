#!/usr/bin/env tsx
/**
 * One-off: Crispy Crust's "Choose your side" options, from the owner's voice
 * note of 2026-11-13. The shop had no modifier groups before this.
 *
 * Each group is required and pick-one. Idempotent: a group is recognised by
 * its `description` marker, so a re-run creates nothing twice and only
 * re-asserts the product links. Also switches `settings/store.modifiersEnabled`
 * on, without which neither the storefront nor the till offers any option.
 *
 *   cd server && npx tsx scripts/seed-crispy-crust-sides.ts            # dry run
 *   cd server && npx tsx scripts/seed-crispy-crust-sides.ts --commit
 *
 * NOT covered (the note was unclear, awaiting the owner): Palava Sauce and
 * Garden Egg Stew.
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { modifierService } from '../src/services/modifier.service.js';

const TENANT_ID = 'cmm8om8t60009e4lq5gnpwfez';
const TENANT_SLUG = 'crispy-crust';
const COMMIT = process.argv.includes('--commit');

type Option = { name: string; priceAdjustment?: number; isDefault?: boolean };
const GROUPS: Array<{ key: string; options: Option[]; products: string[] }> = [
  {
    key: 'Side: jollof, fried rice or french fries',
    options: [{ name: 'Jollof rice' }, { name: 'Fried rice' }, { name: 'French fries' }],
    products: ['Spicy Fried Chicken', 'Turkey Wings'],
  },
  {
    key: 'Side: jollof or fried rice',
    options: [{ name: 'Jollof rice' }, { name: 'Fried rice' }],
    products: ['Goat Suya', 'Pork', 'Oven Grilled Chicken 130'],
  },
  {
    key: 'Side: plain rice or banku',
    options: [{ name: 'Plain rice' }, { name: 'Banku' }],
    products: ['Pork Feet Stew'],
  },
  {
    // The dish IS banku & tilapia, so banku is the default and costs nothing;
    // rice instead is GHS 30 more (130 -> 160, the owner's own figure).
    key: 'Side for tilapia: banku, or rice for GHS 30 more',
    options: [
      { name: 'Banku', isDefault: true },
      { name: 'Jollof rice', priceAdjustment: 30 },
      { name: 'Fried rice', priceAdjustment: 30 },
    ],
    products: ['Banku & Tilapia'],
  },
  {
    key: 'Side for fish: rice, yam or fries',
    options: [
      { name: 'Jollof rice' },
      { name: 'Fried rice' },
      { name: 'Fried yam' },
      { name: 'Sweet potato fries' },
      { name: 'French fries' },
    ],
    products: ['Fish Stew/Fried Fish'],
  },
];

async function main() {
  console.log(`Crispy Crust sides${COMMIT ? '' : '  [DRY RUN, no writes]'}`);
  await tenantStorage.run(
    { tenantId: TENANT_ID, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const root = getTenantRoot();
      const tenant = await appDb().collection('tenants').doc(TENANT_ID).get();
      if (!tenant.exists || (tenant.data() as any).slug !== TENANT_SLUG) {
        throw new Error('Tenant id and slug do not match; refusing to write.');
      }
      const prods = await root.collection('products').get();
      const byName = new Map<string, string[]>();
      for (const d of prods.docs) {
        const p = d.data() as any;
        if (p.isActive === false) continue;
        const k = String(p.name).trim().toLowerCase();
        byName.set(k, [...(byName.get(k) ?? []), d.id]);
      }
      const existing = await root.collection('modifier_groups').get();
      const byKey = new Map(existing.docs.map((d) => [(d.data() as any).description, d.id]));

      let sort = 0;
      for (const g of GROUPS) {
        const ids: string[] = [];
        for (const name of g.products) {
          const hit = byName.get(name.toLowerCase()) ?? [];
          // One exact, active product or nothing: never guess between two.
          if (hit.length !== 1) throw new Error(`"${name}" matched ${hit.length} products; refusing.`);
          ids.push(hit[0]);
        }
        const label = g.options
          .map((o) => o.name + (o.priceAdjustment ? ` (+${o.priceAdjustment})` : '') + (o.isDefault ? ' [default]' : ''))
          .join(' / ');
        let groupId = byKey.get(g.key);
        console.log(`\n${groupId ? 'exists ' : 'create '} ${g.key}: ${label}\n   -> ${g.products.join(', ')}`);
        if (!COMMIT) continue;
        if (!groupId) {
          const created = await modifierService.createGroup({
            name: 'Choose your side',
            description: g.key,
            required: true,
            multiSelect: false,
            minSelections: 1,
            maxSelections: 1,
            sortOrder: sort,
          });
          groupId = created.id;
          // One at a time: createGroup's own `modifiers` argument fails
          // (a server timestamp cannot sit inside an array).
          for (const o of g.options) await modifierService.addModifier(groupId, o);
        }
        await modifierService.assignProducts(groupId!, ids);
        sort++;
      }

      const store = root.collection('settings').doc('store');
      const on = ((await store.get()).data() as any)?.modifiersEnabled === true;
      console.log(`\nmodifiersEnabled: ${on ? 'already on' : 'OFF -> will switch ON'}`);
      if (COMMIT && !on) await store.set({ modifiersEnabled: true }, { merge: true });
      console.log(COMMIT ? '\nDone.' : '\nDry run only. Re-run with --commit to write.');
    },
  );
  process.exit(0);
}

main().catch((e) => {
  console.error('FAILED:', e.message);
  process.exit(1);
});
