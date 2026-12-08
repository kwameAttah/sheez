#!/usr/bin/env tsx
/**
 * Prove the CENTRAL Paystack account can actually pay out.
 *
 * Automatic payouts collect a tenant's online orders into the central Sheez
 * Paystack account and then transfer the balance to the shop's mobile-money
 * number (functions/src/triggers/payout-sweep.ts → /api/internal/payout/sweep →
 * payout.service.ts → paystackService.initiateTransfer).
 *
 * That whole path is dead unless the central Paystack business has **Transfers
 * enabled** and **transfer OTP disabled** — both are Paystack *dashboard*
 * settings, invisible to this codebase. Switching a tenant to CENTRAL before
 * confirming them parks the shop's takings in Sheez's account with no way
 * to sweep them out, so this script confirms them for real.
 *
 * There is NO fully read-only way to prove it: `GET /balance` only proves the key
 * works. So:
 *
 *   STAGE 1  GET /balance                      read-only. Key valid + balance.
 *   STAGE 2  POST /transferrecipient           creates a recipient record. No money moves.
 *   STAGE 3  POST /transfer, amount > balance  ← the trick: a deliberately
 *            over-balance transfer. If Transfers is DISABLED Paystack rejects with
 *            the third-party-payouts error; if ENABLED it rejects with insufficient
 *            balance. Either way it CANNOT move money, and we learn the answer.
 *   STAGE 4  POST /transfer, real small amount (LIVE_TRANSFER=1, default GHS 1)
 *            The only way to prove OTP is off. If OTP is still ON, Paystack returns
 *            status 'otp' and we do NOT finalize — so no money moves. If OTP is OFF,
 *            the transfer really goes (to the momo you pass in, so it isn't lost).
 *
 * Usage:
 *   cd server
 *   MOMO_NETWORK=MTN MOMO_PHONE=0244000000 MOMO_NAME="Smoovie Owner" \
 *     npx tsx scripts/test-paystack-transfers.ts
 *
 *   # then, to also prove OTP is disabled (moves GHS 1):
 *   MOMO_NETWORK=... MOMO_PHONE=... MOMO_NAME=... LIVE_TRANSFER=1 [AMOUNT_GHS=1] \
 *     npx tsx scripts/test-paystack-transfers.ts
 *
 * Requires sheez ADC + ENCRYPTION_KEY (to decrypt the central secret key).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import axios from 'axios';
import { appDb } from '../src/lib/firestore.js';
import { smsConfigService } from '../src/services/sms-config.service.js';
import { paystackService } from '../src/services/paystack.service.js';

const BASE = 'https://api.paystack.co';

const NETWORK = (process.env.MOMO_NETWORK || '').toUpperCase(); // MTN | VOD | ATL
const PHONE = (process.env.MOMO_PHONE || '').replace(/\s+/g, '');
const NAME = process.env.MOMO_NAME || '';
const LIVE = process.env.LIVE_TRANSFER === '1';
const AMOUNT_GHS = Number(process.env.AMOUNT_GHS || 1);

const ok = (m: string) => console.log(`  ✅ ${m}`);
const bad = (m: string) => console.log(`  ❌ ${m}`);
const info = (m: string) => console.log(`     ${m}`);

/** Paystack's "you're not allowed to do transfers" family of errors. */
function isTransfersDisabled(msg: string): boolean {
  return /third party payout|not allowed to (perform|initiate) transfer|transfer.*not (available|enabled)|starter business|cannot initiate/i
    .test(msg);
}
/** Paystack's "you don't have the money" family — implies transfers ARE permitted. */
function isInsufficientBalance(msg: string): boolean {
  return /insufficient|balance is not enough|not enough balance|exceeds your balance/i.test(msg);
}

async function main() {
  console.log('=== Paystack CENTRAL account — payout readiness ===\n');

  const secret = await smsConfigService.getCentralPaystackSecret();
  if (!secret) {
    bad('The CENTRAL Paystack gateway has no secret key on file.');
    // Diagnose precisely — presence booleans only, never the values.
    const snap = await appDb().collection('platform_config').doc('singleton').get();
    const raw = snap.exists
      ? (snap.data() as Record<string, unknown>).paystackGatewayKeys
      : null;
    const keys: Record<string, unknown> =
      typeof raw === 'string' ? JSON.parse(raw) : ((raw as Record<string, unknown>) ?? {});
    info(`platform_config/singleton exists: ${snap.exists}`);
    info(`paystackGatewayKeys present     : ${raw != null}`);
    info(`  isEnabled                     : ${keys.isEnabled ?? '(unset)'}`);
    info(`  publicKey on file             : ${!!keys.publicKey}`);
    info(`  secretKey on file             : ${!!keys.secretKey}`);
    info(`  webhookSecret on file         : ${!!keys.webhookSecret}`);
    console.log(
      '\n❌ Automatic payouts collect into this central account and sweep OUT of it.\n' +
        '   With no central keys it cannot collect OR pay out, so a tenant switched to\n' +
        '   CENTRAL would simply stop being able to take online payments.\n' +
        '   Set the central Paystack keys first (super-admin → platform Paystack gateway),\n' +
        '   then enable Transfers + disable transfer OTP on that Paystack business.',
    );
    process.exit(1);
  }
  ok(`central secret key on file (${secret.slice(0, 7)}…, ${secret.startsWith('sk_live') ? 'LIVE' : 'TEST'} mode)`);

  // ── STAGE 1: balance (read-only) ─────────────────────────────────────────────
  console.log('\n-- Stage 1: GET /balance (read-only) --');
  let availableCents = 0;
  try {
    const r = await axios.get(`${BASE}/balance`, {
      headers: { Authorization: `Bearer ${secret}` },
      timeout: 30000,
    });
    const rows: any[] = r.data?.data ?? [];
    if (!rows.length) {
      bad('Paystack returned no balance rows.');
    } else {
      for (const b of rows) {
        info(`${b.currency}: available ${(b.balance / 100).toFixed(2)}`);
        if (b.currency === 'GHS') availableCents = b.balance;
      }
      ok('key is valid and the account responds');
    }
  } catch (e: any) {
    bad(`balance check failed: ${e.response?.data?.message || e.message}`);
    process.exit(1);
  }

  if (!NETWORK || !PHONE || !NAME) {
    console.log(
      '\n⚠️  Stop: set MOMO_NETWORK (MTN|VOD|ATL), MOMO_PHONE and MOMO_NAME to go further.\n' +
        '   Stage 1 alone only proves the key works — NOT that transfers are enabled.',
    );
    process.exit(2);
  }

  // ── STAGE 2: create the transfer recipient (no money moves) ──────────────────
  console.log('\n-- Stage 2: POST /transferrecipient (no money moves) --');
  const rec = await paystackService.createTransferRecipient({
    name: NAME,
    phone: PHONE,
    network: NETWORK as 'MTN' | 'VOD' | 'ATL',
    secretKey: secret,
  });
  if (!rec.success || !rec.recipientCode) {
    bad(`recipient creation failed: ${rec.errorMessage}`);
    info('A momo recipient must be creatable before any payout can work.');
    process.exit(1);
  }
  ok(`recipient created: ${rec.recipientCode}  (${NAME} · ${NETWORK} · ${PHONE})`);

  // ── STAGE 3: over-balance transfer — proves the capability, moves nothing ────
  console.log('\n-- Stage 3: is Transfers ENABLED? (over-balance probe — cannot move money) --');
  const probeCents = availableCents + 100_000_00; // GHS 100,000 above balance
  info(`attempting a deliberately impossible transfer of GHS ${(probeCents / 100).toLocaleString()}`);
  let transfersEnabled: boolean | null = null;
  try {
    const r = await axios.post(
      `${BASE}/transfer`,
      {
        source: 'balance',
        amount: probeCents,
        recipient: rec.recipientCode,
        currency: 'GHS',
        reason: 'sheez payout readiness probe',
        reference: `probe-${Date.now()}`,
      },
      { headers: { Authorization: `Bearer ${secret}` }, timeout: 30000 },
    );
    // Should not succeed. If it somehow did, transfers are certainly enabled.
    transfersEnabled = true;
    bad(`UNEXPECTED: Paystack accepted an over-balance transfer (status=${r.data?.data?.status}).`);
    info('Check the Paystack dashboard — this may have queued a real transfer.');
  } catch (e: any) {
    const msg = e.response?.data?.message || e.message || '';
    info(`Paystack said: "${msg}"`);
    if (isTransfersDisabled(msg)) {
      transfersEnabled = false;
      bad('TRANSFERS ARE NOT ENABLED on the central Paystack account.');
    } else if (isInsufficientBalance(msg)) {
      transfersEnabled = true;
      ok('TRANSFERS ARE ENABLED (rejected on balance, not on permission) — and nothing moved.');
    } else {
      transfersEnabled = null;
      bad('Inconclusive — Paystack rejected it for a reason I do not recognise (see above).');
    }
  }

  if (transfersEnabled === false) {
    console.log(
      '\n❌ DO NOT switch any tenant to CENTRAL yet.\n' +
        '   Enable Transfers on the central Paystack business first (Paystack dashboard →\n' +
        '   Settings → Transfers), then re-run this.',
    );
    process.exit(1);
  }

  // ── STAGE 4: OTP state — the only definitive test, opt-in ────────────────────
  console.log('\n-- Stage 4: is transfer OTP DISABLED? --');
  if (!LIVE) {
    console.log(
      '  ⏭  skipped. This is the ONLY way to prove OTP is off, and it needs a real\n' +
        '     transfer. If OTP is still ON, Paystack replies "otp" and we do NOT finalize,\n' +
        `     so nothing moves. If OTP is OFF, GHS ${AMOUNT_GHS} really goes to ${PHONE}.\n` +
        '     Re-run with LIVE_TRANSFER=1 to check.',
    );
    console.log(
      `\n${transfersEnabled ? '✅' : '⚠️'} Transfers enabled: ${transfersEnabled ?? 'UNKNOWN'} · OTP state: NOT CHECKED`,
    );
    process.exit(transfersEnabled ? 0 : 1);
  }

  const amountCents = Math.round(AMOUNT_GHS * 100);
  if (availableCents < amountCents) {
    bad(`balance is GHS ${(availableCents / 100).toFixed(2)} — not enough for a GHS ${AMOUNT_GHS} test transfer.`);
    info('Top the central account up, or lower AMOUNT_GHS.');
    process.exit(1);
  }
  info(`initiating a REAL transfer of GHS ${AMOUNT_GHS} to ${NAME} (${PHONE})`);
  const t = await paystackService.initiateTransfer({
    recipientCode: rec.recipientCode,
    amountCents,
    reference: `payout-readiness-${Date.now()}`,
    reason: 'Sheez payout readiness test',
    secretKey: secret,
  });

  info(`result: ${JSON.stringify(t)}`);
  if (!t.success) {
    const msg = t.errorMessage || '';
    if (isTransfersDisabled(msg)) bad('Transfers are NOT enabled after all.');
    else bad(`transfer failed: ${msg}`);
    process.exit(1);
  }
  const status = t.status ?? '';
  if (status.toLowerCase() === 'otp') {
    bad('TRANSFER OTP IS STILL ENABLED — the sweep cannot finalize transfers.');
    info('Not finalizing, so no money moved. Disable transfer OTP in the Paystack dashboard');
    info('(Settings → Transfers → turn OTP off), then re-run.');
    process.exit(1);
  }
  ok(`transfer accepted with status "${status}" — Transfers ON and OTP OFF. Payouts can run.`);
  info(`GHS ${AMOUNT_GHS} was really sent to ${PHONE}. Confirm it lands.`);
  console.log('\n✅ The central account is ready to pay out.');
}

main().catch((err) => {
  console.error('❌ test-paystack-transfers failed:', err?.response?.data || err);
  process.exit(1);
});
