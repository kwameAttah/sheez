#!/usr/bin/env tsx
/**
 * One-off: recover the customer's checkout note onto sales that were settled
 * BEFORE `settleOnlineOrder` started copying it.
 *
 * The note has always lived on the delivery order (`customerNotes`); the sale
 * it settled into never carried it, so the Sales page — the only screen left
 * once an order is closed — had nothing to show. Going forward the settle path
 * writes it; this fills in what is already closed.
 *
 * Safe to re-run: it only ever ADDS `customerNotes` to a sale that lacks it,
 * and only from that sale's own `sourceDeliveryOrderId`. It touches no other
 * field, and a sale whose source order has no note is left alone (so the field
 * stays absent rather than being written as an empty string).
 *
 * Usage:
 *   cd server && npx tsx scripts/backfill-sale-customer-notes.ts [--dry-run]
 *   cd server && npx tsx scripts/backfill-sale-customer-notes.ts --tenant=<id>
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS → sheez SA JSON).
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';

const PAGE = 300;

function arg(name: string): string | undefined {
  const hit = process.argv.find((a) => a.startsWith(`--${name}=`));
  return hit ? hit.slice(name.length + 3) : undefined;
}

async function main() {
  const dryRun = process.argv.includes('--dry-run');
  const only = arg('tenant');
  console.log(dryRun ? 'DRY RUN — no writes.\n' : 'LIVE — writing.\n');

  const tenants = await appDb().collection('tenants').get();
  let totalFilled = 0;
  for (const t of tenants.docs) {
    if (only && t.id !== only) continue;
    const salesCol = appDb().collection('tenants').doc(t.id).collection('sales');

    // `orderBy` on the field is how Firestore says "only docs that HAVE it":
    // a walk-in sale has no `sourceDeliveryOrderId` and is never read here, so
    // this is not a full-collection scan.
    let cursor: FirebaseFirestore.QueryDocumentSnapshot | null = null;
    let scanned = 0;
    let filled = 0;
    let alreadyHad = 0;
    let sourceGone = 0;
    for (;;) {
      let q = salesCol.orderBy('sourceDeliveryOrderId').limit(PAGE);
      if (cursor) q = q.startAfter(cursor);
      const snap = await q.get();
      if (snap.empty) break;
      cursor = snap.docs[snap.docs.length - 1];

      for (const d of snap.docs) {
        scanned++;
        const sale = d.data() as {
          sourceDeliveryOrderId?: string;
          customerNotes?: string | null;
          receiptNumber?: string;
        };
        if (sale.customerNotes != null) {
          alreadyHad++;
          continue;
        }
        if (!sale.sourceDeliveryOrderId) continue;

        const orderSnap = await appDb()
          .collection('tenants')
          .doc(t.id)
          .collection('delivery_orders')
          .doc(sale.sourceDeliveryOrderId)
          .get();
        if (!orderSnap.exists) {
          sourceGone++;
          continue;
        }
        const note = (orderSnap.data() as { customerNotes?: string | null })
          .customerNotes;
        if (!note || !note.trim()) continue;

        console.log(
          `  ${sale.receiptNumber ?? d.id}: ${JSON.stringify(note.slice(0, 80))}`
        );
        if (!dryRun) await d.ref.update({ customerNotes: note });
        filled++;
      }
      if (snap.size < PAGE) break;
    }

    if (scanned > 0) {
      console.log(
        `${t.id}: ${scanned} online-settled sale(s) — ${filled} filled, ` +
          `${alreadyHad} already had one, ${sourceGone} source order missing\n`
      );
    }
    totalFilled += filled;
  }
  console.log(`${dryRun ? 'Would fill' : 'Filled'} ${totalFilled} sale(s).`);
}

main()
  .then(() => process.exit(0))
  .catch((e) => {
    console.error(e);
    process.exit(1);
  });
