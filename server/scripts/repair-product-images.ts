#!/usr/bin/env tsx
/**
 * Give products whose photo has died a working one from elsewhere on the platform.
 *
 *   npx tsx scripts/repair-product-images.ts --tenant=<slug|id> [--min-score=2] [--commit]
 *
 * Dry run by default: it prints every proposed pairing so a person can look at
 * the list before a menu changes.
 *
 * WHY THIS EXISTS. Somerton Valley's images — and its clone's — all live on
 * `cdxisdyzfmfhrvjsinrl.supabase.co`, a Supabase project that no longer exists:
 * the hostname does not resolve (NXDOMAIN), so every one of those photos is
 * permanently gone, not slow or rate-limited. Nothing can be recovered from it.
 * Every other store is on `storage.googleapis.com` and unaffected.
 *
 * WHAT COUNTS AS BROKEN is decided by probing each distinct HOST once, not each
 * URL: 300 URLs on one dead host is one DNS failure repeated 300 times, and a
 * per-URL check would take minutes to learn the same fact. A host that answers
 * at all is trusted — this repairs a dead bucket, not individual 404s.
 *
 * WHERE REPLACEMENTS COME FROM: products on OTHER stores whose images still
 * load. `platform_image_library` is the obvious place to look and is empty, so
 * the working catalogue is the only stock we have. Matching reuses the
 * marketplace dish lexicon (`lib/dish-tags.ts`) so "Assorted Jollof with
 * Chicken" finds a jollof photo rather than the first thing in the list.
 *
 * IT WOULD RATHER LEAVE A PRODUCT BLANK than give it the wrong photo. Below
 * `--min-score` nothing is written: an empty tile reads as "no photo yet", while
 * a picture of the wrong dish is a lie a customer acts on.
 *
 * The replacement URL is REFERENCED, not copied. These are public objects in our
 * own bucket, so this creates a dependency on the donor store not deleting its
 * photo. That is the right trade for a test store; think twice before pointing a
 * trading store at another shop's picture.
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { dishTagsFor } from '../src/lib/dish-tags.js';

interface Candidate {
  name: string;
  image: string;
  from: string;
  tags: Set<string>;
  words: Set<string>;
  used: number;
}

const STOP = new Set([
  'with', 'and', 'the', 'a', 'an', 'of', 'in', 'or', 'special', 'assorted',
  'plain', 'full', 'standard', 'protein', 'stew', 'sauce', 'large', 'small',
]);

function words(name: string): Set<string> {
  return new Set(
    name.toLowerCase().replace(/[^a-z0-9\s]/g, ' ').split(/\s+/).filter((w) => w.length >= 3 && !STOP.has(w)),
  );
}

function overlap<T>(a: Set<T>, b: Set<T>): number {
  let n = 0;
  for (const x of a) if (b.has(x)) n++;
  return n;
}

/** One probe per host. A dead bucket is one fact, not three hundred. */
async function hostAlive(url: string, cache: Map<string, boolean>): Promise<boolean> {
  let host: string;
  try {
    host = new URL(url).host;
  } catch {
    return false;
  }
  if (cache.has(host)) return cache.get(host)!;
  let alive = false;
  try {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 15_000);
    const res = await fetch(url, { method: 'HEAD', signal: ctrl.signal });
    clearTimeout(timer);
    alive = res.status < 500;
  } catch {
    alive = false;
  }
  cache.set(host, alive);
  console.log(`  host ${host.padEnd(40)} ${alive ? 'alive' : 'DEAD — everything on it is unrecoverable'}`);
  return alive;
}

async function main() {
  const arg = (k: string) => {
    const hit = process.argv.find((a) => a.startsWith(`--${k}=`));
    return hit ? hit.slice(k.length + 3) : undefined;
  };
  const target = arg('tenant');
  const minScore = Number(arg('min-score') ?? 2);
  const commit = process.argv.includes('--commit');
  if (!target) {
    console.error('usage: --tenant=<slug|id> [--min-score=2] [--commit]');
    process.exit(1);
  }

  let doc = await appDb().collection('tenants').doc(target).get();
  if (!doc.exists) {
    const q = await appDb().collection('tenants').where('slug', '==', target).limit(1).get();
    if (q.empty) {
      console.error(`No tenant "${target}"`);
      process.exit(1);
    }
    doc = q.docs[0]!;
  }
  const tenantId = doc.id;
  console.log(`\nRepairing ${(doc.data() as any).name} (${tenantId})`);
  console.log(`mode: ${commit ? 'COMMIT' : 'DRY RUN'}\n`);

  // ---- Which of this store's images are actually dead? -------------------
  console.log('probing image hosts:');
  const alive = new Map<string, boolean>();
  const products = await doc.ref.collection('products').get();
  const broken: Array<{ id: string; name: string; was: string }> = [];
  for (const p of products.docs) {
    const d = p.data() as { name: string; image?: string };
    if (!d.image) {
      broken.push({ id: p.id, name: d.name, was: '(none)' });
      continue;
    }
    if (!(await hostAlive(d.image, alive))) broken.push({ id: p.id, name: d.name, was: d.image });
  }
  console.log(`\n${broken.length} of ${products.size} products need a photo.`);
  if (!broken.length) return;

  // ---- The stock we have -------------------------------------------------
  const pool: Candidate[] = [];
  for (const t of (await appDb().collection('tenants').get()).docs) {
    if (t.id === tenantId) continue;
    for (const p of (await t.ref.collection('products').get()).docs) {
      const d = p.data() as { name?: string; image?: string };
      if (!d.image || !d.name) continue;
      if (!(await hostAlive(d.image, alive))) continue;
      pool.push({
        name: d.name,
        image: d.image,
        from: String((t.data() as any).name),
        tags: new Set(dishTagsFor(d.name)),
        words: words(d.name),
        used: 0,
      });
    }
  }
  console.log(`${pool.length} working images available across the other stores.\n`);

  // ---- How rare is each word? -------------------------------------------
  //
  // "waakye" and "chicken" are not equally informative. Chicken is a side on
  // forty dishes; waakye is the dish itself and appears on two. Scoring them the
  // same tied "Waakye Assorted with Chicken" against "Bowl of Pepper Chicken" —
  // both shared exactly one tag — and the tie fell to pool order. Weighting each
  // match by how RARE it is makes the head noun of a dish dominate the garnish,
  // which is the whole judgement being made here.
  const freq = new Map<string, number>();
  for (const c of pool) {
    for (const x of [...c.tags, ...c.words]) freq.set(x, (freq.get(x) ?? 0) + 1);
  }
  const idf = (x: string) => Math.log(1 + pool.length / (1 + (freq.get(x) ?? 0)));
  const weigh = (a: Set<string>, b: Set<string>) => {
    let s = 0;
    for (const x of a) if (b.has(x)) s += idf(x);
    return s;
  };

  // ---- Match -------------------------------------------------------------
  const picks: Array<{ id: string; name: string; pick?: Candidate; score: number }> = [];
  for (const b of broken) {
    const tags = new Set(dishTagsFor(b.name));
    const ws = words(b.name);
    let best: Candidate | undefined;
    let bestScore = 0;
    for (const c of pool) {
      // Dish tags carry the meaning ("jollof", "tilapia"); raw words break ties
      // and catch things the lexicon has never heard of. Reuse is penalised so a
      // 43-item menu does not end up showing the same photograph nine times.
      //
      // A candidate's OWN tags that the target does not share count AGAINST it,
      // and that is what makes this usable. Without it, "Waakye Assorted with
      // Chicken" tied with "Chicken Shawarma Platter" — both share exactly one
      // tag (chicken) — and the tie fell to whichever happened to come first in
      // the pool, putting a shawarma photo on a waakye. A candidate that is ALSO
      // something else is a worse match than one that is only the thing asked for.
      const extra = c.tags.size - overlap(tags, c.tags);
      const score = weigh(tags, c.tags) * 3 - extra * 0.75 + weigh(ws, c.words) - c.used * 1.5;
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    if (best && bestScore >= minScore) {
      best.used += 1;
      picks.push({ id: b.id, name: b.name, pick: best, score: bestScore });
    } else {
      picks.push({ id: b.id, name: b.name, score: bestScore });
    }
  }

  const matched = picks.filter((p) => p.pick);
  for (const p of picks) {
    if (p.pick) {
      console.log(`  ${p.name.slice(0, 40).padEnd(42)} -> ${p.pick.name.slice(0, 34).padEnd(36)} (${p.pick.from}, score ${p.score})`);
    } else {
      console.log(`  ${p.name.slice(0, 40).padEnd(42)} -> left blank (best score ${p.score} < ${minScore})`);
    }
  }
  console.log(`\n${matched.length} matched, ${picks.length - matched.length} left without a photo.`);

  if (!commit) {
    console.log('\nDry run — re-run with --commit to write.');
    return;
  }

  // An unmatched product gets its dead URL CLEARED, not left in place. A link to
  // a host that no longer resolves renders as a broken-image icon, which looks
  // like the app failing; `null` renders as the "no photo yet" placeholder the
  // UI already has, which is the truth.
  const toBlank = picks.filter((p) => !p.pick && broken.find((b) => b.id === p.id)?.was !== '(none)');

  let batch = appDb().batch();
  let ops = 0;
  const write = (id: string, image: string | null) => {
    batch.set(
      doc.ref.collection('products').doc(id),
      { image, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    return ++ops;
  };
  for (const p of matched) {
    if (write(p.id, p.pick!.image) >= 400) {
      await batch.commit();
      batch = appDb().batch();
      ops = 0;
    }
  }
  for (const p of toBlank) {
    if (write(p.id, null) >= 400) {
      await batch.commit();
      batch = appDb().batch();
      ops = 0;
    }
  }
  if (ops > 0) await batch.commit();
  console.log(`\n✅ ${matched.length} products given a photo, ${toBlank.length} dead link(s) cleared.`);
}

main().then(() => process.exit(0)).catch((err) => {
  console.error(err);
  process.exit(1);
});
