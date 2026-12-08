#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for tenant-configurable public-order payment
 * methods:
 *   - storefront `settings/store.payOnDeliveryEnabled` (+ the "at least one
 *     payment method enabled" invariant in settingsService.update)
 *   - pre-order `settings/private_ordering` payLater/online "at least one"
 *     invariant in privateOrderConfigService.update
 *   - legacy-doc default (missing payOnDeliveryEnabled reads as enabled)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-payment-methods.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { settingsService } from '../src/services/settings.service.js';
import { privateOrderConfigService } from '../src/services/private-order-config.service.js';
import { AppError } from '../src/middleware/errorHandler.js';

const TENANT = 'test-payments';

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

/** Assert the thunk throws an AppError(400) whose message mentions the guard. */
async function expectRejected(name: string, thunk: () => Promise<unknown>) {
  try {
    await thunk();
    fail++;
    console.log(`  ❌ ${name} — expected a 400 but it succeeded`);
  } catch (err) {
    const ok =
      err instanceof AppError &&
      (err as AppError).statusCode === 400 &&
      /at least one payment/i.test((err as Error).message);
    check(name, ok, ok ? '' : `got ${(err as Error).message}`);
  }
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    const storeRef = () => getTenantRoot().collection('settings').doc('store');

    console.log('\n== Storefront: settings/store.payOnDeliveryEnabled ==');

    // Fresh tenant seeds DEFAULTS → pay-on-delivery on, online off.
    const seeded = (await settingsService.get()) as any;
    check('default payOnDeliveryEnabled = true', seeded.payOnDeliveryEnabled === true,
      `got ${seeded.payOnDeliveryEnabled}`);
    check('default onlinePayEnabled = false', seeded.onlinePayEnabled === false,
      `got ${seeded.onlinePayEnabled}`);

    // Both off → rejected.
    await expectRejected('reject: disable BOTH storefront methods',
      () => settingsService.update({ payOnDeliveryEnabled: false, onlinePayEnabled: false }));

    // Online-only (online on, cash off) → allowed.
    const onlineOnly = await settingsService.update({
      payOnDeliveryEnabled: false,
      onlinePayEnabled: true,
    }) as any;
    check('allow: online-only (cash off, online on)',
      onlineOnly.payOnDeliveryEnabled === false && onlineOnly.onlinePayEnabled === true,
      `got cash=${onlineOnly.payOnDeliveryEnabled} online=${onlineOnly.onlinePayEnabled}`);

    // Reset to cash-only (online off, cash on), then try to disable cash → rejected
    // because the effective online value is false.
    await settingsService.update({ payOnDeliveryEnabled: true, onlinePayEnabled: false });
    await expectRejected('reject: disable cash while online already off',
      () => settingsService.update({ payOnDeliveryEnabled: false }));

    // Cash-only is fine (this is the historical default).
    const cashOnly = await settingsService.update({ payOnDeliveryEnabled: true }) as any;
    check('allow: cash-only', cashOnly.payOnDeliveryEnabled === true);

    // Legacy doc (no payOnDeliveryEnabled key) reads as enabled, so turning online
    // off must NOT be rejected (cash is implicitly available).
    await storeRef().set(
      { onlinePayEnabled: true, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    await storeRef().update({ payOnDeliveryEnabled: FieldValue.delete() });
    const legacy = await settingsService.update({ onlinePayEnabled: false }) as any;
    check('legacy doc: disabling online keeps cash (no reject)',
      legacy.onlinePayEnabled === false);

    console.log('\n== Pre-order: settings/private_ordering ==');

    const cfg = await privateOrderConfigService.get();
    check('default payLaterEnabled = true', cfg.payLaterEnabled === true,
      `got ${cfg.payLaterEnabled}`);

    // Both off → rejected.
    await expectRejected('reject: disable BOTH pre-order options',
      () => privateOrderConfigService.update({ payLaterEnabled: false, onlinePayEnabled: false }));

    // Online-only pre-order → allowed.
    const preOnline = await privateOrderConfigService.update({
      payLaterEnabled: false,
      onlinePayEnabled: true,
    });
    check('allow: pre-order online-only',
      preOnline.payLaterEnabled === false && preOnline.onlinePayEnabled === true);

    // Re-enable pay later → allowed.
    const preLater = await privateOrderConfigService.update({ payLaterEnabled: true });
    check('allow: pre-order pay-later back on', preLater.payLaterEnabled === true);
  });

  // Best-effort cleanup of the test tenant docs.
  await appDb().doc(`tenants/${TENANT}/settings/store`).delete().catch(() => {});
  await appDb().doc(`tenants/${TENANT}/settings/private_ordering`).delete().catch(() => {});

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
