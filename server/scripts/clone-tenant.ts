#!/usr/bin/env tsx
/**
 * Clone a store, for a test copy of a real one.
 *
 *   npx tsx scripts/clone-tenant.ts --from=<slug|id> --name="Hiro-Eat-Test" [--slug=…] \
 *     --owner-email=… [--owner-name=…] [--trial-days=90] [--commit]
 *
 * Dry run by default. Nothing is written without `--commit`.
 *
 * WHAT A CLONE IS NOT: a byte-for-byte duplicate. Three categories are handled
 * deliberately rather than copied, because copying them is either impossible or
 * actively harmful.
 *
 *  1. LOGINS. A Firebase Auth account carries a `tenantId` custom claim and
 *     belongs to exactly ONE store, so copied `users` docs are inert — records
 *     nobody can sign in as. Worse, they inflate the clone's seat count and its
 *     "active users" stat with people who cannot reach it. The clone gets ONE
 *     real owner instead, created properly (Auth user + claims + user doc +
 *     `tenant_email_lookups` row) so it behaves like a provisioned store.
 *
 *  2. LIFECYCLE STATE. `lastActivityAt` is a denormalised cache that only ever
 *     moves forward, and the console reads it to answer "is this shop still
 *     trading?" — copying it would report a brand-new clone as having traded on
 *     the source's last busy day. Suspension and archival flags are cleared for
 *     the same reason: they describe something that happened to the ORIGINAL.
 *     The trial is restarted, because a source whose trial expired months ago
 *     produces a clone the subscription guard blocks on first request.
 *
 *  3. PLATFORM-OWNED ROWS. Marketplace publication (`tenant_marketplace`) and
 *     device assignments (`tenant_devices`) are NEVER copied. Publishing a test
 *     store to the Asetena WhatsApp marketplace would offer real customers food
 *     from a store nobody staffs; assigning it hardware would double-count kit
 *     that exists once. `tenant_features` overrides ARE copied — they decide
 *     which modules the app renders, so a clone without them is not the same
 *     store.
 *
 * Everything else — the whole tenant subtree, including nested subcollections
 * like `delivery_orders/{id}/items` — is copied verbatim. Nested collections are
 * the easy thing to miss: skip them and orders arrive with no line items.
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth, setUserClaims } from '../src/lib/auth-helpers.js';
import { generateTempPassword } from '../src/lib/passwords.js';
import { UserRole } from '../src/constants/enums.js';

interface Args {
  from: string;
  name: string;
  slug?: string;
  ownerEmail: string;
  ownerName?: string;
  trialDays: number;
  commit: boolean;
}

function parseArgs(): Args {
  const get = (k: string) => {
    const hit = process.argv.find((a) => a.startsWith(`--${k}=`));
    return hit ? hit.slice(k.length + 3) : undefined;
  };
  const from = get('from');
  const name = get('name');
  const ownerEmail = get('owner-email');
  if (!from || !name || !ownerEmail) {
    console.error('usage: --from=<slug|id> --name="…" --owner-email=… [--slug=…] [--trial-days=90] [--commit]');
    process.exit(1);
  }
  return {
    from,
    name,
    slug: get('slug'),
    ownerEmail: ownerEmail.toLowerCase().trim(),
    ownerName: get('owner-name'),
    trialDays: Number(get('trial-days') ?? 90),
    commit: process.argv.includes('--commit'),
  };
}

function slugify(s: string): string {
  return s.toLowerCase().trim().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
}

/** Fields that describe what happened to the SOURCE, never to a copy of it. */
const NOT_INHERITED = [
  'id',
  'name',
  'slug',
  'ownerEmail',
  'createdAt',
  'updatedAt',
  'lastActivityAt',
  'archivedAt',
  'suspendedAt',
  'suspendedReason',
  'status',
  'trialEndsAt',
  'billing',
];

/**
 * Run `work` over `items` with a bounded number in flight.
 *
 * Firestore has no "list every subcollection under this subtree" call, so
 * finding nested collections costs one `listCollections()` ROUND TRIP PER
 * DOCUMENT. Serially that is ~540 sequential round trips for this size of store
 * — minutes of wall clock, and it looks like a hang. Twenty at a time turns it
 * into seconds, and stays far below anything Firestore objects to.
 */
async function pooled<T>(items: T[], limit: number, work: (item: T) => Promise<void>): Promise<void> {
  let next = 0;
  const runners = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) {
      const i = next++;
      await work(items[i]!);
    }
  });
  await Promise.all(runners);
}

/**
 * Copy a collection and everything beneath it.
 *
 * Recurses through each document's own subcollections — `delivery_orders/{id}/items`
 * and `sales/{id}/items` live there, and a copy that stops at the top level
 * produces orders and receipts with no lines.
 */
async function copyCollection(
  src: FirebaseFirestore.CollectionReference,
  dstParent: FirebaseFirestore.DocumentReference,
  counts: Record<string, number>,
  commit: boolean,
  depth = 0,
): Promise<void> {
  const snap = await src.get();
  const key = `${'  '.repeat(depth)}${src.id}`;
  counts[key] = (counts[key] ?? 0) + snap.size;

  // The documents themselves: batched, so a big collection is a handful of
  // writes rather than one per row.
  if (commit) {
    let batch = appDb().batch();
    let ops = 0;
    for (const doc of snap.docs) {
      batch.set(dstParent.collection(src.id).doc(doc.id), doc.data());
      if (++ops >= 400) {
        await batch.commit();
        batch = appDb().batch();
        ops = 0;
      }
    }
    if (ops > 0) await batch.commit();
  }

  // Then anything nested under them.
  await pooled(snap.docs, 20, async (doc) => {
    const subs = await doc.ref.listCollections();
    for (const sub of subs) {
      await copyCollection(sub, dstParent.collection(src.id).doc(doc.id), counts, commit, depth + 1);
    }
  });
}

async function main() {
  const args = parseArgs();
  const slug = args.slug ? slugify(args.slug) : slugify(args.name);

  // ---- Locate the source ------------------------------------------------
  let srcDoc = await appDb().collection('tenants').doc(args.from).get();
  if (!srcDoc.exists) {
    const q = await appDb().collection('tenants').where('slug', '==', args.from).limit(1).get();
    if (q.empty) {
      console.error(`No tenant with id or slug "${args.from}"`);
      process.exit(1);
    }
    srcDoc = q.docs[0]!;
  }
  const src = srcDoc.data() as Record<string, unknown>;

  // ---- Refuse to collide -------------------------------------------------
  const slugTaken = await appDb().collection('tenants').where('slug', '==', slug).limit(1).get();
  if (!slugTaken.empty) {
    console.error(`Slug "${slug}" is already taken by ${slugTaken.docs[0]!.id}`);
    process.exit(1);
  }
  try {
    await adminAuth().getUserByEmail(args.ownerEmail);
    console.error(`${args.ownerEmail} already has a Sheez account — pick another owner email.`);
    process.exit(1);
  } catch {
    // Not found is what we want.
  }

  const trialEndsAt = new Date(Date.now() + args.trialDays * 24 * 3600 * 1000);
  const ref = appDb().collection('tenants').doc();

  console.log(`\nCloning  ${src.name} (${srcDoc.id})`);
  console.log(`     ->  ${args.name}  slug=${slug}  id=${ref.id}`);
  console.log(`  owner  ${args.ownerEmail}  (ADMIN, must change password)`);
  console.log(`  trial  ${args.trialDays} days, ends ${trialEndsAt.toISOString().slice(0, 10)}`);
  console.log(`  mode   ${args.commit ? 'COMMIT' : 'DRY RUN (nothing written)'}\n`);

  // ---- The tenant doc ----------------------------------------------------
  const inherited: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(src)) if (!NOT_INHERITED.includes(k)) inherited[k] = v;

  const tenantDoc = {
    ...inherited,
    name: args.name,
    slug,
    ownerEmail: args.ownerEmail,
    status: 'TRIAL',
    trialEndsAt: Timestamp.fromDate(trialEndsAt),
    // A new store has never traded. lastActivityAt only moves forward, so a
    // copied value would report the clone as busy on the source's last busy day.
    lastActivityAt: null,
    archivedAt: null,
    suspendedAt: null,
    suspendedReason: null,
    clonedFrom: srcDoc.id,
    clonedAt: FieldValue.serverTimestamp(),
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  };
  if (args.commit) await ref.set(tenantDoc);

  // ---- The subtree -------------------------------------------------------
  const counts: Record<string, number> = {};
  for (const col of await srcDoc.ref.listCollections()) {
    if (col.id === 'users') {
      // See the header: copied logins are inert and inflate the seat count.
      counts['users (skipped — clone gets its own owner)'] = (await col.count().get()).data().count;
      continue;
    }
    await copyCollection(col, ref, counts, args.commit);
  }

  // ---- Platform-owned rows ----------------------------------------------
  const feats = await appDb().collection('tenant_features').where('tenantId', '==', srcDoc.id).get();
  for (const f of feats.docs) {
    const d = f.data() as { platformFeatureId: string };
    if (args.commit) {
      await appDb()
        .collection('tenant_features')
        .doc(`${ref.id}__${d.platformFeatureId}`)
        .set({ ...d, tenantId: ref.id, updatedAt: FieldValue.serverTimestamp() });
    }
  }
  counts['tenant_features (top-level)'] = feats.size;

  // ---- The owner ---------------------------------------------------------
  const ownerName = args.ownerName ?? `${args.name} Owner`;
  const password = generateTempPassword();
  if (args.commit) {
    const authUser = await adminAuth().createUser({
      email: args.ownerEmail,
      password,
      displayName: ownerName,
      disabled: false,
    });
    await setUserClaims(authUser.uid, { tenantId: ref.id, tenantSlug: slug, role: UserRole.ADMIN });
    const now = FieldValue.serverTimestamp();
    await ref.collection('users').doc(authUser.uid).set({
      email: args.ownerEmail,
      emailLower: args.ownerEmail,
      name: ownerName,
      nameLower: ownerName.toLowerCase(),
      phone: null,
      role: UserRole.ADMIN,
      isActive: true,
      mustChangePassword: true,
      createdAt: now,
      updatedAt: now,
      lastLoginAt: null,
    });
    // The console counts a store's users from this directory, so a store whose
    // owner is missing from it reads as having none.
    await appDb().collection('tenant_email_lookups').add({
      email: args.ownerEmail,
      emailLower: args.ownerEmail,
      tenantId: ref.id,
      userId: authUser.uid,
      role: UserRole.ADMIN,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    // The store's own identity is customer-facing; leaving it as the source's
    // name is how a test store greets people as the real one.
    await ref.collection('settings').doc('store').set(
      { name: args.name, email: args.ownerEmail, updatedAt: now },
      { merge: true },
    );
  }

  // ---- Report ------------------------------------------------------------
  console.log('copied:');
  let total = 0;
  for (const [k, n] of Object.entries(counts)) {
    console.log(`  ${k.padEnd(42)} ${n}`);
    if (!k.includes('skipped')) total += n;
  }
  console.log(`  ${'TOTAL DOCS'.padEnd(42)} ${total}`);
  console.log('\nNOT copied (deliberately): tenant_marketplace, tenant_devices, users, billing');

  if (args.commit) {
    console.log(`\n✅ ${args.name} created.`);
    console.log(`   id       ${ref.id}`);
    console.log(`   sign in  ${args.ownerEmail}`);
    console.log(`   password ${password}   (must be changed on first sign-in)`);
  } else {
    console.log('\nDry run — re-run with --commit to write.');
  }
}

main().then(() => process.exit(0)).catch((err) => {
  console.error(err);
  process.exit(1);
});
