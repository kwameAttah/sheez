#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for PLATFORM STAFF RBAC (atomic
 * section × read/edit/delete grants for Sheez operators).
 *
 * What this pins — each rule IS the security boundary:
 *
 *   1. LEGACY = FULL ACCESS. A SYSTEM_ADMIN with no platform_staff doc is a
 *      superuser (zero-migration rollout; the original operators must never
 *      lock themselves out by deploying this feature).
 *   2. GRANTS ARE ATOMIC. read does not imply edit; edit does not imply
 *      delete; a section absent from the grants map is denied entirely.
 *   3. isActive:false BEATS EVERYTHING — even superuser.
 *   4. THE PATH→SECTION CATALOG routes specific tenant-subresources (devices,
 *      product-image, agent-keys) before the generic /tenants catch-all, and
 *      unknown paths map to null (fail-open by design — the catalog checklist
 *      lives in platform-staff.service.ts).
 *
 * REFUSES to run outside the Firestore emulator:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-staff-rbac.ts'
 */

import { appDb } from '../src/lib/firestore.js';
import {
  platformStaffService,
  sanitizeGrants,
} from '../src/services/platform-staff.service.js';
import { sectionForSystemPath } from '../src/middleware/staffGrants.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error(
    'Refusing to run: FIRESTORE_EMULATOR_HOST must be set.\n' +
      "Run via: firebase emulators:exec --only firestore --project sheez-app 'npx tsx scripts/test-staff-rbac.ts'",
  );
  process.exit(1);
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

async function run() {
  // ---- 1. legacy = full access ---------------------------------------------
  const legacy = await platformStaffService.getAccess('uid-with-no-doc');
  check('legacy operator (no doc) is a superuser', legacy.superuser && legacy.isActive);
  check(
    'legacy operator passes any grant',
    platformStaffService.allowed(legacy, 'payouts', 'delete'),
  );

  // ---- 2. atomic grants ------------------------------------------------------
  await appDb().collection('platform_staff').doc('uid-limited').set({
    email: 'limited@example.com',
    emailLower: 'limited@example.com',
    name: 'Limited Staff',
    isActive: true,
    superuser: false,
    grants: { stores: { read: true, edit: true }, media: { read: true } },
    homeTenantId: 't',
    homeTenantSlug: 't',
  });
  platformStaffService.invalidateAccess('uid-limited');
  const limited = await platformStaffService.getAccess('uid-limited');
  check('doc present → managed (not legacy)', limited.exists && !limited.superuser);
  check('stores.read allowed', platformStaffService.allowed(limited, 'stores', 'read'));
  check('stores.edit allowed', platformStaffService.allowed(limited, 'stores', 'edit'));
  check(
    'stores.delete DENIED (edit ≠ delete)',
    !platformStaffService.allowed(limited, 'stores', 'delete'),
  );
  check('media.read allowed', platformStaffService.allowed(limited, 'media', 'read'));
  check(
    'media.edit DENIED (read ≠ edit)',
    !platformStaffService.allowed(limited, 'media', 'edit'),
  );
  check(
    'unlisted section DENIED entirely',
    !platformStaffService.allowed(limited, 'payouts', 'read'),
  );

  // ---- 3. isActive beats everything -----------------------------------------
  await appDb()
    .collection('platform_staff')
    .doc('uid-disabled')
    .set({
      email: 'off@example.com',
      emailLower: 'off@example.com',
      name: 'Disabled Superuser',
      isActive: false,
      superuser: true,
      grants: {},
      homeTenantId: 't',
      homeTenantSlug: 't',
    });
  platformStaffService.invalidateAccess('uid-disabled');
  const disabled = await platformStaffService.getAccess('uid-disabled');
  check('deactivated staff reads isActive=false (gate 403s)', disabled.isActive === false);

  // ---- 4. path → section catalog --------------------------------------------
  const cases: Array<[string, string | null]> = [
    ['/tenants', 'stores'],
    ['/tenants/abc/reprovision', 'stores'],
    ['/tenants/abc/setup', 'stores'],
    ['/tenants/abc/agent-keys', 'stores'],
    ['/agent-keys/k1/revoke', 'stores'],
    ['/tenants/abc/devices', 'devices'],
    ['/tenants/abc/products/p1/image', 'media'],
    ['/stats', 'stores'],
    ['/leads', 'leads'],
    ['/leads/l1/link', 'leads'],
    ['/lead-form', 'leads'],
    ['/lead-form/reset', 'leads'],
    ['/support/start', 'support'],
    ['/audit', 'audit'],
    ['/api-keys', 'providers'],
    ['/email-config', 'providers'],
    ['/paystack-gateway/test', 'providers'],
    ['/wallet-mode', 'providers'],
    ['/whatsapp-gateway', 'whatsapp'],
    ['/receipt-config/test-send', 'receipt'],
    ['/image-library', 'media'],
    ['/image-library-config', 'media'],
    ['/subscription', 'subscription'],
    ['/sms-wallet/manual-topup', 'sms_wallet'],
    ['/devices/photo', 'devices'],
    ['/staff', 'staff'],
    ['/staff/uid/reset-password', 'staff'],
    ['/some-future-endpoint', null],
  ];
  for (const [path, expected] of cases) {
    const got = sectionForSystemPath(path);
    check(`map ${path} → ${expected ?? 'null (fail-open)'}`, got === expected, `got ${got}`);
  }

  // ---- 5. sanitizeGrants ------------------------------------------------------
  const dirty = sanitizeGrants({
    stores: { read: true, edit: 'yes', bogus: true },
    not_a_section: { read: true },
    media: 'nope',
  });
  check('sanitize keeps stores.read', dirty.stores?.read === true);
  check('sanitize drops non-boolean edit', dirty.stores?.edit === undefined);
  check('sanitize drops unknown sections', !('not_a_section' in dirty));
  check('sanitize drops malformed entries', !('media' in dirty));

  console.log(`\n${pass} passed, ${fail} failed`);
  if (fail > 0) process.exit(1);
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
