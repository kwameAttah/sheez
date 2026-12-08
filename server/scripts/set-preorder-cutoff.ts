#!/usr/bin/env tsx
/**
 * Retune a private-ordering link's ORDER and/or CANCEL cutoffs across weekdays.
 *
 * The cutoffs are the single most common cause of "customers can't order for
 * tomorrow" support tickets: the day is open and its menu is correct, but the
 * deadline (`daysBefore` days before the delivery day, at `time`) has already
 * passed. Smoovie shipped with order = 1 day before @ 18:00, so a customer
 * browsing at 8pm found tomorrow greyed out.
 *
 * Writes the same `availability[DAY].orderCutoff` / `.cancelCutoff` shape the
 * Weekly tab writes — this is a convenience for support, not a new mechanism.
 *
 * WATCH THE FREE-CANCEL WINDOW. Refunds are 100% before the cancel cutoff and
 * `afterCutoffPct` after it, so a cancel cutoff that falls EARLIER than the
 * order cutoff creates a trap: a customer who orders inside that gap is past
 * the free-cancel line the moment they pay. The script refuses to widen such a
 * gap unless you pass ALLOW_CANCEL_GAP=1.
 *
 * Usage:
 *   cd server
 *   TENANT=smoovie LINK="Smoovie Daily Menu" ORDER=1@22:00 DRY_RUN=1 \
 *     npx tsx scripts/set-preorder-cutoff.ts
 *   TENANT=smoovie LINK="Smoovie Daily Menu" ORDER=1@22:00 CANCEL=1@22:00 \
 *     npx tsx scripts/set-preorder-cutoff.ts
 *
 * Env:
 *   TENANT   tenant slug                                    (required)
 *   LINK     private link name                              (required)
 *   ORDER    new order cutoff as `daysBefore@HH:mm`         (optional)
 *   CANCEL   new cancel cutoff as `daysBefore@HH:mm`        (optional)
 *   DAYS     comma-separated weekdays to touch, default all (e.g. MON,TUE)
 *   DRY_RUN  1 = print the diff, write nothing
 *   ALLOW_CANCEL_GAP  1 = permit a cancel cutoff before the order cutoff
 *
 * Idempotent. Requires sheez ADC with Firestore write access.
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const WEEKDAYS = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'] as const;
type Weekday = (typeof WEEKDAYS)[number];

interface Cutoff {
  daysBefore: number;
  time: string;
}

const DRY = process.env.DRY_RUN === '1';
const ALLOW_GAP = process.env.ALLOW_CANCEL_GAP === '1';

/** `1@22:00` -> {daysBefore: 1, time: '22:00'}, validated like the server does. */
function parseCutoff(raw: string | undefined, label: string): Cutoff | null {
  if (!raw) return null;
  const m = /^(\d+)@([01]\d|2[0-3]):([0-5]\d)$/.exec(raw.trim());
  if (!m) throw new Error(`${label}: expected \`daysBefore@HH:mm\` (24h), got "${raw}"`);
  const daysBefore = Number(m[1]);
  if (daysBefore > 30) throw new Error(`${label}: daysBefore must be 0..30`);
  return { daysBefore, time: `${m[2]}:${m[3]}` };
}

/** Minutes relative to midnight of the delivery day (negative = earlier). */
function offsetMinutes(c: Cutoff): number {
  const [hh, mm] = c.time.split(':').map(Number);
  return -c.daysBefore * 1440 + hh * 60 + mm;
}

const fmt = (c: Cutoff) => `${c.daysBefore}d@${c.time}`;
const same = (a: Cutoff, b: Cutoff) => a.daysBefore === b.daysBefore && a.time === b.time;

async function main() {
  const tenantSlug = process.env.TENANT;
  const linkName = process.env.LINK;
  if (!tenantSlug || !linkName) throw new Error('TENANT and LINK are required');

  const order = parseCutoff(process.env.ORDER, 'ORDER');
  const cancel = parseCutoff(process.env.CANCEL, 'CANCEL');
  if (!order && !cancel) throw new Error('Nothing to do — set ORDER and/or CANCEL');

  const days: Weekday[] = process.env.DAYS
    ? process.env.DAYS.split(',').map((d) => {
        const key = d.trim().toUpperCase() as Weekday;
        if (!WEEKDAYS.includes(key)) throw new Error(`DAYS: unknown weekday "${d}"`);
        return key;
      })
    : [...WEEKDAYS];

  const db = appDb();
  const tSnap = await db.collection('tenants').where('slug', '==', tenantSlug).limit(1).get();
  if (tSnap.empty) throw new Error(`Tenant "${tenantSlug}" not found`);
  const root = db.collection('tenants').doc(tSnap.docs[0].id);

  const linksSnap = await root.collection('private_links').get();
  const link = linksSnap.docs.find((d) => (d.data() as any).name === linkName);
  if (!link) {
    throw new Error(
      `Private link "${linkName}" not found. Links present: ` +
        linksSnap.docs.map((d) => `"${(d.data() as any).name}"`).join(', ')
    );
  }

  const availability = { ...((link.data() as any).availability || {}) };
  console.log(`${DRY ? '🧪 DRY RUN — ' : ''}${tenantSlug} / "${linkName}" (${link.id})\n`);

  let changed = 0;
  for (const day of days) {
    const rule = availability[day] || {};
    const beforeOrder: Cutoff = rule.orderCutoff ?? { daysBefore: 1, time: '18:00' };
    const beforeCancel: Cutoff = rule.cancelCutoff ?? { daysBefore: 1, time: '12:00' };
    const afterOrder = order ?? beforeOrder;
    const afterCancel = cancel ?? beforeCancel;

    // A free-cancel line earlier than the order deadline means anyone ordering
    // in the gap is instantly past it — refunded at afterCutoffPct, not 100%.
    const gapBefore = offsetMinutes(beforeOrder) - offsetMinutes(beforeCancel);
    const gapAfter = offsetMinutes(afterOrder) - offsetMinutes(afterCancel);
    if (gapAfter > Math.max(gapBefore, 0) && !ALLOW_GAP) {
      throw new Error(
        `${day}: this would leave a ${Math.round(gapAfter / 60)}h window where a customer ` +
          `can still order but is already past the free-cancel line ` +
          `(order ${fmt(afterOrder)} vs cancel ${fmt(afterCancel)}). ` +
          `Set CANCEL to match, or pass ALLOW_CANCEL_GAP=1 to accept it.`
      );
    }

    const orderSame = same(beforeOrder, afterOrder);
    const cancelSame = same(beforeCancel, afterCancel);
    if (orderSame && cancelSame) {
      console.log(`  ${day}  order ${fmt(afterOrder)} · cancel ${fmt(afterCancel)}  (unchanged)`);
      continue;
    }

    availability[day] = { ...rule, orderCutoff: afterOrder, cancelCutoff: afterCancel };
    console.log(
      `  ${day}  order ${fmt(beforeOrder)}${orderSame ? '' : ` -> ${fmt(afterOrder)}`}` +
        ` · cancel ${fmt(beforeCancel)}${cancelSame ? '' : ` -> ${fmt(afterCancel)}`}`
    );
    changed++;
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
  console.log(`\n✅ done — ${changed} day(s) updated on "${linkName}".`);
}

main().catch((err) => {
  console.error('❌ set-preorder-cutoff failed:', err.message ?? err);
  process.exit(1);
});
