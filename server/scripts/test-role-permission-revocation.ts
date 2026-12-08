#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for REVOKING a role permission.
 *
 * The thing under test is the ambiguity of an absent grant. Grants live in
 * `role_permissions`, so a key that isn't there can mean two opposite things:
 * "this tenant predates the key and still needs it" or "an admin deliberately
 * turned it off". `syncPermissions` used to re-derive the seed set from the
 * live grants, which read both as "missing" and re-added them — so every
 * revocation an admin made was silently undone within 60s (the sync cache TTL),
 * or instantly on any Cloud Run instance with a cold cache. Production proved
 * it: across all six tenants, not one revocation had ever survived, while
 * grants beyond the defaults had.
 *
 * Pins:
 *   - a first sync seeds the role matrix defaults
 *   - revoking a DEFAULT key sticks across a cache flush + re-sync
 *   - the same holds on a cold process (a different Cloud Run instance)
 *   - granting a key the defaults don't include still persists
 *   - a key added to the matrix in a LATER release still reaches an existing
 *     tenant (the property the additive re-seed was there to protect)
 *   - re-granting a previously revoked key works
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-role-permission-revocation.ts'
 */

import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { permissionService } from '../src/services/permission.service.js';
import { roleMatrix } from '../src/constants/permissions.js';
import { UserRole } from '../src/constants/enums.js';

const TENANT = 'test-role-permission-revocation';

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

/** What a fresh request on a cold Cloud Run instance sees. */
async function freshKeys(role: UserRole) {
  permissionService.clearCache();
  return permissionService.getRolePermissions(role);
}

async function run() {
  // ---- Arrange: first read seeds the defaults --------------------------
  const seeded = await permissionService.getRolePermissions(UserRole.KITCHEN);
  check('first sync seeds the KITCHEN defaults', seeded.includes('pos.access'), `got ${seeded}`);
  check('…and the rest of the matrix', seeded.includes('kds.access') && seeded.includes('sales.view'));

  // ---- Act: an admin revokes a DEFAULT key -----------------------------
  // Kitchen staff shouldn't be able to take payment, so the admin turns
  // "Access POS" off and saves.
  const kept = seeded.filter((k) => k !== 'pos.access');
  await permissionService.setRolePermissions(UserRole.KITCHEN, kept, UserRole.ADMIN);

  check(
    'the write itself drops the key',
    !(await permissionService.getRolePermissions(UserRole.KITCHEN)).includes('pos.access')
  );

  // ---- Assert: it is still revoked after the sync runs again -----------
  // This is the bug: clearCache() is exactly what a 60s TTL expiry or a
  // different Cloud Run instance does, and the re-seed used to put it back.
  const afterResync = await freshKeys(UserRole.KITCHEN);
  check(
    'revoking a default key STICKS across a re-sync',
    !afterResync.includes('pos.access'),
    `pos.access came back: ${afterResync}`
  );
  check(
    'the revocation is gone from Firestore, not just the cache',
    (
      await getTenantRoot()
        .collection('role_permissions')
        .where('role', '==', UserRole.KITCHEN)
        .get()
    ).docs.every((d) => (d.data() as { permissionKey: string }).permissionKey !== 'pos.access')
  );
  check(
    'the role keeps everything else it had',
    kept.every((k) => afterResync.includes(k)),
    `lost ${kept.filter((k) => !afterResync.includes(k))}`
  );

  // ---- Assert: granting beyond the defaults still persists -------------
  // (Production shows these DO survive today — don't regress it.)
  await permissionService.setRolePermissions(
    UserRole.KITCHEN,
    [...kept, 'dashboard.low_stock'],
    UserRole.ADMIN
  );
  const afterGrant = await freshKeys(UserRole.KITCHEN);
  check('a non-default grant persists', afterGrant.includes('dashboard.low_stock'));
  check('and the revocation is still held', !afterGrant.includes('pos.access'));

  // ---- Assert: a key shipped in a LATER release still reaches the tenant
  // This is the property the additive re-seed existed to protect: growing
  // `roleMatrix` must top up tenants that were provisioned before the key.
  const kitchen = roleMatrix.find((r) => r.role === UserRole.KITCHEN)!;
  kitchen.keys.push('coupons.view');
  try {
    const afterRelease = await freshKeys(UserRole.KITCHEN);
    check('a newly added default key reaches an existing tenant', afterRelease.includes('coupons.view'));
    check(
      '…without resurrecting the revoked one',
      !afterRelease.includes('pos.access'),
      `pos.access came back: ${afterRelease}`
    );
  } finally {
    kitchen.keys.splice(kitchen.keys.indexOf('coupons.view'), 1);
  }

  // ---- Assert: the admin can put it back -------------------------------
  const current = await permissionService.getRolePermissions(UserRole.KITCHEN);
  await permissionService.setRolePermissions(
    UserRole.KITCHEN,
    [...current, 'pos.access'],
    UserRole.ADMIN
  );
  check('re-granting a revoked key works', (await freshKeys(UserRole.KITCHEN)).includes('pos.access'));

  // ---- Assert: a second role is unaffected by KITCHEN's edits ----------
  const cashier = await freshKeys(UserRole.CASHIER);
  check(
    'CASHIER still holds its own defaults',
    cashier.includes('pos.access') && cashier.includes('pos.sessions.manage')
  );

  // ---- Assert: revocation works for every editable role ----------------
  const driver = await permissionService.getRolePermissions(UserRole.DRIVER);
  await permissionService.setRolePermissions(
    UserRole.DRIVER,
    driver.filter((k) => k !== 'delivery.view'),
    UserRole.ADMIN
  );
  check(
    'DRIVER revocation sticks too',
    !(await freshKeys(UserRole.DRIVER)).includes('delivery.view')
  );
}

/**
 * The upgrade path, which is what actually runs against live tenants: they hold
 * grants already (some beyond the defaults, some defaults missing because they
 * were provisioned before the key existed) and have no ledger yet. The first
 * sync has to behave exactly like the old one — top up, touch nothing else —
 * and only then lock in.
 */
async function runUpgradeFromLegacyTenant() {
  const root = getTenantRoot();
  // A tenant as it exists today: KITCHEN provisioned before `kds.access`
  // shipped, plus a `dashboard.low_stock` an admin granted by hand (Smoovie
  // really does have this one).
  const legacy = ['products.view', 'inventory.view', 'inventory.adjust', 'pos.access', 'dashboard.low_stock'];
  const batch = root.firestore.batch();
  for (const k of legacy) {
    batch.set(root.collection('role_permissions').doc(`KITCHEN__${k}`), {
      role: 'KITCHEN',
      permissionKey: k,
      createdAt: new Date(),
    });
  }
  await batch.commit();

  const afterUpgrade = await permissionService.getRolePermissions(UserRole.KITCHEN);
  check(
    'first sync tops a legacy tenant up to the defaults',
    afterUpgrade.includes('kds.access') && afterUpgrade.includes('sales.view'),
    `got ${afterUpgrade}`
  );
  check(
    'first sync keeps a hand-granted extra',
    afterUpgrade.includes('dashboard.low_stock')
  );

  // …and from here on, a revocation is honoured.
  await permissionService.setRolePermissions(
    UserRole.KITCHEN,
    afterUpgrade.filter((k) => k !== 'pos.access'),
    UserRole.ADMIN
  );
  const after = await freshKeys(UserRole.KITCHEN);
  check('a legacy tenant can revoke once the ledger exists', !after.includes('pos.access'), `got ${after}`);
  check('and keeps its extra through the revocation', after.includes('dashboard.low_stock'));
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`\nRole permission revocation test (tenant: ${TENANT})\n`);
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, run);

  console.log('\nUpgrade path — a tenant that predates the seed ledger\n');
  permissionService.clearCache();
  const legacyTenant = `${TENANT}-legacy`;
  await tenantStorage.run(
    { tenantId: legacyTenant, tenantSlug: legacyTenant },
    runUpgradeFromLegacyTenant
  );

  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
