#!/usr/bin/env tsx
/**
 * Seed customers into a tenant from a CSV/tab file.
 *
 * Reuses the app's own `customerService.bulkCreate`, so imported rows get the
 * exact same treatment as the in-app "Bulk import": de-dupe by normalized phone
 * (existing numbers are skipped, so re-runs are safe), `smsOptIn: true`, and the
 * standard customer-doc defaults. Optionally tags every imported customer into a
 * customer group (`--group`), which also mirrors as a GROUP_BASED SMS segment so
 * the batch is immediately usable as a campaign audience.
 *
 * The input file is NEVER committed — it's real customer PII. Keep it outside
 * the repo (e.g. ~/Downloads) and pass its path with --file.
 *
 * Column headers are matched flexibly (case/space-insensitive):
 *   name  ← Name | Customer Name | Full Name | Customer
 *   phone ← Phone | Phone Number | Mobile | Tel | Telephone
 *   plus optional: email, address/defaultAddress, landmark, notes, workplace
 *
 * Credentials: needs access to the sheez Firestore (named DB `default`) —
 * either `gcloud auth application-default login` (account owusuphilip98@gmail.com)
 * or `GOOGLE_APPLICATION_CREDENTIALS` pointing at a sheez service-account JSON.
 *
 * Usage (from foodBase-flutter/server):
 *   npx tsx scripts/seed-customers.ts --tenant=smoovie --file=~/Downloads/contacts.clean.csv
 *   npx tsx scripts/seed-customers.ts --tenant=smoovie --file=./contacts.clean.csv --group="Imported contacts"
 *   npx tsx scripts/seed-customers.ts --tenant=smoovie --file=./contacts.clean.csv --dry-run
 *
 * Flags:
 *   --tenant=<slug|id>   target tenant (required)
 *   --file=<path>        CSV file with Name,Phone columns (required)
 *   --group=<name>       find-or-create this group and tag every imported customer (optional)
 *   --dry-run            parse + preview only; writes nothing (optional)
 */

import 'dotenv/config';
import fs from 'fs';
import os from 'os';
import path from 'path';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { customerService } from '../src/services/customer.service.js';
import { customerGroupService } from '../src/services/customer-group.service.js';

// ── args ─────────────────────────────────────────────────────────────────────
function parseArgs(argv: string[]) {
  const out: { tenant?: string; file?: string; group?: string; dryRun: boolean } = {
    dryRun: false,
  };
  for (const a of argv) {
    if (a === '--dry-run') out.dryRun = true;
    else if (a.startsWith('--tenant=')) out.tenant = a.slice('--tenant='.length);
    else if (a.startsWith('--file=')) out.file = a.slice('--file='.length);
    else if (a.startsWith('--group=')) out.group = a.slice('--group='.length);
  }
  return out;
}

function expandHome(p: string): string {
  return p.startsWith('~') ? path.join(os.homedir(), p.slice(1)) : p;
}

// ── CSV (quote/CRLF/BOM aware) ────────────────────────────────────────────────
function parseCsv(text: string): Array<Record<string, string>> {
  const clean = text.replace(/^﻿/, '');
  const rows: string[][] = [];
  let field = '';
  let row: string[] = [];
  let inQuotes = false;
  for (let i = 0; i < clean.length; i++) {
    const c = clean[i];
    if (inQuotes) {
      if (c === '"') {
        if (clean[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field += c;
      }
    } else if (c === '"') {
      inQuotes = true;
    } else if (c === ',') {
      row.push(field);
      field = '';
    } else if (c === '\n') {
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
    } else if (c !== '\r') {
      field += c;
    }
  }
  if (field.length > 0 || row.length > 0) {
    row.push(field);
    rows.push(row);
  }
  if (rows.length === 0) return [];
  const header = rows[0].map((h) => h.trim());
  return rows
    .slice(1)
    .filter((r) => r.some((c) => c.trim() !== ''))
    .map((r) => {
      const o: Record<string, string> = {};
      header.forEach((h, idx) => (o[h] = (r[idx] ?? '').trim()));
      return o;
    });
}

// Same header aliases as the in-app importer (customers.routes.ts).
function mapHeaders(raw: Record<string, string>) {
  const out: {
    name?: string;
    phone?: string;
    email?: string;
    defaultAddress?: string;
    landmark?: string;
    notes?: string;
    workplace?: string;
  } = {};
  for (const [key, value] of Object.entries(raw)) {
    const k = key.toLowerCase().replace(/[_\s]+/g, '');
    const val = value != null ? String(value).trim() : undefined;
    if (['name', 'customername', 'fullname', 'customer'].includes(k)) out.name = val;
    else if (['phone', 'phonenumber', 'mobile', 'mobilenumber', 'tel', 'telephone'].includes(k))
      out.phone = val;
    else if (['email', 'emailaddress', 'mail'].includes(k)) out.email = val;
    else if (['address', 'defaultaddress', 'customeraddress'].includes(k)) out.defaultAddress = val;
    else if (['landmark', 'nearestlandmark'].includes(k)) out.landmark = val;
    else if (['notes', 'note', 'comment', 'comments'].includes(k)) out.notes = val;
    else if (['workplace', 'company', 'work', 'employer'].includes(k)) out.workplace = val;
  }
  return out;
}

// ── tenant + group resolution (Firestore only; no Postgres needed) ────────────
async function resolveTenant(arg: string): Promise<{ tenantId: string; tenantSlug: string }> {
  const bySlug = await appDb().collection('tenants').where('slug', '==', arg).limit(1).get();
  if (!bySlug.empty) return { tenantId: bySlug.docs[0].id, tenantSlug: arg };
  const byId = await appDb().collection('tenants').doc(arg).get();
  if (byId.exists) {
    const slug = (byId.data() as { slug?: string } | undefined)?.slug ?? arg;
    return { tenantId: byId.id, tenantSlug: slug };
  }
  throw new Error(`Tenant not found by slug or id: "${arg}"`);
}

async function findOrCreateGroup(name: string): Promise<string> {
  const existing = await customerGroupService.list();
  const hit = existing.find((g) => g.name.toLowerCase() === name.toLowerCase());
  if (hit) return hit.id;
  const created = await customerGroupService.create({ name });
  return created.id;
}

// ── main ─────────────────────────────────────────────────────────────────────
async function main() {
  const { tenant, file, group, dryRun } = parseArgs(process.argv.slice(2));
  if (!tenant || !file) {
    console.error(
      'Usage: tsx scripts/seed-customers.ts --tenant=<slug|id> --file=<path.csv> [--group=<name>] [--dry-run]',
    );
    process.exit(1);
  }

  const filePath = expandHome(file);
  if (!fs.existsSync(filePath)) throw new Error(`File not found: ${filePath}`);
  const parsed = parseCsv(fs.readFileSync(filePath, 'utf8')).map((raw, i) => ({
    row: i + 2, // +2: row 1 is header, data starts at row 2
    ...mapHeaders(raw),
  }));
  if (parsed.length === 0) throw new Error('File has no data rows.');

  const { tenantId, tenantSlug } = await resolveTenant(tenant);
  const missing = parsed.filter((r) => !r.name || !r.phone);

  console.log(`File   : ${filePath}`);
  console.log(`Tenant : ${tenantSlug} (${tenantId})`);
  console.log(`Rows   : ${parsed.length}  (${missing.length} missing name/phone — would be skipped)`);
  if (group) console.log(`Group  : "${group}"`);
  console.log('');

  await tenantStorage.run({ tenantId, tenantSlug }, async () => {
    if (dryRun) {
      console.log('── DRY RUN (no writes) ──');
      for (const r of parsed) {
        const flag = !r.name || !r.phone ? '  ✗ (missing name/phone)' : '';
        console.log(`  row ${String(r.row).padStart(3)}  ${(r.name ?? '').padEnd(28)} ${r.phone ?? ''}${flag}`);
      }
      console.log(`\nDry run only — re-run without --dry-run to write ${parsed.length - missing.length} customers.`);
      return;
    }

    let groupIds: string[] | undefined;
    if (group) {
      const id = await findOrCreateGroup(group);
      groupIds = [id];
      console.log(`Group "${group}" → ${id}`);
    }

    const result = await customerService.bulkCreate(parsed, { groupIds });
    console.log('');
    console.log(`created           : ${result.created}`);
    console.log(`skipped (existing): ${result.skipped}`);
    console.log(`errors            : ${result.errors.length}`);
    for (const e of result.errors) console.log(`     row ${e.row}: ${e.message}`);
  });
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error('\nSeed failed:', err instanceof Error ? err.message : err);
    process.exit(1);
  });
