#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: PLATFORM STAFF DO NOT LIVE IN A CUSTOMER STORE.
 *
 * A console operator's login has to be homed on some tenant, because
 * `verifyUser` reads `tenants/{claims.tenantId}/users/{uid}`. For a long time
 * that was whichever store the account was created against — which meant the
 * operator and the shop shared a tenant, and the operator's console traffic
 * leaked into the shop three ways: it bumped the store's `lastActivityAt` (so
 * an idle store reported itself trading every time an operator opened the
 * Stores list), it put a staff row in the shop's `users` collection, and any
 * tenant-scoped call without `x-acting-tenant` ran against the shop's data.
 *
 * Pins:
 *   - trackActivity writes NOTHING for a SYSTEM_ADMIN request, and still
 *     writes for an ordinary one
 *   - ensurePlatformTenant is idempotent and flags the tenant `isPlatform`
 *   - the console's store list / counts exclude the platform tenant
 *   - platformStaffService.create() homes on the platform tenant even when the
 *     CREATOR is sitting in a store (the old behaviour, and the bug's origin)
 *   - relocateHomeToPlatform moves claim + user doc, leaves the store's users
 *     clean, updates the registry row, and is idempotent
 *   - revokePlatformAccess deactivates a platform-homed operator instead of
 *     demoting them into the platform tenant
 *   - a support session can never target the platform tenant
 *
 * It REFUSES to run unless BOTH emulators are up — the Auth emulator matters as
 * much as Firestore here, because this code path writes custom claims:
 *
 *   cd server
 *   firebase emulators:exec --only firestore,auth --project sheez-app \
 *     'npx tsx scripts/test-platform-staff-isolation.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import type { Request, Response } from 'express';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import { UserRole } from '../src/constants/enums.js';
import { trackActivity } from '../src/middleware/activityTracker.js';
import {
  ensurePlatformTenant,
  invalidatePlatformTenantCache,
  isPlatformTenantData,
  PLATFORM_TENANT_ID,
} from '../src/lib/platform-tenant.js';
import { platformStaffService } from '../src/services/platform-staff.service.js';
import { tenantService } from '../src/services/super-admin/tenant.service.js';
import { supportSessionService } from '../src/services/support-session.service.js';

const STORE = 'test-store-with-staff';
const OTHER_STORE = 'test-store-plain';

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

/** trackActivity is fire-and-forget; give the write a moment to land (or not). */
async function settle(ms = 400) {
  await new Promise((r) => setTimeout(r, ms));
}

function fakeReq(tenantId: string, role: UserRole): Request {
  return {
    tenantId,
    jwtPayload: { userId: 'u', email: '', role, tenantId, tenantSlug: tenantId },
  } as unknown as Request;
}

async function runTrackActivity(req: Request) {
  await new Promise<void>((resolve) => trackActivity(req, {} as Response, () => resolve()));
  await settle();
}

async function lastActivityOf(tenantId: string) {
  const d = await appDb().collection('tenants').doc(tenantId).get();
  return (d.data() as { lastActivityAt?: unknown } | undefined)?.lastActivityAt ?? null;
}

async function seedStore(id: string, slug: string) {
  await appDb().collection('tenants').doc(id).set({
    slug,
    name: slug,
    status: 'ACTIVE',
    ownerEmail: `owner@${slug}.com`,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
}

async function run() {
  // ---- Arrange ----------------------------------------------------------
  await seedStore(STORE, STORE);
  await seedStore(OTHER_STORE, OTHER_STORE);

  // ---- trackActivity ----------------------------------------------------
  await runTrackActivity(fakeReq(OTHER_STORE, UserRole.ADMIN));
  check('an ordinary request bumps the store', (await lastActivityOf(OTHER_STORE)) !== null);

  await runTrackActivity(fakeReq(STORE, UserRole.SYSTEM_ADMIN));
  check(
    'a SYSTEM_ADMIN request bumps NOTHING',
    (await lastActivityOf(STORE)) === null,
    '(the operator was writing into the shop)',
  );

  // ---- the platform tenant ----------------------------------------------
  const home = await ensurePlatformTenant();
  invalidatePlatformTenantCache();
  const again = await ensurePlatformTenant();
  check('ensurePlatformTenant is idempotent', home.id === again.id && home.id === PLATFORM_TENANT_ID);

  const homeDoc = await appDb().collection('tenants').doc(home.id).get();
  check('the platform tenant is flagged', isPlatformTenantData(homeDoc.data()));
  check('a store is NOT flagged', !isPlatformTenantData((await appDb().collection('tenants').doc(STORE).get()).data()));

  const listed = await tenantService.list({ limit: 50 });
  const slugs = listed.tenants.map((t) => t.slug);
  check('the console store list hides the platform tenant', !slugs.includes(home.slug));
  check('and still shows the real stores', slugs.includes(STORE) && slugs.includes(OTHER_STORE));
  check('the store total excludes it too', listed.pagination.total === 2, `(got ${listed.pagination.total})`);

  // ---- create: the creator sits in a STORE, the staffer must not ---------
  const created = await platformStaffService.create(
    { name: 'Ops Person', email: 'ops-test@sheez-app.web.app', superuser: true, grants: {} },
    { uid: 'creator-uid', email: 'creator@x.com', tenantId: STORE, tenantSlug: STORE },
  );
  const newUid = created.staff.uid;

  const inStore = await appDb().collection('tenants').doc(STORE).collection('users').doc(newUid).get();
  const inHome = await appDb().collection('tenants').doc(home.id).collection('users').doc(newUid).get();
  check('create() does NOT put the staffer in the creator\'s store', !inStore.exists);
  check('create() homes them on the platform tenant', inHome.exists);
  check('the registry records the platform home', created.staff.homeTenantSlug === home.slug);
  const newClaims = (await adminAuth().getUser(newUid)).customClaims as { tenantId?: string };
  check('the claim points at the platform tenant', newClaims?.tenantId === home.id);

  // ---- relocate: a LEGACY operator still sitting in a store --------------
  const legacy = await adminAuth().createUser({
    email: 'legacy-test@sheez-app.web.app',
    password: 'temp-password-123',
  });
  await appDb().collection('tenants').doc(STORE).collection('users').doc(legacy.uid).set({
    email: legacy.email,
    emailLower: legacy.email,
    name: 'Legacy Operator',
    role: UserRole.SYSTEM_ADMIN,
    isActive: true,
    createdAt: FieldValue.serverTimestamp(),
  });
  await adminAuth().setCustomUserClaims(legacy.uid, {
    tenantId: STORE,
    tenantSlug: STORE,
    role: UserRole.SYSTEM_ADMIN,
  });
  await appDb().collection('platform_staff').doc(legacy.uid).set({
    email: legacy.email,
    emailLower: legacy.email,
    name: 'Legacy Operator',
    isActive: true,
    superuser: false,
    grants: { stores: { read: true } },
    homeTenantId: STORE,
    homeTenantSlug: STORE,
  });
  // The directory row the console counts the store's users from, plus one that
  // belongs to the shop and must not be touched.
  const opLookup = await appDb().collection('tenant_email_lookups').add({
    email: legacy.email,
    emailLower: legacy.email,
    tenantId: STORE,
    userId: legacy.uid,
    isActive: true,
  });
  const shopLookup = await appDb().collection('tenant_email_lookups').add({
    email: 'shopkeeper@store.com',
    emailLower: 'shopkeeper@store.com',
    tenantId: STORE,
    userId: 'someone-else',
    isActive: true,
  });

  const moved = await platformStaffService.relocateHomeToPlatform(legacy.uid);
  check('relocate reports the move', moved.moved && moved.from === STORE && moved.to === home.slug);
  check(
    'the store\'s users collection is clean',
    !(await appDb().collection('tenants').doc(STORE).collection('users').doc(legacy.uid).get()).exists,
  );
  check(
    'the user doc landed on the platform tenant',
    (await appDb().collection('tenants').doc(home.id).collection('users').doc(legacy.uid).get()).exists,
  );
  const movedClaims = (await adminAuth().getUser(legacy.uid)).customClaims as {
    tenantId?: string;
    role?: string;
  };
  check(
    'the claim moved with them, role intact',
    movedClaims?.tenantId === home.id && movedClaims?.role === UserRole.SYSTEM_ADMIN,
  );
  const registry = await appDb().collection('platform_staff').doc(legacy.uid).get();
  check(
    'the registry row follows',
    (registry.data() as { homeTenantId?: string })?.homeTenantId === home.id,
  );
  check(
    'the store stops counting them as one of its users',
    ((await opLookup.get()).data() as { tenantId?: string })?.tenantId === home.id,
  );
  check(
    'a real shop user\'s directory row is untouched',
    ((await shopLookup.get()).data() as { tenantId?: string })?.tenantId === STORE,
  );
  const twice = await platformStaffService.relocateHomeToPlatform(legacy.uid);
  check('relocate is idempotent', twice.moved === false);

  // The staff list must report where the login ACTUALLY is.
  const staffList = await platformStaffService.list();
  const legacyRow = staffList.find((s) => s.uid === legacy.uid) as { homeIsPlatform?: boolean };
  check('the staff list reports the platform home', legacyRow?.homeIsPlatform === true);

  // ---- revoke: no demoting an operator INTO the platform tenant ----------
  const revoked = await platformStaffService.revokePlatformAccess(legacy.uid);
  check('revoke deactivates a platform-homed operator', revoked.deactivated === true);
  const afterRevoke = await appDb()
    .collection('tenants')
    .doc(home.id)
    .collection('users')
    .doc(legacy.uid)
    .get();
  const d = afterRevoke.data() as { isActive?: boolean; role?: string };
  check('the login is switched off', d?.isActive === false);
  check('it is NOT left as an ADMIN of the platform tenant', d?.role !== UserRole.ADMIN);
  check('the Auth user is disabled', (await adminAuth().getUser(legacy.uid)).disabled === true);
  check(
    'the registry row is gone',
    !(await appDb().collection('platform_staff').doc(legacy.uid).get()).exists,
  );

  // ---- a support session can never target the platform tenant ------------
  let refused: unknown = null;
  try {
    await supportSessionService.start({ uid: newUid, email: 'ops-test@sheez-app.web.app' }, home.id, 'poke', 'SUPPORT');
  } catch (err) {
    refused = err;
  }
  check(
    'support cannot act on the platform tenant',
    (refused as { statusCode?: number })?.statusCode === 404,
  );
  const onStore = await supportSessionService.start(
    { uid: newUid, email: 'ops-test@sheez-app.web.app' },
    STORE,
    'poke',
    'SUPPORT',
  );
  check('but a real store still works', !!onStore);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
    console.error(
      '❌ Refusing to run: needs BOTH FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST.\n' +
        "   firebase emulators:exec --only firestore,auth --project sheez-app 'npx tsx scripts/test-platform-staff-isolation.ts'",
    );
    process.exit(1);
  }
  console.log('\nPlatform-staff isolation test\n');
  await run();
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
