#!/usr/bin/env tsx
/**
 * Switch ON Smoovie's weekly daily-menu rota.
 *
 * Smoovie's 35 pre-order dishes are a 5-per-day weekly rota — the day is encoded
 * in the SKU prefix (DLYMON1..5, DLYTUE1..5, ...). But every weekday on the
 * private link had `menuProductIds: null`, and null means "offer the FULL active
 * private menu" (see private-public.routes.ts:283 —
 * `day.menuProductIds ?? productService.listPrivateOnlyIds()`).
 *
 * So all 35 dishes were being offered on all 7 days. Two consequences:
 *   1. Dishes served on two days (Waakye = Tue + Sat, Fufu & Palm Nut Soup =
 *      Wed + Sat, Fufu & Light Soup = Mon + Sun, Konkonte & Groundnut Soup =
 *      Tue + Sun) appeared TWICE on every day's menu — the "duplicates".
 *   2. Customers saw Monday's food on a Sunday.
 *
 * This sets each weekday's `menuProductIds` to that day's own dishes, which
 * fixes both at once WITHOUT deleting anything — the "duplicate" dishes are real
 * rota entries and must be kept.
 *
 * The same list also gates ordering (private-public.routes.ts:477), so a customer
 * can no longer order a dish on a day it isn't served.
 *
 * Idempotent. Re-running recomputes and rewrites the same lists.
 *
 * Usage:
 *   cd server && DRY_RUN=1 npx tsx scripts/configure-smoovie-daily-rota.ts
 *   cd server && npx tsx scripts/configure-smoovie-daily-rota.ts
 *   cd server && RESET=1 npx tsx scripts/configure-smoovie-daily-rota.ts   # back to null (show all)
 *
 * Requires sheez ADC with Firestore write access.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const TENANT_SLUG = 'smoovie';
const LINK_NAME = 'Smoovie Daily Menu'; // the customer-facing link (NOT hirobase-staff-list)
const WEEKDAYS = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'] as const;
const DRY = process.env.DRY_RUN === '1';
const RESET = process.env.RESET === '1';

/** DLYTUE3 -> TUE */
function dayOfSku(sku: string): string {
  return (sku || '').replace(/^DLY/, '').replace(/\d+$/, '').toUpperCase();
}

async function main() {
  const db = appDb();
  const tSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }
  const root = db.collection('tenants').doc(tSnap.docs[0].id);

  const linksSnap = await root.collection('private_links').get();
  const link = linksSnap.docs.find((d) => (d.data() as any).name === LINK_NAME);
  if (!link) {
    console.error(`Private link "${LINK_NAME}" not found. Links present: ` +
      linksSnap.docs.map((d) => `"${(d.data() as any).name}"`).join(', '));
    process.exit(1);
  }

  const prodSnap = await root.collection('products').get();
  const dishes = prodSnap.docs
    .map((d) => ({ id: d.id, ...(d.data() as any) }))
    .filter((p) => p.privateOnly === true && p.isActive !== false);

  // Group dishes by the weekday encoded in their SKU.
  const byDay = new Map<string, { id: string; sku: string; name: string }[]>();
  const orphans: any[] = [];
  for (const d of dishes) {
    const day = dayOfSku(d.sku);
    if (!WEEKDAYS.includes(day as any)) {
      orphans.push(d);
      continue;
    }
    if (!byDay.has(day)) byDay.set(day, []);
    byDay.get(day)!.push({ id: d.id, sku: d.sku, name: d.name });
  }
  byDay.forEach((v) => v.sort((a, b) => a.sku.localeCompare(b.sku)));

  if (orphans.length) {
    console.log(`⚠️  ${orphans.length} dish(es) have no weekday in their SKU and will NOT be`);
    console.log('    scheduled on any day (they would disappear from every menu):');
    orphans.forEach((o) => console.log(`      ${o.sku ?? '(no sku)'}  ${o.name}`));
    console.log('    Fix their SKU (DLY<DAY><n>) or schedule them by hand, then re-run.\n');
  }

  const availability = { ...((link.data() as any).availability || {}) };
  console.log(`${DRY ? '🧪 DRY RUN — ' : ''}link "${LINK_NAME}" (${link.id})`);
  console.log(RESET ? 'RESET: clearing menuProductIds back to null (all dishes every day)\n' : '');

  let changed = 0;
  for (const day of WEEKDAYS) {
    const rule = availability[day] || {};
    const before: string[] | null = rule.menuProductIds ?? null;

    if (RESET) {
      availability[day] = { ...rule, menuProductIds: null };
      console.log(`  ${day}  -> null (full menu)`);
      changed++;
      continue;
    }

    const items = byDay.get(day) || [];
    if (items.length === 0) {
      // NEVER write an empty array: [] would offer NOTHING on that day, whereas
      // null means "the full menu". Leave the day untouched and shout about it.
      console.log(`  ${day}  ⚠️  no dishes found for this day — left as ${before ? `[${before.length}]` : 'null'} (refusing to write [])`);
      continue;
    }

    availability[day] = { ...rule, menuProductIds: items.map((i) => i.id) };
    const same =
      before && before.length === items.length && items.every((i) => before.includes(i.id));
    console.log(`  ${day}  -> ${items.length} dish(es)${same ? '  (unchanged)' : ''}`);
    for (const i of items) console.log(`         ${i.sku.padEnd(9)} ${i.name}`);
    if (!same) changed++;
  }

  if (DRY) {
    console.log(`\n🧪 dry run — ${changed} day(s) would change. Nothing written.`);
    return;
  }
  if (changed === 0) {
    console.log('\n✅ already up to date — nothing to write.');
    return;
  }

  await link.ref.update({ availability, updatedAt: FieldValue.serverTimestamp() });
  console.log(`\n✅ done — ${changed} day(s) updated on "${LINK_NAME}".`);
  console.log('   Each day now offers only its own dishes; no dish appears twice on a day.');
}

main().catch((err) => {
  console.error('❌ configure-smoovie-daily-rota failed:', err);
  process.exit(1);
});
