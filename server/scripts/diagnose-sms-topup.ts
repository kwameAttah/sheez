#!/usr/bin/env tsx
/**
 * READ-ONLY diagnostic: which Paystack account does an SMS-wallet top-up collect
 * into, and did any top-ups get paid for but never credited?
 *
 * Written to prove out the bug where `smsConfigService.getRaw()` resolved
 * `tenant.paystackKey ?? central.paystackKey`, so a store with its OWN keys on
 * file topped up its SMS wallet on its OWN Paystack account — Sheez handed
 * out SMS credit for money it never received. If those own keys were test keys,
 * the checkout ran in Paystack's sandbox (the TEST badge) and a fake payment
 * minted real, spendable credit.
 *
 * DECRYPTS NOTHING and prints no key material. It only asks whether keys are
 * PRESENT, which is all the routing ever depended on. Test-vs-live is already
 * shown in-app: System console → API keys → Platform Paystack gateway.
 *
 * Usage:
 *   cd server && npx tsx scripts/diagnose-sms-topup.ts              # every tenant
 *   cd server && npx tsx scripts/diagnose-sms-topup.ts --tenant=<id|slug>
 */
import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';

const present = (v: unknown) => typeof v === 'string' && v.length > 0;

async function main() {
  const arg = process.argv.find((a) => a.startsWith('--tenant='));
  const wanted = arg ? arg.split('=')[1] : null;

  // ── The central Sheez gateway ──────────────────────────────────────────
  const platformSnap = await appDb().collection('platform_config').doc('singleton').get();
  const rawGateway = platformSnap.exists
    ? (platformSnap.data() as Record<string, unknown>).paystackGatewayKeys
    : null;
  const gateway = (
    typeof rawGateway === 'string' ? JSON.parse(rawGateway) : rawGateway || {}
  ) as Record<string, unknown>;

  const centralEnabled = gateway.isEnabled === true;
  const centralHasKeys = present(gateway.publicKey) && present(gateway.secretKey);

  console.log('\n═══ CENTRAL Sheez Paystack gateway (platform_config/singleton) ═══');
  console.log(`  enabled        : ${centralEnabled}`);
  console.log(`  keys on file   : ${centralHasKeys ? 'yes' : 'NO'}`);
  console.log(`  webhook secret : ${present(gateway.webhookSecret) ? 'set' : 'NOT SET'}`);
  console.log('  (live vs test: System console → API keys → Platform Paystack gateway)');

  // ── Per tenant ──────────────────────────────────────────────────────────────
  const tenantsSnap = await appDb().collection('tenants').get();
  const tenants = tenantsSnap.docs.filter((d) => {
    if (!wanted) return true;
    const slug = (d.data() as { slug?: string }).slug;
    return d.id === wanted || slug === wanted;
  });

  console.log(`\n═══ TENANTS (${tenants.length}) ═══`);

  let leaking = 0;
  let orphanedTopUps = 0;

  for (const t of tenants) {
    const data = t.data() as { slug?: string; name?: string };
    const cfgSnap = await t.ref.collection('sms_config').doc('config').get();
    const cfg = (cfgSnap.exists ? cfgSnap.data() : {}) as Record<string, unknown>;

    const hasOwnKeys =
      present(cfg.paystackPublicKey) && present(cfg.paystackSecretKey);
    const paystackMode = (cfg.paystackMode as string) ?? '(unset — legacy)';

    const walletSnap = await t.ref.collection('sms_wallet').doc('wallet').get();
    const balance = walletSnap.exists
      ? ((walletSnap.data() as { balanceCents?: number }).balanceCents ?? 0) / 100
      : 0;

    const topUps = await t.ref
      .collection('sms_wallet_transactions')
      .where('type', '==', 'TOP_UP')
      .get();
    const byStatus = { SUCCESS: 0, PENDING: 0, FAILED: 0 } as Record<string, number>;
    for (const d of topUps.docs) {
      const s = (d.data() as { paystackStatus?: string }).paystackStatus ?? 'PENDING';
      byStatus[s] = (byStatus[s] ?? 0) + 1;
    }
    orphanedTopUps += byStatus.PENDING ?? 0;

    // Where a top-up USED to collect: the tenant's own key won whenever one was on
    // file; central was only ever the fallback.
    const wentToStore = hasOwnKeys && centralEnabled;
    if (wentToStore) leaking++;

    console.log(`\n  ${data.name ?? '—'}  (slug: ${data.slug ?? '—'}, id: ${t.id})`);
    console.log(`    own Paystack keys  : ${hasOwnKeys ? 'YES' : 'no'}`);
    console.log(`    paystackMode       : ${paystackMode}   (storefront orders only)`);
    console.log(`    SMS wallet balance : GHS ${balance.toFixed(2)}`);
    console.log(
      `    top-ups            : ${byStatus.SUCCESS ?? 0} credited, ` +
        `${byStatus.PENDING ?? 0} PENDING, ${byStatus.FAILED ?? 0} failed`,
    );
    console.log(
      `    top-up collected into → before: ${
        !centralEnabled
          ? 'BLOCKED (central disabled)'
          : wentToStore
            ? "THE STORE'S OWN Paystack account  ← wrong"
            : 'central Sheez'
      }`,
    );
    console.log(`                            after : ${
      !centralEnabled ? 'BLOCKED (central disabled)' : 'central Sheez (always)'
    }`);
  }

  console.log('\n═══ SUMMARY ═══');
  console.log(
    `  ${leaking} of ${tenants.length} tenant(s) had SMS top-ups collecting into their OWN\n` +
      '  Paystack account instead of Sheez. Fixed: top-ups now always resolve the\n' +
      '  central gateway (smsConfigService.getWalletPaystackKeys).',
  );
  console.log(
    `  ${orphanedTopUps} top-up(s) sit PENDING — started, possibly paid, never credited.\n` +
      '  The webhook backstop threw (no tenant context) and the charge carried no\n' +
      '  tenantId, so only the customer tapping "Verify payment" ever completed one.\n' +
      '  Fixed: the charge now carries tenantId and the webhook credits the wallet.',
  );
  console.log('');
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error('diagnose-sms-topup failed:', err);
    process.exit(1);
  });
