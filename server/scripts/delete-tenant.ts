#!/usr/bin/env tsx
/**
 * Permanently delete a tenant — the Firestore subtree plus every root-level
 * document that references it, plus its Firebase Auth users.
 *
 * There is deliberately NO API/UI path for this (the console's ⋮ menu offers
 * Suspend/Archive only), because it is unrecoverable and touches collections
 * that no single service owns. This script is the audited way to do it.
 *
 * SAFETY
 *   - Dry-run by default. Nothing is written unless --confirm=<slug> matches.
 *   - Refuses a tenant that holds real business data (products, sales,
 *     customers, delivery orders, users, …) unless --force is passed. The
 *     self-healing scaffolding (permissions/role_permissions/settings/…) is
 *     never counted as "real data" — every tenant has it.
 *   - Writes a full JSON backup of everything it is about to delete BEFORE
 *     deleting, so the tenant can be reconstructed if this was a mistake.
 *   - Audit history (platform_audit_logs, impersonation_sessions) is KEPT by
 *     default: it records what platform staff did, not what the store owned,
 *     and both readers already tolerate a tenantId that no longer resolves.
 *     Pass --purge-history to erase it too.
 *
 * Usage:
 *   cd server && npx tsx scripts/delete-tenant.ts --slug=foodbase-demo-store
 *   cd server && npx tsx scripts/delete-tenant.ts --slug=foodbase-demo-store --confirm=foodbase-demo-store
 *   … --purge-history      also delete platform_audit_logs + impersonation_sessions rows
 *   … --backup=<path>      override the backup file location
 *   … --force              allow deleting a tenant that still holds business data
 */
import path from 'path';
import fs from 'fs';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import type { DocumentReference, DocumentSnapshot } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';

function arg(name: string): string | undefined {
  const hit = process.argv.find((a) => a.startsWith(`--${name}=`));
  return hit ? hit.slice(name.length + 3) : undefined;
}
const flag = (name: string) => process.argv.includes(`--${name}`);

/** Root collections keyed by a tenantId field — these ARE the tenant's rows. */
const OWNED_ROOTS = [
  'tenant_email_lookups',
  'tenant_features',
  'tenant_devices',
  'platform_subscriptions',
  'billing_payments',
  'sign_up_leads',
  'payout_index',
  'domains',
  'platform_api_keys',
  'tenant_sms_wallet_adjustments',
];

/** Root collections that are staff HISTORY, not tenant data. Kept by default. */
const HISTORY_ROOTS = ['platform_audit_logs', 'impersonation_sessions'];

/**
 * Subcollections every tenant self-heals or gets seeded with. Their presence
 * says nothing about whether the store was ever used.
 */
const SCAFFOLDING = new Set([
  'permissions',
  'role_permissions',
  'settings',
  'sms_config',
  'customer_segments',
  'customer_tiers',
  'tax_rates',
  'credit_wallet',
  'counters',
  'audit_logs',
]);

interface Backup {
  exportedAt: string;
  tenant: { id: string; data: any };
  subtree: Array<{ path: string; data: any }>;
  rootRefs: Array<{ path: string; data: any }>;
  history: Array<{ path: string; data: any }>;
  authUsers: any[];
}

/** Collect every descendant document of a doc ref. */
async function collectSubtree(
  ref: DocumentReference,
  out: DocumentSnapshot[],
  depth = 0,
): Promise<void> {
  const cols = await ref.listCollections();
  for (const col of cols) {
    const snap = await col.get();
    for (const d of snap.docs) {
      out.push(d);
      if (depth < 4) await collectSubtree(d.ref, out, depth + 1);
    }
  }
}

async function main() {
  const slugArg = arg('slug');
  const tenantIdArg = arg('tenant');
  const confirm = arg('confirm');
  const purgeHistory = flag('purge-history');
  const force = flag('force');

  if (!slugArg && !tenantIdArg) {
    console.error('Pass --slug=<slug> or --tenant=<tenantId>');
    process.exit(1);
  }

  // ── Resolve ──────────────────────────────────────────────────────────────
  let tenantSnap: DocumentSnapshot;
  if (tenantIdArg) {
    tenantSnap = await appDb().collection('tenants').doc(tenantIdArg).get();
    if (!tenantSnap.exists) {
      console.error(`No tenant with id ${tenantIdArg}`);
      process.exit(1);
    }
  } else {
    const snap = await appDb().collection('tenants').where('slug', '==', slugArg).get();
    if (snap.empty) {
      console.error(`No tenant with slug ${slugArg}`);
      process.exit(1);
    }
    if (snap.size > 1) {
      console.error(`AMBIGUOUS: ${snap.size} tenants share slug ${slugArg} — pass --tenant=<id>`);
      process.exit(1);
    }
    tenantSnap = snap.docs[0];
  }

  const tenantId = tenantSnap.id;
  const tenant = tenantSnap.data() as any;
  const live = confirm !== undefined;

  console.log(`\n${live ? '🔴 LIVE DELETE' : '🔎 DRY RUN'} — tenant "${tenant.name}"`);
  console.log(`   id=${tenantId}  slug=${tenant.slug}  status=${tenant.status}  owner=${tenant.ownerEmail}\n`);

  // ── Gather everything ────────────────────────────────────────────────────
  const subtree: DocumentSnapshot[] = [];
  await collectSubtree(tenantSnap.ref, subtree);

  const byCollection = new Map<string, number>();
  for (const d of subtree) {
    const parent = d.ref.parent.id;
    byCollection.set(parent, (byCollection.get(parent) ?? 0) + 1);
  }

  const rootRefs: DocumentSnapshot[] = [];
  for (const col of OWNED_ROOTS) {
    const snap = await appDb().collection(col).where('tenantId', '==', tenantId).get();
    rootRefs.push(...snap.docs);
    if (snap.size) byCollection.set(col, snap.size);
  }

  const history: DocumentSnapshot[] = [];
  for (const col of HISTORY_ROOTS) {
    const snap = await appDb().collection(col).where('tenantId', '==', tenantId).get();
    history.push(...snap.docs);
    if (snap.size) byCollection.set(`${col} (history)`, snap.size);
  }

  // Firebase Auth users carrying this tenant's claim.
  const authUsers: any[] = [];
  let pageToken: string | undefined;
  do {
    const page = await adminAuth().listUsers(1000, pageToken);
    for (const u of page.users) {
      if ((u.customClaims as any)?.tenantId === tenantId) authUsers.push(u.toJSON());
    }
    pageToken = page.pageToken;
  } while (pageToken);

  // ── Report ───────────────────────────────────────────────────────────────
  console.log('   WILL DELETE');
  console.log(`   ${String(1).padStart(6)}  tenants/${tenantId} (the tenant doc)`);
  for (const [k, n] of [...byCollection.entries()].sort((a, b) => b[1] - a[1])) {
    const isHistory = k.endsWith('(history)');
    if (isHistory && !purgeHistory) continue;
    console.log(`   ${String(n).padStart(6)}  ${k}`);
  }
  console.log(`   ${String(authUsers.length).padStart(6)}  Firebase Auth users`);
  if (!purgeHistory && history.length) {
    console.log(`\n   KEEPING ${history.length} audit/history row(s) — pass --purge-history to delete them too.`);
  }

  // ── Guard: real business data ────────────────────────────────────────────
  const realData = [...byCollection.entries()].filter(
    ([k, n]) => n > 0 && !SCAFFOLDING.has(k) && !k.endsWith('(history)') && !OWNED_ROOTS.includes(k),
  );
  if (realData.length > 0 && !force) {
    console.error(
      `\n❌ REFUSING: this tenant still holds business data — ${realData
        .map(([k, n]) => `${n} ${k}`)
        .join(', ')}.\n   Re-run with --force only if you are certain.`,
    );
    process.exit(1);
  }

  if (!live) {
    console.log(`\n   Nothing written. To execute:  --confirm=${tenant.slug}\n`);
    process.exit(0);
  }
  if (confirm !== tenant.slug) {
    console.error(`\n❌ --confirm=${confirm} does not match the tenant slug "${tenant.slug}". Aborting.`);
    process.exit(1);
  }

  // ── Backup ───────────────────────────────────────────────────────────────
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const backupPath =
    arg('backup') ?? path.resolve(process.cwd(), `tenant-backup-${tenant.slug}-${stamp}.json`);
  const backup: Backup = {
    exportedAt: new Date().toISOString(),
    tenant: { id: tenantId, data: tenant },
    subtree: subtree.map((d) => ({ path: d.ref.path, data: d.data() })),
    rootRefs: rootRefs.map((d) => ({ path: d.ref.path, data: d.data() })),
    history: history.map((d) => ({ path: d.ref.path, data: d.data() })),
    authUsers,
  };
  fs.writeFileSync(backupPath, JSON.stringify(backup, null, 2));
  console.log(`\n   💾 Backup written: ${backupPath}`);

  // ── Delete ───────────────────────────────────────────────────────────────
  for (const u of authUsers) {
    await adminAuth().deleteUser(u.uid);
    console.log(`   ✗ auth user ${u.uid} (${u.email ?? 'no email'})`);
  }

  const toDelete = [...rootRefs, ...(purgeHistory ? history : [])];
  for (let i = 0; i < toDelete.length; i += 400) {
    const batch = appDb().batch();
    for (const d of toDelete.slice(i, i + 400)) batch.delete(d.ref);
    await batch.commit();
  }
  console.log(`   ✗ ${toDelete.length} root-level document(s)`);

  // recursiveDelete removes the tenant doc AND its entire subtree.
  await appDb().recursiveDelete(tenantSnap.ref);
  console.log(`   ✗ tenants/${tenantId} + ${subtree.length} descendant doc(s)`);

  // Audit last, so --purge-history can't take this entry with it.
  await appDb().collection('platform_audit_logs').add({
    category: 'TENANT',
    action: 'DELETE',
    superAdminId: 'script:delete-tenant',
    actorId: null,
    actorEmail: null,
    tenantId: null, // the tenant no longer exists; keep the details in newValue
    previousValue: {
      tenantId,
      slug: tenant.slug,
      name: tenant.name,
      status: tenant.status,
      ownerEmail: tenant.ownerEmail,
    },
    newValue: {
      deletedDocs: subtree.length + toDelete.length + 1,
      deletedAuthUsers: authUsers.length,
      purgedHistory: purgeHistory,
      backupPath,
    },
    ipAddress: null,
    createdAt: FieldValue.serverTimestamp(),
  });

  console.log(`\n✅ Deleted "${tenant.name}" (${tenant.slug}).\n`);
  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
