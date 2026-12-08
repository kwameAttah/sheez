#!/usr/bin/env tsx
/**
 * READ-ONLY: print the complete data footprint of one tenant — its Firestore
 * subtree (every subcollection + doc count, recursively), every root-level
 * document that references it, and every Firebase Auth user carrying its
 * tenantId claim.
 *
 * Run this before `delete-tenant.ts` so the blast radius is known, not guessed.
 *
 * Usage:
 *   cd server && npx tsx scripts/inspect-tenant-footprint.ts --slug=foodbase-demo-store
 *   cd server && npx tsx scripts/inspect-tenant-footprint.ts --tenant=<tenantId>
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import type { DocumentReference } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';

function arg(name: string): string | undefined {
  const hit = process.argv.find((a) => a.startsWith(`--${name}=`));
  return hit ? hit.slice(name.length + 3) : undefined;
}

/** Root collections that carry a tenantId (or a tenant-derived doc id). */
const TENANT_SCOPED_ROOTS: Array<{ col: string; field: string }> = [
  { col: 'tenant_email_lookups', field: 'tenantId' },
  { col: 'tenant_features', field: 'tenantId' },
  { col: 'tenant_devices', field: 'tenantId' },
  { col: 'platform_subscriptions', field: 'tenantId' },
  { col: 'billing_payments', field: 'tenantId' },
  { col: 'impersonation_sessions', field: 'tenantId' },
  { col: 'sign_up_leads', field: 'tenantId' },
  { col: 'payout_index', field: 'tenantId' },
  { col: 'domains', field: 'tenantId' },
  { col: 'platform_api_keys', field: 'tenantId' },
];

/** Walk a doc's subtree, counting docs per collection path. */
async function walk(ref: DocumentReference, out: Map<string, number>, depth = 0): Promise<number> {
  let total = 0;
  const cols = await ref.listCollections();
  for (const col of cols) {
    const snap = await col.get();
    const key = col.path.replace(/\/[^/]+\//g, '/*/');
    out.set(key, (out.get(key) ?? 0) + snap.size);
    total += snap.size;
    if (depth < 3) {
      for (const d of snap.docs) {
        total += await walk(d.ref, out, depth + 1);
      }
    }
  }
  return total;
}

async function main() {
  const slug = arg('slug');
  const tenantId = arg('tenant');
  if (!slug && !tenantId) {
    console.error('Pass --slug=<slug> or --tenant=<tenantId>');
    process.exit(1);
  }

  // ── 1. Resolve the tenant ────────────────────────────────────────────────
  let tenantDoc;
  if (tenantId) {
    tenantDoc = await appDb().collection('tenants').doc(tenantId).get();
    if (!tenantDoc.exists) {
      console.error(`No tenant with id ${tenantId}`);
      process.exit(1);
    }
  } else {
    const snap = await appDb().collection('tenants').where('slug', '==', slug).get();
    if (snap.empty) {
      console.error(`No tenant with slug ${slug}`);
      process.exit(1);
    }
    if (snap.size > 1) {
      console.error(`AMBIGUOUS: ${snap.size} tenants share slug ${slug}: ${snap.docs.map((d) => d.id).join(', ')}`);
      process.exit(1);
    }
    tenantDoc = snap.docs[0];
  }

  const t = tenantDoc.data() as any;
  const id = tenantDoc.id;

  console.log('═══ TENANT ═══');
  console.log(
    JSON.stringify(
      {
        id,
        slug: t.slug,
        name: t.name,
        status: t.status,
        ownerEmail: t.ownerEmail,
        createdAt: t.createdAt?.toDate?.()?.toISOString?.() ?? t.createdAt ?? null,
        trialEndsAt: t.trialEndsAt?.toDate?.()?.toISOString?.() ?? null,
        archivedAt: t.archivedAt?.toDate?.()?.toISOString?.() ?? null,
        lastActivityAt: t.lastActivityAt?.toDate?.()?.toISOString?.() ?? null,
      },
      null,
      2,
    ),
  );

  // ── 2. Subtree ───────────────────────────────────────────────────────────
  console.log('\n═══ FIRESTORE SUBTREE (tenants/' + id + ') ═══');
  const counts = new Map<string, number>();
  const total = await walk(tenantDoc.ref, counts);
  const rows = [...counts.entries()].sort((a, b) => b[1] - a[1]);
  if (rows.length === 0) {
    console.log('  (no subcollections)');
  }
  for (const [p, n] of rows) {
    console.log(`  ${String(n).padStart(6)}  ${p}`);
  }
  console.log(`  ${'─'.repeat(6)}`);
  console.log(`  ${String(total).padStart(6)}  TOTAL descendant docs`);

  // ── 3. Root-level references ─────────────────────────────────────────────
  console.log('\n═══ ROOT-LEVEL REFERENCES ═══');
  for (const { col, field } of TENANT_SCOPED_ROOTS) {
    try {
      const snap = await appDb().collection(col).where(field, '==', id).get();
      if (snap.size > 0) {
        console.log(`  ${String(snap.size).padStart(6)}  ${col} (${field} == ${id})`);
        for (const d of snap.docs.slice(0, 5)) {
          const x = d.data() as any;
          console.log(
            `           · ${d.id} ${JSON.stringify(x).slice(0, 160)}`,
          );
        }
        if (snap.size > 5) console.log(`           · … ${snap.size - 5} more`);
      } else {
        console.log(`  ${String(0).padStart(6)}  ${col}`);
      }
    } catch (e) {
      console.log(`  ERROR  ${col}: ${(e as Error).message}`);
    }
  }

  // Audit logs reference the tenant as targetId.
  const auditSnap = await appDb().collection('platform_audit_logs').where('targetId', '==', id).get();
  console.log(`  ${String(auditSnap.size).padStart(6)}  platform_audit_logs (targetId == ${id})`);

  // Super admins may carry a tenants[] scope array.
  const saSnap = await appDb().collection('platform_super_admins').get();
  const scoped = saSnap.docs.filter((d) => {
    const x = d.data() as any;
    return Array.isArray(x.tenants) && x.tenants.some((v: any) => v === id || v?.tenantId === id);
  });
  console.log(`  ${String(scoped.length).padStart(6)}  platform_super_admins scoped to this tenant`);
  for (const d of scoped) console.log(`           · ${d.id} ${(d.data() as any).email}`);

  // ── 4. Firebase Auth ─────────────────────────────────────────────────────
  console.log('\n═══ FIREBASE AUTH USERS ═══');
  const matches: Array<{ uid: string; email?: string; claims: any; disabled: boolean }> = [];
  let pageToken: string | undefined;
  let scanned = 0;
  do {
    const page = await adminAuth().listUsers(1000, pageToken);
    scanned += page.users.length;
    for (const u of page.users) {
      const c = (u.customClaims ?? {}) as any;
      if (c.tenantId === id || u.email?.toLowerCase() === String(t.ownerEmail).toLowerCase()) {
        matches.push({ uid: u.uid, email: u.email, claims: c, disabled: u.disabled });
      }
    }
    pageToken = page.pageToken;
  } while (pageToken);

  console.log(`  scanned ${scanned} auth users; ${matches.length} match this tenant`);
  for (const m of matches) {
    console.log(`   · ${m.uid}  ${m.email ?? '(no email)'}  disabled=${m.disabled}  claims=${JSON.stringify(m.claims)}`);
  }

  // ── 5. Storage hint ──────────────────────────────────────────────────────
  console.log('\n═══ NOTE ═══');
  console.log('  Cloud Storage objects under this tenant are NOT counted here.');

  process.exit(0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
