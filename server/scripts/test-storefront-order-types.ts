#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for tenant-configurable storefront FULFILMENT
 * TYPES (which of Delivery / Pickup / Dine-in the `/order` storefront offers):
 *   - `settings/store.storefrontOrderTypes` resolve/default (absent = OFFERED)
 *   - the "at least one order type must stay on" invariant in settingsService.update
 *   - partial input is normalised to a full record before it lands on disk
 *   - legacy-doc default (missing key reads as all three offered)
 *   - turning an order type off is orthogonal to the payment invariant (it never
 *     strands a customer, so it must not be rejected on its own)
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never touch
 * production Firestore. Run it through the emulator, which sets that var for us:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-storefront-order-types.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { settingsService } from '../src/services/settings.service.js';
import { AppError } from '../src/middleware/errorHandler.js';

const TENANT = 'test-order-types';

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
      /at least one order type/i.test((err as Error).message);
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

    console.log('\n== Defaults ==');

    // Fresh tenant seeds DEFAULTS → all three offered.
    const seeded = (await settingsService.get()) as any;
    check(
      'default storefrontOrderTypes = all three on',
      seeded.storefrontOrderTypes?.DELIVERY === true &&
        seeded.storefrontOrderTypes?.PICKUP === true &&
        seeded.storefrontOrderTypes?.DINE_IN === true,
      `got ${JSON.stringify(seeded.storefrontOrderTypes)}`,
    );

    const resolved0 = await settingsService.getStorefrontOrderTypes();
    check(
      'getStorefrontOrderTypes() = all three on for fresh tenant',
      resolved0.DELIVERY && resolved0.PICKUP && resolved0.DINE_IN,
      `got ${JSON.stringify(resolved0)}`,
    );

    console.log('\n== Disable a type + persist ==');

    // Turn Delivery off; Pickup + Dine-in stay on.
    await settingsService.update({
      storefrontOrderTypes: { DELIVERY: false, PICKUP: true, DINE_IN: true },
    });
    const afterDisable = await settingsService.getStorefrontOrderTypes();
    check(
      'delivery off, pickup + dine-in on',
      afterDisable.DELIVERY === false &&
        afterDisable.PICKUP === true &&
        afterDisable.DINE_IN === true,
      `got ${JSON.stringify(afterDisable)}`,
    );

    console.log('\n== Partial input is normalised to a full record ==');

    // Send only DELIVERY:false — the two absent keys must fill in as OFFERED, and the
    // stored doc must carry the full {DELIVERY,PICKUP,DINE_IN} record (no missing keys).
    await settingsService.update({ storefrontOrderTypes: { DELIVERY: false } as any });
    const storedRaw = (await storeRef().get()).data()?.storefrontOrderTypes;
    check(
      'partial {DELIVERY:false} normalised to full record',
      storedRaw &&
        storedRaw.DELIVERY === false &&
        storedRaw.PICKUP === true &&
        storedRaw.DINE_IN === true,
      `got ${JSON.stringify(storedRaw)}`,
    );

    console.log('\n== Invariant: at least one must stay on ==');

    await expectRejected('reject: disable ALL three order types', () =>
      settingsService.update({
        storefrontOrderTypes: { DELIVERY: false, PICKUP: false, DINE_IN: false },
      }),
    );

    // The reject must not have mutated the doc — delivery still off, others still on.
    const afterReject = await settingsService.getStorefrontOrderTypes();
    check(
      'rejected save left the doc unchanged',
      afterReject.DELIVERY === false && afterReject.PICKUP === true,
      `got ${JSON.stringify(afterReject)}`,
    );

    console.log('\n== Orthogonal to the payment invariant ==');

    // A fresh tenant defaults to cash-on-collection for every type. Turning an order type
    // off must succeed on its own — it removes a choice, it can never strand a customer —
    // and must not require touching the payment matrix.
    const onlyPickup = (await settingsService.update({
      storefrontOrderTypes: { DELIVERY: false, PICKUP: true, DINE_IN: false },
    })) as any;
    check(
      'disable delivery + dine-in (pickup only) allowed without touching payments',
      onlyPickup.storefrontOrderTypes?.PICKUP === true &&
        onlyPickup.storefrontOrderTypes?.DELIVERY === false &&
        onlyPickup.storefrontOrderTypes?.DINE_IN === false,
      `got ${JSON.stringify(onlyPickup.storefrontOrderTypes)}`,
    );

    console.log('\n== Re-enable + legacy default ==');

    const reenabled = await settingsService.update({
      storefrontOrderTypes: { DELIVERY: true, PICKUP: true, DINE_IN: true },
    });
    check(
      'allow: re-enable all three',
      (reenabled as any).storefrontOrderTypes?.DELIVERY === true,
    );

    // Legacy doc (no key at all) reads as all three offered.
    await storeRef().update({ storefrontOrderTypes: FieldValue.delete() });
    const legacy = await settingsService.getStorefrontOrderTypes();
    check(
      'legacy doc (no key): all three offered',
      legacy.DELIVERY && legacy.PICKUP && legacy.DINE_IN,
      `got ${JSON.stringify(legacy)}`,
    );
  });

  // Best-effort cleanup of the test tenant docs.
  await appDb().doc(`tenants/${TENANT}/settings/store`).delete().catch(() => {});

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
