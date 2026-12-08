#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for AGENT KEYS (BYA — "bring your AI agent").
 *
 * What this pins, because each rule is the security boundary itself:
 *
 *   1. TENANT BINDING — a key is minted for one store, verify() returns that
 *      store, and the console list never mixes stores.
 *   2. EXPIRY IS ENFORCED AND DISTINGUISHED — an expired key verifies as
 *      {reason: 'expired'} (the middleware's 401 tells the agent to ask for a
 *      fresh key), a revoked/unknown one as {reason: 'invalid'}.
 *   3. LIFECYCLE GATES — keys mint only for TRIAL/ACTIVE stores; TTL is
 *      clamped to the 7-day maximum.
 *   4. THE ALLOWLIST IS THE GATE — the synthetic principal is role ADMIN,
 *      which passes every permission check, so isPathAllowedForAgent() and the
 *      settings body-key whitelist are the ONLY authorization. The matrix
 *      below is the contract.
 *
 * REFUSES to run outside the Firestore emulator:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-agent-keys.ts'
 */

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import {
  AGENT_KEY_MAX_TTL_HOURS,
  agentKeyService,
} from '../src/services/agent-key.service.js';
import {
  AGENT_SETTINGS_KEYS,
  isPathAllowedForAgent,
} from '../src/middleware/agentAuth.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error(
    'Refusing to run: FIRESTORE_EMULATOR_HOST must be set.\n' +
      "Run via: firebase emulators:exec --only firestore --project sheez-app 'npx tsx scripts/test-agent-keys.ts'",
  );
  process.exit(1);
}

const TENANT_A = 'test-agent-keys-a';
const TENANT_B = 'test-agent-keys-b';
const TENANT_SUSPENDED = 'test-agent-keys-suspended';

let pass = 0;
let fail = 0;

function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

async function run() {
  await Promise.all([
    appDb().collection('tenants').doc(TENANT_A).set({ slug: 'agent-a', status: 'TRIAL' }),
    appDb().collection('tenants').doc(TENANT_B).set({ slug: 'agent-b', status: 'ACTIVE' }),
    appDb()
      .collection('tenants')
      .doc(TENANT_SUSPENDED)
      .set({ slug: 'agent-s', status: 'SUSPENDED' }),
  ]);

  // ---- mint + verify -------------------------------------------------------
  const minted = await agentKeyService.create(TENANT_A, 'Onboarding run', undefined, {
    uid: 'op-1',
    email: 'ops@example.com',
  });
  check('raw key carries the fba_ prefix', minted.raw.startsWith('fba_'));
  check('fingerprint never exposes the key', !minted.fingerprint.includes(minted.raw.slice(8, -4)));
  const hours = (minted.expiresAt!.getTime() - Date.now()) / 3_600_000;
  check('default TTL ≈ 72h', hours > 71 && hours <= 72.1, `got ${hours.toFixed(1)}h`);

  const ok = await agentKeyService.verify(minted.raw);
  check('verify returns the bound tenant', ok.key?.tenantId === TENANT_A);

  const bad = await agentKeyService.verify('fba_definitely_not_a_key');
  check('unknown key is invalid', bad.key === null && bad.reason === 'invalid');
  const wrongPrefix = await agentKeyService.verify('fbk_' + 'a'.repeat(48));
  check('non-agent prefix is invalid', wrongPrefix.key === null);

  // ---- TTL clamp + lifecycle gate -----------------------------------------
  const clamped = await agentKeyService.create(TENANT_B, 'Too long', 5000, {
    uid: 'op-1',
  });
  const clampedHours = (clamped.expiresAt!.getTime() - Date.now()) / 3_600_000;
  check(
    `TTL clamped to ${AGENT_KEY_MAX_TTL_HOURS}h`,
    clampedHours <= AGENT_KEY_MAX_TTL_HOURS + 0.1,
    `got ${clampedHours.toFixed(1)}h`,
  );

  let refused = false;
  try {
    await agentKeyService.create(TENANT_SUSPENDED, 'Nope', undefined, { uid: 'op-1' });
  } catch {
    refused = true;
  }
  check('minting refused for a SUSPENDED store', refused);

  // ---- expiry is enforced and distinguished --------------------------------
  await appDb()
    .collection('platform_agent_keys')
    .doc(minted.id)
    .set({ expiresAt: Timestamp.fromDate(new Date(Date.now() - 1000)) }, { merge: true });
  const expired = await agentKeyService.verify(minted.raw);
  check(
    'expired key verifies as expired (not invalid)',
    expired.key === null && expired.reason === 'expired',
  );

  // ---- revoke ---------------------------------------------------------------
  const second = await agentKeyService.create(TENANT_A, 'Second run', 24, { uid: 'op-1' });
  await agentKeyService.revoke(second.id, { uid: 'op-2' });
  const revoked = await agentKeyService.verify(second.raw);
  check('revoked key is invalid', revoked.key === null && revoked.reason === 'invalid');
  const again = await agentKeyService.revoke(second.id, { uid: 'op-2' });
  check('revoke is idempotent', again.revokedAt !== null);

  // ---- tenant binding in the console list -----------------------------------
  const listA = await agentKeyService.listForTenant(TENANT_A);
  check('list excludes revoked keys', listA.every((k) => k.id !== second.id));
  check(
    "list never mixes stores' keys",
    listA.every((k) => k.tenantId === TENANT_A),
  );

  // ---- the allowlist matrix — the contract ----------------------------------
  const allowed: Array<[string, string]> = [
    ['GET', '/agent/manifest'],
    ['GET', '/setup-status'],
    ['GET', '/categories'],
    ['POST', '/categories'],
    ['PUT', '/categories/abc'],
    ['DELETE', '/categories/abc'],
    ['GET', '/products'],
    ['POST', '/products'],
    ['GET', '/products/generate-sku'],
    ['POST', '/products/bulk-import'],
    ['PUT', '/products/xyz'],
    ['DELETE', '/products/xyz'],
    ['GET', '/media'],
    ['POST', '/media/upload'],
    ['DELETE', '/media/xyz'],
    ['GET', '/settings'],
    ['PUT', '/settings'],
    ['POST', '/settings/logo'],
    ['GET', '/customers'],
    ['POST', '/customers/import/commit'],
  ];
  const denied: Array<[string, string]> = [
    ['GET', '/users'],
    ['POST', '/users'],
    ['PUT', '/payment-settings'],
    ['PUT', '/payment-settings/keys'],
    ['GET', '/system/tenants'],
    ['POST', '/system/tenants'],
    ['POST', '/payout/momo'],
    ['PUT', '/payout/config'],
    ['GET', '/sales'],
    ['POST', '/pos/sessions'],
    ['GET', '/subscription'],
    ['POST', '/customers'],
    ['DELETE', '/customers/abc'],
    ['POST', '/customers/import/ocr'],
    ['POST', '/media'],
    ['GET', '/sms/wallet'],
    ['POST', '/sms/campaigns'],
    ['GET', '/reports/sales'],
  ];
  for (const [m, p] of allowed) {
    check(`allowlist permits ${m} ${p}`, isPathAllowedForAgent(m, p));
  }
  for (const [m, p] of denied) {
    check(`allowlist denies ${m} ${p}`, !isPathAllowedForAgent(m, p));
  }

  // ---- settings body-key whitelist ------------------------------------------
  for (const k of ['name', 'receiptHeader', 'receiptFooter', 'taxRate']) {
    check(`settings key allowed: ${k}`, AGENT_SETTINGS_KEYS.has(k));
  }
  for (const k of ['onlinePayEnabled', 'payOnDeliveryEnabled', 'financeModuleEnabled', 'offlineModeEnabled', 'passwordExpiryDays']) {
    check(`settings key denied: ${k}`, !AGENT_SETTINGS_KEYS.has(k));
  }

  console.log(`\n${pass} passed, ${fail} failed`);
  if (fail > 0) process.exit(1);
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
