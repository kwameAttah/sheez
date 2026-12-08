#!/usr/bin/env tsx
/**
 * Repair every reference to a merged-away pre-order dish.
 *
 * merge-smoovie-duplicate-dishes.ts collapsed 4 duplicate dishes onto one
 * canonical record each and repointed the weekday rules in
 * `private_links/{id}.availability`. It MISSED the per-date menus, which live in
 * a SUBCOLLECTION — `private_links/{id}/date_overrides/{YYYY-MM-DD}` — and which
 * WIN over the weekday rule (private-availability.service.ts:55:
 *   `override?.menuProductIds !== undefined ? override.menuProductIds : base.menuProductIds`).
 *
 * Smoovie's admin had set up 14 days of per-date menus, so those dates still
 * pointed at the archived twins. buildCategorizedMenu only serves isActive
 * products, so those days silently dropped to 3 dishes instead of 5 — a live
 * customer-facing regression.
 *
 * This finds every ARCHIVED privateOnly dish, matches it to the ACTIVE dish with
 * the same identity (name + price + description + image), and rewrites every
 * reference — weekday rules AND date_overrides — to the surviving id.
 *
 * Idempotent and self-healing: re-running when nothing is stale is a no-op.
 *
 * Usage:
 *   cd server && DRY_RUN=1 npx tsx scripts/repair-smoovie-dish-refs.ts
 *   cd server && npx tsx scripts/repair-smoovie-dish-refs.ts
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const TENANT_SLUG = 'smoovie';
const DRY = process.env.DRY_RUN === '1';

/**
 * Match an archived twin to its survivor on name + price + description.
 *
 * Deliberately NOT on `image`: the merge matched on the image too (the twins were
 * seeded identically), but images are user-editable and have since diverged —
 * the surviving dishes have had new photos set from the media picker, and Waakye
 * gained one it never had. Keying on image would silently fail to find the
 * survivor, which is exactly how this repair first came back "nothing to remap".
 */
const identity = (p: any) =>
  [
    (p.name || '').trim().toLowerCase(),
    p.sellingPriceCents ?? 0,
    (p.description || '').trim().toLowerCase(),
  ].join('||');

async function main() {
  const db = appDb();
  const tSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  const root = db.collection('tenants').doc(tSnap.docs[0].id);

  const prodSnap = await root.collection('products').get();
  const dishes = prodSnap.docs
    .map((d) => ({ id: d.id, ...(d.data() as any) }))
    .filter((p: any) => p.privateOnly === true);

  const active = dishes.filter((d: any) => d.isActive !== false);
  const archived = dishes.filter((d: any) => d.isActive === false);

  // archived id -> surviving active id with the same identity
  const remap = new Map<string, { to: string; name: string; fromSku: string; toSku: string }>();
  for (const a of archived) {
    const matches = active.filter((x: any) => identity(x) === identity(a));
    if (matches.length === 0) {
      console.error(`❌ ABORT: archived ${a.sku} "${a.name}" has NO active survivor — a reference to it would be unfixable.`);
      process.exit(1);
    }
    if (matches.length > 1) {
      console.error(
        `❌ ABORT: archived ${a.sku} "${a.name}" matches ${matches.length} active dishes ` +
          `(${matches.map((m: any) => m.sku).join(', ')}) — ambiguous, refusing to guess.`,
      );
      process.exit(1);
    }
    remap.set(a.id, { to: matches[0].id, name: a.name, fromSku: a.sku, toSku: matches[0].sku });
  }

  console.log(`${DRY ? '🧪 DRY RUN — ' : ''}active=${active.length} archived=${archived.length} remappable=${remap.size}`);
  for (const [from, m] of remap) {
    console.log(`   ${m.fromSku} -> ${m.toSku}   "${m.name}"   (${from.slice(0, 6)}… -> ${m.to.slice(0, 6)}…)`);
  }
  if (remap.size === 0) {
    console.log('\n✅ nothing to remap.');
    return;
  }

  /** Rewrite an id list: swap archived ids for their survivor, dedupe, keep order. */
  const rewrite = (ids: string[]): { next: string[]; changed: boolean } => {
    const next: string[] = [];
    for (const id of ids) {
      const to = remap.get(id)?.to ?? id;
      if (!next.includes(to)) next.push(to);
    }
    const changed = next.length !== ids.length || next.some((x, i) => x !== ids[i]);
    return { next, changed };
  };

  const links = await root.collection('private_links').get();
  let weekdayFixed = 0;
  let overrideFixed = 0;

  for (const link of links.docs) {
    const name = (link.data() as any).name;

    // --- 1. weekday rules (availability field) ---
    const av = { ...((link.data() as any).availability || {}) };
    let avTouched = false;
    for (const [day, rule] of Object.entries<any>(av)) {
      const ids: string[] | null = rule?.menuProductIds ?? null;
      if (!ids) continue;
      const { next, changed } = rewrite(ids);
      if (changed) {
        av[day] = { ...rule, menuProductIds: next };
        avTouched = true;
        console.log(`  ${DRY ? '•' : '↻'} "${name}" weekday ${day}: ${ids.length} -> ${next.length} ids`);
        weekdayFixed++;
      }
    }
    if (avTouched && !DRY) {
      await link.ref.update({ availability: av, updatedAt: FieldValue.serverTimestamp() });
    }

    // --- 2. per-date menus (date_overrides SUBCOLLECTION) — the bit that was missed ---
    const overrides = await link.ref.collection('date_overrides').get();
    for (const ov of overrides.docs) {
      const data = ov.data() as any;
      const ids: string[] | undefined = data.menuProductIds;
      if (!Array.isArray(ids)) continue; // absent/null → weekday rule wins, nothing to fix
      const { next, changed } = rewrite(ids);
      if (!changed) continue;
      const staleNames = ids
        .filter((id) => remap.has(id))
        .map((id) => remap.get(id)!.name);
      console.log(
        `  ${DRY ? '•' : '↻'} "${name}" date ${ov.id}: repoint ${staleNames.join(', ')}  (${ids.length} -> ${next.length} ids)`,
      );
      if (!DRY) {
        await ov.ref.update({ menuProductIds: next, updatedAt: FieldValue.serverTimestamp() });
      }
      overrideFixed++;
    }
  }

  console.log(
    `\n${DRY ? '🧪 dry run' : '✅ done'} — ${weekdayFixed} weekday rule(s), ${overrideFixed} per-date menu(s) repointed.`,
  );
}

main().catch((err) => {
  console.error('❌ repair-smoovie-dish-refs failed:', err);
  process.exit(1);
});
