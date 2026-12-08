#!/usr/bin/env tsx
/**
 * Merge Smoovie's duplicate pre-order dishes into one record per dish.
 *
 * The seed created one dish record per day-slot, so a dish served on two days
 * exists TWICE with identical name, price, description and photo — e.g.
 * "Fufu and Light Soup" as both DLYMON3 (Mon) and DLYSUN2 (Sun). They are the
 * same food; only the schedule differs.
 *
 * The right model is ONE dish record scheduled on N days: a day's
 * `menuProductIds` is a list, and the SAME product id may appear in several
 * days' lists. So we:
 *   1. keep one canonical record per duplicate group (earliest weekday),
 *   2. repoint every day that referenced a redundant twin at the canonical id,
 *   3. archive the redundant twins (isActive:false — the same soft delete
 *      productService.delete() performs; nothing is hard-deleted).
 *
 * Net effect: the Dishes catalog stops showing the same dish twice, while the
 * customer menu is unchanged — each day still offers exactly the same dishes.
 *
 * Only merges dishes that are IDENTICAL on name + price + description + image.
 * Same-food-different-name cases (e.g. "Banku and Okro" vs "Banku with Okro
 * Stew") are reported but NOT merged — picking the surviving name is a call for
 * the shop, not this script.
 *
 * Idempotent. Aborts if a twin is referenced by an existing order.
 *
 * Usage:
 *   cd server && DRY_RUN=1 npx tsx scripts/merge-smoovie-duplicate-dishes.ts
 *   cd server && npx tsx scripts/merge-smoovie-duplicate-dishes.ts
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
const WEEK = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
const DRY = process.env.DRY_RUN === '1';

const dayOfSku = (sku: string) => (sku || '').replace(/^DLY/, '').replace(/\d+$/, '').toUpperCase();
const weekIdx = (sku: string) => {
  const i = WEEK.indexOf(dayOfSku(sku));
  return i === -1 ? 99 : i;
};

interface Dish {
  id: string;
  sku: string;
  name: string;
  description: string;
  image: string;
  sellingPriceCents: number;
}

/** Identity for "this is literally the same dish": name + price + desc + image. */
const identity = (d: Dish) =>
  [
    d.name.trim().toLowerCase(),
    d.sellingPriceCents,
    d.description.trim().toLowerCase(),
    d.image,
  ].join('||');

async function main() {
  const db = appDb();
  const tSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found.`);
    process.exit(1);
  }
  const root = db.collection('tenants').doc(tSnap.docs[0].id);

  const prodSnap = await root.collection('products').get();
  const dishes: Dish[] = prodSnap.docs
    .map((d) => {
      const p = d.data() as any;
      return {
        id: d.id,
        sku: p.sku || '',
        name: p.name || '',
        description: p.description || '',
        image: p.image || '',
        sellingPriceCents: p.sellingPriceCents ?? 0,
        privateOnly: p.privateOnly === true,
        isActive: p.isActive !== false,
      };
    })
    .filter((p: any) => p.privateOnly && p.isActive) as any;

  // --- Group by exact identity ---
  const groups = new Map<string, Dish[]>();
  for (const d of dishes) {
    const k = identity(d);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k)!.push(d);
  }
  const dupes = [...groups.values()].filter((g) => g.length > 1);

  // --- Report same-food-different-name (NOT merged) ---
  const byDesc = new Map<string, Dish[]>();
  for (const d of dishes) {
    if (!d.description.trim()) continue;
    const k = `${d.description.trim().toLowerCase()}||${d.sellingPriceCents}`;
    if (!byDesc.has(k)) byDesc.set(k, []);
    byDesc.get(k)!.push(d);
  }
  const nameMismatch = [...byDesc.values()].filter(
    (g) => g.length > 1 && new Set(g.map((x) => x.name.trim().toLowerCase())).size > 1,
  );

  if (dupes.length === 0) {
    console.log('✅ no exact duplicate dishes — nothing to merge.');
  }

  // --- Guard: no twin may be referenced by an existing order ---
  const orders = await root.collection('delivery_orders').get();
  const orderedIds = new Set<string>();
  orders.docs.forEach((o) =>
    ((o.data() as any).items || []).forEach((it: any) => it.productId && orderedIds.add(it.productId)),
  );

  const links = await root.collection('private_links').get();

  const plan: { keep: Dish; drop: Dish[]; days: string[] }[] = [];
  for (const g of dupes) {
    g.sort((a, b) => weekIdx(a.sku) - weekIdx(b.sku));
    const [keep, ...drop] = g;

    const blocked = drop.filter((d) => orderedIds.has(d.id));
    if (blocked.length) {
      console.error(
        `❌ ABORT: ${blocked.map((b) => `${b.sku} "${b.name}"`).join(', ')} ` +
          `already appear(s) in an order — refusing to archive.`,
      );
      process.exit(1);
    }

    // Every day currently referencing any member of the group.
    const days = new Set<string>();
    for (const l of links.docs) {
      const av = (l.data() as any).availability || {};
      for (const [day, rule] of Object.entries<any>(av)) {
        const ids: string[] | null = rule?.menuProductIds ?? null;
        if (!ids) continue;
        if (g.some((m) => ids.includes(m.id))) days.add(day);
      }
    }
    plan.push({ keep, drop, days: WEEK.filter((d) => days.has(d)) });
  }

  console.log(`${DRY ? '🧪 DRY RUN — ' : ''}dishes=${dishes.length}  duplicate groups=${plan.length}\n`);
  for (const p of plan) {
    console.log(`▸ "${p.keep.name}"  ₵${(p.keep.sellingPriceCents / 100).toFixed(2)}`);
    console.log(`    KEEP    ${p.keep.sku.padEnd(9)} ${p.keep.id}`);
    p.drop.forEach((d) => console.log(`    ARCHIVE ${d.sku.padEnd(9)} ${d.id}`));
    console.log(`    served on: ${p.days.join(', ') || '(no day references it)'}  → all now point at ${p.keep.sku}\n`);
  }

  if (nameMismatch.length) {
    console.log('⚠️  Same description + price but DIFFERENT names — NOT merged (you pick the name):');
    for (const g of nameMismatch) {
      console.log(`    ${g.map((d) => `${d.sku} "${d.name}"`).join('  vs  ')}`);
      console.log(`       desc: ${g[0].description}\n`);
    }
  }

  if (plan.length === 0) return;

  if (DRY) {
    console.log('🧪 dry run — nothing written.');
    return;
  }

  // --- 1. Repoint the day menus at the canonical id ---
  for (const l of links.docs) {
    const data = l.data() as any;
    const av = { ...(data.availability || {}) };
    let touched = false;

    for (const [day, rule] of Object.entries<any>(av)) {
      const ids: string[] | null = rule?.menuProductIds ?? null;
      if (!ids) continue;
      const mapped: string[] = [];
      for (const id of ids) {
        const hit = plan.find((p) => p.drop.some((d) => d.id === id));
        const next = hit ? hit.keep.id : id;
        if (!mapped.includes(next)) mapped.push(next); // dedupe
      }
      if (mapped.length !== ids.length || mapped.some((x, i) => x !== ids[i])) {
        av[day] = { ...rule, menuProductIds: mapped };
        touched = true;
      }
    }
    if (touched) {
      await l.ref.update({ availability: av, updatedAt: FieldValue.serverTimestamp() });
      console.log(`  ↻ link "${data.name}" day menus repointed`);
    }
  }

  // --- 2. Archive the redundant twins (soft delete, same as productService.delete) ---
  for (const p of plan) {
    for (const d of p.drop) {
      await root.collection('products').doc(d.id).update({
        isActive: false,
        updatedAt: FieldValue.serverTimestamp(),
      });
      console.log(`  ⊘ archived ${d.sku} "${d.name}"`);
    }
  }

  console.log(`\n✅ done — ${plan.length} dish(es) merged, ${plan.reduce((n, p) => n + p.drop.length, 0)} twin(s) archived.`);
}

main().catch((err) => {
  console.error('❌ merge-smoovie-duplicate-dishes failed:', err);
  process.exit(1);
});
