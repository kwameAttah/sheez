#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for DEVICE ASSIGNMENTS — the record of which
 * store is holding which of our laptops, printers and other kit.
 *
 * The two rules that are easy to get wrong, and are therefore what this pins:
 *
 *   1. THE RETURN DATE FOLLOWS THE STATUS. Closing an assignment stamps the
 *      return date; re-assigning clears it. Without that a row can read "out
 *      with the store" AND carry a return date, and nobody can tell whether
 *      the device is in the shop or on our shelf.
 *
 *   2. COUNTS MEAN "OUT THERE", NOT "EVER RECORDED". The Stores list shows a
 *      device chip per store; if returned units kept counting, every store we
 *      ever lent anything to would look like it still had it.
 *
 * Plus the compatibility rule that lets this ship without a backfill: rows
 * written before assignments existed carry no `status`/`assignedAt`, and
 * Firestore's `==` never matches a missing field — so an old row must READ as
 * ASSIGNED, and must be counted as out.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-device-assignments.ts'
 */

import { appDb } from '../src/lib/firestore.js';
import { deviceManagementService } from '../src/services/super-admin/device-management.service.js';

const TENANT_A = 'test-devices-store-a';
const TENANT_B = 'test-devices-store-b';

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

async function seedTenants() {
  await Promise.all(
    [TENANT_A, TENANT_B].map((id) =>
      appDb().collection('tenants').doc(id).set({ name: id, slug: id }),
    ),
  );
}

async function run() {
  await seedTenants();

  // ---- create -----------------------------------------------------------
  const laptop = await deviceManagementService.create(TENANT_A, {
    type: 'LAPTOP',
    brand: 'HP',
    model: 'EliteBook 840',
    serialNumber: 'SN-A-001',
    assetTag: 'GFB-014',
    condition: 'GOOD',
    assignedToName: 'Ama Mensah',
    location: 'Osu — front counter',
    amount: 4500,
  });
  check('create defaults status to ASSIGNED', laptop.status === 'ASSIGNED');
  check('create stamps assignedAt', laptop.assignedAt !== null);
  check('create leaves returnedAt empty', laptop.returnedAt === null);
  check('create keeps the register seam (asset tag)', laptop.assetTag === 'GFB-014');

  const printer = await deviceManagementService.create(TENANT_A, {
    type: 'PRINTER',
    brand: 'Epson',
    serialNumber: 'SN-A-002',
    amount: 900,
  });
  await deviceManagementService.create(TENANT_B, {
    type: 'DESKTOP',
    brand: 'Dell',
    serialNumber: 'SN-B-001',
    amount: 3000,
  });

  // A row from before assignments existed: no status, no assignedAt. It must
  // read as a device that is out with the store.
  const legacyRef = appDb().collection('tenant_devices').doc();
  await legacyRef.set({
    tenantId: TENANT_B,
    type: 'PRINTER',
    brand: 'Canon',
    serialNumber: 'SN-LEGACY',
    createdAt: new Date(),
    updatedAt: new Date(),
  });

  const legacyList = await deviceManagementService.list(TENANT_B);
  const legacy = legacyList.find((d) => d.serialNumber === 'SN-LEGACY');
  check('a pre-assignment row reads as ASSIGNED', legacy?.status === 'ASSIGNED');
  check('a pre-assignment row falls back to createdAt', legacy?.assignedAt !== null);

  // ---- counts -----------------------------------------------------------
  let counts = await deviceManagementService.countsByTenant([TENANT_A, TENANT_B]);
  check('counts A: 2 out of 2', counts.get(TENANT_A)?.assigned === 2 && counts.get(TENANT_A)?.total === 2);
  check('counts B include the legacy row', counts.get(TENANT_B)?.assigned === 2);

  const noDevices = await deviceManagementService.countsByTenant(['tenant-with-nothing']);
  check('a store with no devices counts zero, not undefined',
    noDevices.get('tenant-with-nothing')?.assigned === 0);

  // ---- return -----------------------------------------------------------
  const returned = await deviceManagementService.update(printer.id, { status: 'RETURNED' });
  check('marking returned sets the status', returned.status === 'RETURNED');
  check('marking returned stamps returnedAt', returned.returnedAt !== null);

  counts = await deviceManagementService.countsByTenant([TENANT_A]);
  check('a returned device stops counting as out', counts.get(TENANT_A)?.assigned === 1);
  check('…but is still on the record', counts.get(TENANT_A)?.total === 2);

  // ---- re-assign --------------------------------------------------------
  const reassigned = await deviceManagementService.update(printer.id, { status: 'ASSIGNED' });
  check('re-assigning clears the return date', reassigned.returnedAt === null);
  counts = await deviceManagementService.countsByTenant([TENANT_A]);
  check('re-assigning counts it out again', counts.get(TENANT_A)?.assigned === 2);

  // An explicit date wins over the automatic stamp.
  const explicit = await deviceManagementService.update(printer.id, {
    status: 'LOST',
    returnedAt: '2026-01-15T00:00:00.000Z',
  });
  check('an explicit close-out date is kept',
    explicit.returnedAt?.toISOString().startsWith('2026-01-15') === true);

  // Editing an already-closed row must not silently re-stamp its date.
  const edited = await deviceManagementService.update(printer.id, { note: 'police report filed' });
  check('editing a closed row leaves its date alone',
    edited.returnedAt?.toISOString().startsWith('2026-01-15') === true);
  check('editing a closed row leaves its status alone', edited.status === 'LOST');

  // ---- evidence photos --------------------------------------------------
  // The editor always sends the FULL list, so a shorter list is how a photo
  // gets removed — and an omitted key must leave the evidence alone.
  const withPhotos = await deviceManagementService.create(TENANT_B, {
    type: 'LAPTOP',
    brand: 'Lenovo',
    photoUrls: [
      'https://storage.googleapis.com/b/platform/device-evidence/a.jpg',
      'https://storage.googleapis.com/b/platform/device-evidence/b.jpg',
    ],
  });
  check('create stores the evidence photos', withPhotos.photoUrls.length === 2);
  check('a device with no photos reads as an empty list', laptop.photoUrls.length === 0);

  const trimmed = await deviceManagementService.update(withPhotos.id, {
    photoUrls: ['https://storage.googleapis.com/b/platform/device-evidence/b.jpg'],
  });
  check('a shorter list removes a photo', trimmed.photoUrls.length === 1);

  const untouched = await deviceManagementService.update(withPhotos.id, { note: 'edited' });
  check('an edit that omits photos leaves them alone', untouched.photoUrls.length === 1);

  const cleared = await deviceManagementService.update(withPhotos.id, { photoUrls: [] });
  check('an empty list clears the evidence', cleared.photoUrls.length === 0);

  let tooManyErr: unknown = null;
  try {
    await deviceManagementService.update(withPhotos.id, {
      photoUrls: Array.from({ length: 9 }, (_, i) => `https://x/${i}.jpg`),
    });
  } catch (err) {
    tooManyErr = err;
  }
  check('more than 8 photos is refused',
    (tooManyErr as { statusCode?: number })?.statusCode === 400);

  const junk = await deviceManagementService.update(withPhotos.id, {
    photoUrls: ['https://storage.googleapis.com/ok.jpg', 'not-a-url', ''],
  });
  check('non-URL entries are dropped', junk.photoUrls.length === 1);

  await deviceManagementService.delete(withPhotos.id);

  // ---- ordering ---------------------------------------------------------
  const listA = await deviceManagementService.list(TENANT_A);
  check('devices still out are listed first', listA[0].status === 'ASSIGNED');

  // ---- fleet view -------------------------------------------------------
  const bySerial = await deviceManagementService.listAll({ search: 'sn-b-001' });
  check('fleet search finds a unit by serial', bySerial.length === 1);
  check('fleet search names the holding store', bySerial[0]?.tenantName === TENANT_B);

  const byStore = await deviceManagementService.listAll({ search: TENANT_A });
  check('fleet search by store name returns its kit', byStore.length === 2);

  const onlyLost = await deviceManagementService.listAll({ status: 'LOST' });
  check('fleet filter by status works', onlyLost.length === 1 && onlyLost[0].brand === 'Epson');

  // ---- summary ----------------------------------------------------------
  const summary = await deviceManagementService.summary();
  check('summary counts every row', summary.total === 4);
  check('summary counts only what is out', summary.assigned === 3);
  check('summary counts lost/damaged apart', summary.unaccounted === 1);
  check('summary counts the stores holding kit', summary.storesHolding === 2);
  check('summary values only what is out', summary.assignedValue === 4500 + 3000);

  // ---- delete -----------------------------------------------------------
  await deviceManagementService.delete(laptop.id);
  check('delete removes the row', (await deviceManagementService.list(TENANT_A)).length === 1);

  let missingErr: unknown = null;
  try {
    await deviceManagementService.update('nope', { brand: 'X' });
  } catch (err) {
    missingErr = err;
  }
  check('updating a missing device 404s',
    (missingErr as { statusCode?: number })?.statusCode === 404);

  let badTenantErr: unknown = null;
  try {
    await deviceManagementService.create('no-such-store', { type: 'LAPTOP', brand: 'HP' });
  } catch (err) {
    badTenantErr = err;
  }
  check('assigning to a store that does not exist 404s',
    (badTenantErr as { statusCode?: number })?.statusCode === 404);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log('\nDevice assignment test\n');
  await run();
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
