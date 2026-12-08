#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for customer SOFT DELETE.
 *
 * Deleting a customer moves the doc out of `customers` into
 * `customers_deleted/{sameId}` instead of flagging it in place. That choice is
 * the thing under test: thirteen services read `customers` directly (POS
 * lookup, SMS audiences, tiers, reports, offline sync, …) and none of them
 * knows about deletion — so the ONLY way they stay correct is if the record
 * genuinely leaves the collection, and the only way a restore stays useful is
 * if it comes back under its original id with its addresses.
 *
 * Pins:
 *   - delete removes the customer + its addresses from the live collections
 *   - the trash keeps the full record, and listDeleted surfaces it
 *   - the phone frees up: create() no longer 409s on a trashed number
 *   - restore returns it under the SAME id, with fields + address ids intact
 *   - restore 409s when the number was re-claimed while it sat in the trash
 *   - deletedIdsSince() reports the tombstone the offline sync needs
 *   - purge / emptyTrash are permanent
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-customer-soft-delete.ts'
 */

import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { customerService } from '../src/services/customer.service.js';

const TENANT = 'test-customer-soft-delete';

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

function root() {
  return getTenantRoot();
}

async function liveCount() {
  const snap = await root().collection('customers').count().get();
  return snap.data().count;
}

async function run() {
  // ---- Arrange ---------------------------------------------------------
  const kwame = await customerService.create({
    name: 'Kwame Test',
    phone: '0553617445',
    email: 'kwame@example.com',
    gender: 'MALE',
    notes: 'regular',
  });
  const ama = await customerService.create({ name: 'Ama Keeper', phone: '0244000111' });
  const addr = await customerService.addAddress({
    customerId: kwame.id,
    label: 'Home',
    address: '12 Spintex Rd',
    isDefault: true,
  });

  check('two live customers seeded', (await liveCount()) === 2);

  // ---- Act: soft delete -------------------------------------------------
  await customerService.softDelete(kwame.id, { id: 'u1', name: 'Test Staff' });

  // ---- Assert: gone from every live read -------------------------------
  check('customer removed from `customers`', (await liveCount()) === 1);
  check(
    'its addresses are removed too',
    (await root().collection('customer_addresses').where('customerId', '==', kwame.id).get())
      .empty
  );
  const stats = await customerService.getStats();
  check('stats exclude the deleted customer', stats.total === 1 && stats.male === 0);
  const list = await customerService.list();
  check('list excludes it', !list.data.some((c) => c.id === kwame.id));
  check('POS lookup by phone misses it', (await customerService.lookupByPhone('0553617445')) === null);
  check(
    'search misses it',
    (await customerService.searchByPhone('0553617445')).every((c) => c.id !== kwame.id)
  );
  check('the kept customer is untouched', (await customerService.getById(ama.id)).name === 'Ama Keeper');

  // ---- Assert: it is recoverable ---------------------------------------
  const trash = await customerService.listDeleted();
  check('trash holds exactly one entry', trash.pagination.total === 1);
  const entry = trash.data[0];
  check('trash entry keeps the original id', entry?.id === kwame.id);
  check('trash entry keeps name + phone', entry?.name === 'Kwame Test' && entry?.phone === '0553617445');
  check('trash entry records who deleted it', entry?.deletedBy === 'Test Staff');
  check('trash entry counts the archived addresses', entry?.addressCount === 1);
  check(
    'trash search finds it by phone',
    (await customerService.listDeleted({ search: '0553617445' })).data.some((d) => d.id === kwame.id)
  );

  // Tombstone for the offline delta sync (clients cache customers locally).
  const tombstones = await customerService.deletedIdsSince(new Date(Date.now() - 60_000));
  check('deletedIdsSince() reports the tombstone', tombstones.includes(kwame.id));

  // ---- Assert: the phone number is free again --------------------------
  let reused: string | null = null;
  try {
    const dup = await customerService.create({ name: 'New Owner', phone: '0553617445' });
    reused = dup.id;
  } catch (err) {
    check('create() on a trashed phone is allowed', false, String(err));
  }
  check('create() on a trashed phone is allowed', reused !== null);

  // ---- Assert: restore refuses to create a duplicate -------------------
  let restoreErr: unknown = null;
  try {
    await customerService.restore(kwame.id);
  } catch (err) {
    restoreErr = err;
  }
  check(
    'restore 409s while the number is re-claimed',
    (restoreErr as { statusCode?: number })?.statusCode === 409,
    JSON.stringify(restoreErr)
  );
  check('the trash entry survives a refused restore', (await customerService.listDeleted()).pagination.total === 1);

  // Free the number again and restore for real.
  if (reused) await customerService.softDelete(reused);
  await customerService.purgeDeleted(reused!);

  // ---- Act: restore -----------------------------------------------------
  const restored = await customerService.restore(kwame.id);

  check('restored under the original id', restored.id === kwame.id);
  check('restored fields intact', restored.name === 'Kwame Test' && restored.email === 'kwame@example.com');
  check('restored gender intact', restored.gender === 'MALE');
  check('restored notes intact', restored.notes === 'regular');
  check('restored createdAt preserved', restored.createdAt instanceof Date);
  check('address restored under its original id', restored.addresses.some((a) => a.id === addr.id));
  check('restored address content intact', restored.addresses[0]?.address === '12 Spintex Rd');
  check('back in the live collection', (await liveCount()) === 2);
  check('POS lookup finds it again', (await customerService.lookupByPhone('0553617445'))?.id === kwame.id);
  check('trash is empty after restore', (await customerService.listDeleted()).pagination.total === 0);

  // ---- Bulk delete + permanent purge -----------------------------------
  const bulk = await customerService.softDeleteMany([kwame.id, ama.id, 'does-not-exist']);
  check('bulk delete reports 2 deleted', bulk.deleted === 2);
  check('bulk delete reports the unknown id as failed', bulk.failed.length === 1);
  check('all live customers gone', (await liveCount()) === 0);

  const purged = await customerService.emptyTrash();
  check('emptyTrash() purges both', purged.purged === 2);
  check('trash is empty', (await customerService.listDeleted()).pagination.total === 0);

  // Deleting something that doesn't exist is a clean 404, not a crash.
  let missingErr: unknown = null;
  try {
    await customerService.softDelete('nope');
  } catch (err) {
    missingErr = err;
  }
  check('softDelete of a missing customer 404s', (missingErr as { statusCode?: number })?.statusCode === 404);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`\nCustomer soft-delete test (tenant: ${TENANT})\n`);
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, run);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
