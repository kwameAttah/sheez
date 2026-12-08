#!/usr/bin/env tsx
/**
 * READ-ONLY live watcher for a tenant's SMS wallet ledger.
 *
 * Point it at a tenant, do a top-up in the app, and it prints every state change
 * as it happens. Built to prove out the two top-up bugs end to end:
 *
 *   1. The webhook backstop was dead, so a payment only ever credited the wallet
 *      when the customer came back and tapped "Verify payment". PROOF IT IS FIXED:
 *      pay, then DO NOT tap verify — the balance should credit on its own.
 *
 *   2. Reviving the webhook exposed a double-credit race with /verify. PROOF IT IS
 *      FIXED: tap "Verify payment" afterwards — the balance must NOT move again.
 *
 * Decrypts nothing and prints no key material.
 *
 * Usage: cd server && npx tsx scripts/watch-sms-wallet.ts --tenant=smoovie
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';

const POLL_MS = 2500;

interface TxnView {
  ref: string;
  status: string;
  amount: number;
  balanceAfter: number;
  isTest: boolean;
}

function stamp(): string {
  return new Date().toISOString().slice(11, 19);
}

async function main() {
  const arg = process.argv.find((a) => a.startsWith('--tenant='));
  const wanted = arg ? arg.split('=')[1] : 'smoovie';

  const tenantsSnap = await appDb().collection('tenants').get();
  const tenant = tenantsSnap.docs.find(
    (d) => d.id === wanted || (d.data() as { slug?: string }).slug === wanted,
  );
  if (!tenant) throw new Error(`No tenant matching "${wanted}"`);

  const name = (tenant.data() as { name?: string }).name ?? wanted;
  console.log(`\n👀 Watching SMS wallet for ${name} (${tenant.id})`);
  console.log('   Do the top-up now. Ctrl-C to stop.\n');

  let lastBalance: number | null = null;
  const seen = new Map<string, TxnView>();
  let creditsObserved = 0;

  for (;;) {
    const walletSnap = await tenant.ref.collection('sms_wallet').doc('wallet').get();
    const balance = walletSnap.exists
      ? ((walletSnap.data() as { balanceCents?: number }).balanceCents ?? 0) / 100
      : 0;

    const txnSnap = await tenant.ref
      .collection('sms_wallet_transactions')
      .where('type', '==', 'TOP_UP')
      .get();

    for (const d of txnSnap.docs) {
      const x = d.data() as {
        paystackReference?: string;
        paystackStatus?: string;
        amountCents?: number;
        balanceAfterCents?: number;
        isTest?: boolean;
      };
      const view: TxnView = {
        ref: x.paystackReference ?? d.id,
        status: x.paystackStatus ?? 'PENDING',
        amount: (x.amountCents ?? 0) / 100,
        balanceAfter: (x.balanceAfterCents ?? 0) / 100,
        isTest: x.isTest === true,
      };
      const before = seen.get(d.id);

      if (!before) {
        // Only announce transactions that appear while we are watching.
        if (seen.size > 0 || lastBalance !== null) {
          console.log(
            `[${stamp()}] ▸ TOP-UP STARTED  GHS ${view.amount.toFixed(2)}  ` +
              `${view.isTest ? '(TEST keys — no real money)' : '(LIVE)'}\n` +
              `             ref ${view.ref}  status ${view.status}`,
          );
        }
      } else if (before.status !== view.status) {
        console.log(
          `[${stamp()}] ▸ ${before.status} → ${view.status}   ref ${view.ref}`,
        );
        if (view.status === 'SUCCESS') creditsObserved++;
      }
      seen.set(d.id, view);
    }

    if (lastBalance !== null && balance !== lastBalance) {
      const delta = balance - lastBalance;
      console.log(
        `[${stamp()}] 💰 BALANCE ${lastBalance.toFixed(2)} → ${balance.toFixed(2)}  ` +
          `(${delta >= 0 ? '+' : ''}${delta.toFixed(2)})   credits seen: ${creditsObserved}`,
      );
      if (creditsObserved > 1) {
        console.log('             ❌ DOUBLE CREDIT — one payment credited more than once.');
      }
    }
    if (lastBalance === null) {
      console.log(`[${stamp()}] baseline balance: GHS ${balance.toFixed(2)}`);
    }
    lastBalance = balance;

    await new Promise((r) => setTimeout(r, POLL_MS));
  }
}

main().catch((err) => {
  console.error('watch-sms-wallet failed:', err);
  process.exit(1);
});
