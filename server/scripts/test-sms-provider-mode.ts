#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for the SMS multi-provider contract.
 *
 * THE CONTRACT (mirrors the Paystack keys-vs-mode one in test-paystack-mode.ts):
 *   - The ACTIVE PROVIDER resolves as: the store's explicit override wins; else
 *     own keys imply their provider (legacy: own Hubtel keys => Hubtel); else the
 *     platform's central active provider.
 *   - KEYS AND THE ACTIVE PROVIDER ARE SEPARATE. Saving one provider's keys must
 *     never flip which provider is active.
 *   - "VALID" != "USABLE". You cannot switch (a store, or the platform) to a
 *     provider that has no resolvable credentials — that would silently stop SMS.
 *
 * Covers: default follows central (A), own keys imply provider (B), explicit
 * override beats derivation and clears back (C), saving keys never flips the
 * active provider (D), the per-store keyless-switch guard (E), the central
 * keyless-switch guard (F), and getBundleForProvider resolving a specific
 * provider regardless of which is active (G).
 *
 * REFUSES to run unless FIRESTORE_EMULATOR_HOST is set (never touches prod):
 *
 *   cd server
 *   ENCRYPTION_KEY=emulator-test-key firebase emulators:exec --only firestore \
 *     --project sheez-app 'npx tsx scripts/test-sms-provider-mode.ts'
 */

process.env.ENCRYPTION_KEY = process.env.ENCRYPTION_KEY || 'emulator-test-key';

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { smsConfigService } from '../src/services/sms-config.service.js';
import { platformConfigService } from '../src/services/super-admin/platform-config.service.js';
import { encrypt } from '../src/lib/encryption.js';

/**
 * Seed the CENTRAL SMS gateway in platform_config/singleton.smsGatewayKeys, then
 * drop the 60s cache so the next read sees it. Keys are stored encrypted, exactly
 * as the routes write them.
 */
async function platformSms(
  keys: {
    provider?: string;
    isEnabled?: boolean;
    hubtelClientId?: string;
    hubtelClientSecret?: string;
    hubtelSenderId?: string;
    bmsApiKey?: string;
    bmsSenderId?: string;
  } | null,
) {
  const ref = appDb().collection('platform_config').doc('singleton');
  await ref.set(
    {
      smsGatewayKeys: keys
        ? {
            provider: keys.provider ?? 'HUBTEL',
            isEnabled: keys.isEnabled ?? true,
            hubtelClientId: keys.hubtelClientId ? encrypt(keys.hubtelClientId) : null,
            hubtelClientSecret: keys.hubtelClientSecret ? encrypt(keys.hubtelClientSecret) : null,
            hubtelSenderId: keys.hubtelSenderId ?? 'Sheez',
            bmsApiKey: keys.bmsApiKey ? encrypt(keys.bmsApiKey) : null,
            bmsSenderId: keys.bmsSenderId ?? 'Sheez',
          }
        : null,
    },
    { merge: true },
  );
  smsConfigService.__resetCentralCachesForTests();
}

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

const cfgDoc = (tenant: string) => appDb().doc(`tenants/${tenant}/sms_config/config`);

async function readStored(tenant: string): Promise<Record<string, unknown>> {
  const snap = await cfgDoc(tenant).get();
  return (snap.data() as Record<string, unknown>) || {};
}

async function scenario(title: string, tenant: string, fn: (tenant: string) => Promise<void>) {
  console.log(`\n== ${title} ==`);
  await tenantStorage.run({ tenantId: tenant, tenantSlug: tenant }, () => fn(tenant));
  await cfgDoc(tenant).delete().catch(() => {});
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  // ── A. Default: with no store override and no own keys, the active provider is
  //      the central one, and its central creds resolve. Flipping the central
  //      provider flips the store with it.
  await scenario('A: default follows the central active provider', 'test-sms-default', async () => {
    await platformSms({
      provider: 'HUBTEL',
      hubtelClientId: 'central-hub-id',
      hubtelClientSecret: 'central-hub-secret',
    });
    let raw = await smsConfigService.getRaw();
    check('active provider HUBTEL', raw.provider === 'HUBTEL', `got ${raw.provider}`);
    check('provider ready', raw.providerReady === true);
    check('resolves the central Hubtel id', raw.hubtelClientId === 'central-hub-id', `got ${raw.hubtelClientId}`);
    check('bmsApiKey null when Hubtel active', raw.bmsApiKey === null);

    // Flip the platform to BMS.
    await platformSms({ provider: 'BMS', bmsApiKey: 'central-bms-key' });
    raw = await smsConfigService.getRaw();
    check('active provider now BMS', raw.provider === 'BMS', `got ${raw.provider}`);
    check('provider ready (central bms)', raw.providerReady === true);
    check('resolves the central BMS key', raw.bmsApiKey === 'central-bms-key', `got ${raw.bmsApiKey}`);
    check('hubtel creds null when BMS active', raw.hubtelClientId === null);
  });

  // ── B. A store's OWN Hubtel keys imply Hubtel even when the platform is on BMS
  //      (the legacy derivation — own keys mean that provider).
  await scenario('B: own Hubtel keys imply HUBTEL even when central is BMS', 'test-sms-own', async () => {
    await platformSms({ provider: 'BMS', bmsApiKey: 'central-bms-key' });
    await smsConfigService.updateHubtelKeys(
      { hubtelClientId: 'own-hub-id', hubtelClientSecret: 'own-hub-secret' },
      'tester',
    );
    const raw = await smsConfigService.getRaw();
    check('active provider HUBTEL (own keys win)', raw.provider === 'HUBTEL', `got ${raw.provider}`);
    check('routes to the OWN Hubtel id', raw.hubtelClientId === 'own-hub-id', `got ${raw.hubtelClientId}`);
    check('managedCentrally false (own account)', raw.hubtelManagedCentrally === false);
  });

  // ── C. An explicit override beats the own-key derivation, and clearing it (null)
  //      falls back to the derivation.
  await scenario('C: explicit override wins, and clears back', 'test-sms-override', async () => {
    await platformSms({ provider: 'HUBTEL', bmsApiKey: 'central-bms-key', hubtelClientId: 'c', hubtelClientSecret: 's' });
    await smsConfigService.updateHubtelKeys(
      { hubtelClientId: 'own-hub-id', hubtelClientSecret: 'own-hub-secret' },
      'tester',
    );
    // Store has own Hubtel keys but explicitly picks BMS.
    await smsConfigService.update({ smsProvider: 'BMS' }, 'tester');
    let raw = await smsConfigService.getRaw();
    check('override → active BMS despite own Hubtel keys', raw.provider === 'BMS', `got ${raw.provider}`);
    check('uses the central BMS key', raw.bmsApiKey === 'central-bms-key');

    // Switch the override to Hubtel.
    await smsConfigService.update({ smsProvider: 'HUBTEL' }, 'tester');
    raw = await smsConfigService.getRaw();
    check('override → active HUBTEL', raw.provider === 'HUBTEL', `got ${raw.provider}`);
    check('uses the OWN Hubtel id', raw.hubtelClientId === 'own-hub-id');

    // Clear the override → back to derivation (own Hubtel keys → Hubtel).
    await smsConfigService.update({ smsProvider: null }, 'tester');
    const stored = await readStored('test-sms-override');
    check('override cleared to null', stored.smsProvider === null, `got ${stored.smsProvider}`);
    raw = await smsConfigService.getRaw();
    check('derivation resumes → HUBTEL', raw.provider === 'HUBTEL', `got ${raw.provider}`);
  });

  // ── D. Saving one provider's keys must NEVER flip the active provider.
  await scenario('D: saving keys never flips the active provider', 'test-sms-nostomp', async () => {
    await platformSms({ provider: 'HUBTEL', bmsApiKey: 'central-bms-key', hubtelClientId: 'c', hubtelClientSecret: 's' });
    await smsConfigService.update({ smsProvider: 'BMS' }, 'tester'); // explicit BMS
    // Now a SYSTEM_ADMIN saves this store's own Hubtel keys.
    await smsConfigService.updateHubtelKeys(
      { hubtelClientId: 'own-hub-id', hubtelClientSecret: 'own-hub-secret' },
      'tester',
    );
    const stored = await readStored('test-sms-nostomp');
    check('override STAYS BMS after saving Hubtel keys', stored.smsProvider === 'BMS', `got ${stored.smsProvider}`);
    const raw = await smsConfigService.getRaw();
    check('active provider still BMS', raw.provider === 'BMS', `got ${raw.provider}`);
  });

  // ── E. The per-store keyless-switch guard: a store cannot be switched to a
  //      provider that has no resolvable credentials (neither own nor central).
  await scenario('E: store cannot switch to a keyless provider', 'test-sms-guard', async () => {
    await platformSms({ provider: 'HUBTEL', hubtelClientId: 'c', hubtelClientSecret: 's' }); // no central BMS key
    let threw = false;
    let msg = '';
    try {
      await smsConfigService.update({ smsProvider: 'BMS' }, 'tester');
    } catch (e: any) {
      threw = true;
      msg = e.message || '';
    }
    check('switch to BMS is REFUSED (no key resolves)', threw, 'it was allowed — SMS would silently stop');
    check('error explains why', /No BMS key resolves/i.test(msg), `got "${msg}"`);
    const stored = await readStored('test-sms-guard');
    check('override was not written', stored.smsProvider == null, `got ${stored.smsProvider}`);

    // Once the central gateway has a BMS key, the switch is allowed.
    await platformSms({ provider: 'HUBTEL', hubtelClientId: 'c', hubtelClientSecret: 's', bmsApiKey: 'central-bms-key' });
    await smsConfigService.update({ smsProvider: 'BMS' }, 'tester');
    const raw = await smsConfigService.getRaw();
    check('switch allowed once a BMS key exists', raw.provider === 'BMS', `got ${raw.provider}`);
  });

  // ── F. The central keyless-switch guard: the platform cannot be left ENABLED on
  //      a provider with no credentials.
  await scenario('F: central gateway cannot be enabled on a keyless provider', 'test-sms-central-guard', async () => {
    // Clean central: enabled Hubtel with NO bms key (reset so an earlier
    // scenario's central bms key can't mask the guard).
    await platformSms({ provider: 'HUBTEL', isEnabled: true, hubtelClientId: 'c', hubtelClientSecret: 's' });
    let threw = false;
    let msg = '';
    try {
      await platformConfigService.updateSmsConfig({ provider: 'BMS' }, 'admin'); // enabled, no bms key
    } catch (e: any) {
      threw = true;
      msg = e.message || '';
    }
    check('switch platform to BMS is REFUSED', threw, 'it was allowed — all SMS would stop');
    check('error names BMS', /BMS gateway has no API key/i.test(msg), `got "${msg}"`);

    // With a BMS key, the switch is allowed.
    const cfg = await platformConfigService.updateSmsConfig(
      { provider: 'BMS', bmsApiKey: 'central-bms-key' },
      'admin',
    );
    check('switch allowed once a BMS key is saved', cfg.provider === 'BMS', `got ${cfg.provider}`);
    check('masks the BMS key', typeof cfg.bmsApiKey === 'string' && cfg.bmsApiKey.includes('*'), `got ${cfg.bmsApiKey}`);
    // Reset central so later reads elsewhere are clean.
    await platformSms(null);
  });

  // ── G. getBundleForProvider resolves a SPECIFIC provider regardless of which is
  //      active (used by the delivery poller to re-check historical messages).
  await scenario('G: getBundleForProvider is provider-specific', 'test-sms-bundle', async () => {
    await platformSms({
      provider: 'HUBTEL',
      hubtelClientId: 'central-hub-id',
      hubtelClientSecret: 'central-hub-secret',
      bmsApiKey: 'central-bms-key',
    });
    const active = await smsConfigService.getRaw();
    check('active provider is HUBTEL', active.provider === 'HUBTEL');

    const bms = await smsConfigService.getBundleForProvider('BMS');
    check('BMS bundle resolves the central BMS key', bms.bmsApiKey === 'central-bms-key', `got ${bms.bmsApiKey}`);
    check('BMS bundle ready', bms.providerReady === true);

    const hub = await smsConfigService.getBundleForProvider('HUBTEL');
    check('HUBTEL bundle resolves the central Hubtel id', hub.hubtelClientId === 'central-hub-id', `got ${hub.hubtelClientId}`);
    await platformSms(null);
  });

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
