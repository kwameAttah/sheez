#!/usr/bin/env tsx
/**
 * Backfill readable slugs onto existing private-ordering links: rewrite each
 * link's `token` from the old random hex to `slugify(name)-<8 hex>` (readable +
 * unguessable). Safe to run only while the module has NOT been live (no shared
 * links depend on the old token) — flip settings/private_ordering.enabled OFF
 * first if unsure. Idempotent-ish (re-running mints new suffixes); --dry-run.
 *
 * Usage:
 *   cd server && npx tsx scripts/backfill-private-link-slugs.ts            # smoovie
 *   cd server && npx tsx scripts/backfill-private-link-slugs.ts --tenant=<id>
 *   cd server && npx tsx scripts/backfill-private-link-slugs.ts --all --dry-run
 *
 * Requires sheez ADC.
 */

import path from 'path';
import dotenv from 'dotenv';
dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import crypto from 'crypto';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { slugifyLinkName } from '../src/services/private-link.service.js';

const dryRun = process.argv.includes('--dry-run');
const all = process.argv.includes('--all');
const argTenant = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const DEFAULT_SLUG = 'smoovie';

type Col = FirebaseFirestore.CollectionReference;

async function uniqueToken(col: Col, name: string, used: Set<string>): Promise<string> {
  const base = slugifyLinkName(name);
  for (let i = 0; i < 6; i++) {
    const token = `${base}-${crypto.randomBytes(4).toString('hex')}`;
    if (used.has(token)) continue;
    const existing = await col.where('token', '==', token).limit(1).get();
    if (existing.empty) {
      used.add(token);
      return token;
    }
  }
  return `${base}-${crypto.randomBytes(8).toString('hex')}`;
}

async function backfill(tenantId: string, label: string) {
  const col = appDb().collection('tenants').doc(tenantId).collection('private_links');
  const snap = await col.get();
  const used = new Set<string>();
  console.log(`\n[${label}] ${snap.size} link(s)`);
  for (const d of snap.docs) {
    const data = d.data() as { name?: string; token?: string };
    const name = (data.name ?? 'link').trim();
    const oldToken = data.token ?? '(none)';
    const token = await uniqueToken(col, name, used);
    console.log(`  "${name}": ${oldToken} -> ${token}`);
    if (!dryRun) {
      await d.ref.set({ token, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
  }
}

async function main() {
  console.log(`Private-link slug backfill${dryRun ? ' (DRY RUN)' : ''}`);
  const db = appDb();
  if (all) {
    const tenants = await db.collection('tenants').get();
    for (const t of tenants.docs) {
      await backfill(t.id, (t.data() as { slug?: string }).slug ?? t.id);
    }
  } else if (argTenant) {
    await backfill(argTenant, argTenant);
  } else {
    const snap = await db.collection('tenants').where('slug', '==', DEFAULT_SLUG).limit(1).get();
    if (snap.empty) throw new Error(`Tenant slug "${DEFAULT_SLUG}" not found`);
    await backfill(snap.docs[0].id, DEFAULT_SLUG);
  }
  console.log('\nDone.');
  process.exit(0);
}

main().catch((e) => {
  console.error('Failed:', e);
  process.exit(1);
});
