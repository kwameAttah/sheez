#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for CONSOLE STORE PROVISIONING (System
 * Console → Add store) and the setup checklist.
 *
 * What this pins, because each one bit us or is a locked product decision:
 *
 *   1. ensureDefaultPlan() survives an EMPTY platform_plans (prod started that
 *      way — provision-smoovie.ts had to hand-seed a plan first) and is
 *      idempotent.
 *
 *   2. The console path forces a password change: the owner doc lands with
 *      mustChangePassword: true. (The legacy portal path keeps its historical
 *      false — there the owner chose their own password.)
 *
 *   3. NO billing line at creation. Provisioning must NOT write
 *      tenants/{t}.billing — a new store reads "Unconfigured" until staff save
 *      the Subscription tab. If deriveBillingState reports configured here,
 *      expiry enforcement silently turned itself on for every new store.
 *
 *   4. The setup checklist flips as the store gets data, and reprovision hands
 *      back a fresh temp password — but only from PENDING_SETUP.
 *
 * REFUSES to run outside the emulators (needs Firestore AND Auth):
 *
 *   cd server
 *   firebase emulators:exec --only firestore,auth --project sheez-app \
 *     'npx tsx scripts/test-console-provision.ts'
 */

import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { adminAuth } from '../src/lib/auth-helpers.js';
import {
  ensureDefaultPlan,
  tenantProvisioningService,
} from '../src/services/super-admin/tenant-provisioning.service.js';
import { setupStatusService } from '../src/services/setup-status.service.js';
import { deriveBillingState } from '../src/lib/billing-state.js';
import { generateTempPassword } from '../src/lib/passwords.js';

if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
  console.error(
    'Refusing to run: FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST must be set.\n' +
      'Run via: firebase emulators:exec --only firestore,auth --project sheez-app ' +
      "'npx tsx scripts/test-console-provision.ts'",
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
  // ---- 1. ensureDefaultPlan on an empty platform_plans --------------------
  const planId = await ensureDefaultPlan();
  const planDoc = await appDb().collection('platform_plans').doc(planId).get();
  check('ensureDefaultPlan seeds a plan when none exist', planDoc.exists);
  check(
    'seeded plan is active with a trial',
    planDoc.data()?.isActive === true && (planDoc.data()?.trialDays ?? 0) > 0,
  );
  const planId2 = await ensureDefaultPlan();
  check('ensureDefaultPlan is idempotent', planId2 === planId);

  // ---- 2. provision with the console parameters ---------------------------
  const tempPassword = generateTempPassword();
  check('temp password is long enough', tempPassword.length >= 12);

  const tenant = await tenantProvisioningService.provisionTenant(
    {
      slug: 'pin-console-store',
      name: 'Pin Console Store',
      ownerEmail: 'pin-console-owner@example.com',
      ownerName: 'Pin Owner',
      ownerPassword: tempPassword,
      ownerPhone: '0240000001',
      mustChangePassword: true,
      planId,
    },
    'test-operator',
  );
  check('provision lands in TRIAL', tenant.status === 'TRIAL');

  const root = appDb().collection('tenants').doc(tenant.id);
  const tenantDoc = (await root.get()).data()!;
  check('NO billing line at creation (store stays Unconfigured)', tenantDoc.billing === undefined);
  const billingState = deriveBillingState(tenantDoc.billing ?? null, Date.now());
  check(
    'deriveBillingState agrees: unconfigured + never blocked',
    !billingState.configured && !billingState.blocked,
  );

  const owner = await adminAuth().getUserByEmail('pin-console-owner@example.com');
  const ownerDoc = (await root.collection('users').doc(owner.uid).get()).data()!;
  check('owner doc forces a password change', ownerDoc.mustChangePassword === true);
  check('owner phone stored', ownerDoc.phone === '0240000001');

  // ---- 3. setup checklist flips with real data ----------------------------
  let setup = await setupStatusService.compute(tenant.id);
  const item = (key: string) => setup.items.find((i) => i.key === key)!;
  check('checklist: billing line todo', item('billing_line').done === false);
  check('checklist: billing line is staff-only', item('billing_line').audience === 'staff');
  check('checklist: owner login todo', item('owner_login').done === false);
  check('checklist: products todo', item('products').done === false);
  check('checklist: not complete', setup.complete === false);

  await root.collection('categories').doc().set({ name: 'Drinks', createdAt: Timestamp.now() });
  await root.collection('products').doc().set({ name: 'Smoothie', createdAt: Timestamp.now() });
  await root.collection('users').doc(owner.uid).set({ lastLoginAt: Timestamp.now() }, { merge: true });
  await root.set(
    {
      billing: {
        mode: 'TRIAL',
        expiresAt: Timestamp.fromDate(new Date(Date.now() + 14 * 86_400_000)),
      },
    },
    { merge: true },
  );
  await root.collection('settings').doc('store').set({ phone: '0240000001' }, { merge: true });

  setup = await setupStatusService.compute(tenant.id);
  check('checklist: billing line done after Subscription save', item('billing_line').done === true);
  check('checklist: owner login done', item('owner_login').done === true);
  check(
    'checklist: categories + products done',
    item('categories').done === true && item('products').done === true,
  );
  check('checklist: all required complete', setup.complete === true);

  // ---- 4. reprovision only from PENDING_SETUP -----------------------------
  let rejected = false;
  try {
    await tenantProvisioningService.reprovisionTenant(tenant.id, 'test-operator');
  } catch {
    rejected = true;
  }
  check('reprovision rejected outside PENDING_SETUP', rejected);

  await root.set({ status: 'PENDING_SETUP' }, { merge: true });
  const re = await tenantProvisioningService.reprovisionTenant(tenant.id, 'test-operator');
  check(
    'reprovision returns a fresh temp password',
    typeof re.tempPassword === 'string' && re.tempPassword.length >= 8,
  );
  check('reprovision restores TRIAL', re.status === 'TRIAL');
  const ownerDoc2 = (await root.collection('users').doc(owner.uid).get()).data()!;
  check('reprovision re-forces password change', ownerDoc2.mustChangePassword === true);

  console.log(`\n${pass} passed, ${fail} failed`);
  if (fail > 0) process.exit(1);
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
