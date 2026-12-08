#!/usr/bin/env tsx
/**
 * One-off: provision the "Smoovie Bar & Grill" tenant (slug: smoovie).
 *
 * Why not tenantProvisioningService.provisionTenant?
 *   1. The tenant ADMIN is an EXISTING Firebase Auth user
 *      (ohCGzonlG5Nt3lh6H7TKSX10Bmy2 / test-smoothy@gmail.com) — the standard
 *      path createUser()s and 409s on auth/email-already-exists.
 *   2. platform_plans is empty in prod — the standard path 404s on the plan
 *      lookup, so this script seeds a "standard" plan doc first.
 * Every doc shape below mirrors tenant-provisioning.service.ts /
 * attach-tenant-admin.ts so the tenant is indistinguishable from a
 * portal-provisioned one.
 *
 * Idempotent: safe to re-run; each step is create-if-missing or a merge.
 * Usage:
 *   cd server && npx tsx scripts/provision-smoovie.ts [--dry-run]
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS → SA JSON).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { getAuth } from 'firebase-admin/auth';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';

const DRY_RUN = process.argv.includes('--dry-run');

const SLUG = 'smoovie';
const NAME = 'Smoovie Bar & Grill';
const ADMIN_UID = 'ohCGzonlG5Nt3lh6H7TKSX10Bmy2';
const ADMIN_NAME = 'Smoovie Admin';
const PLAN_ID = 'standard';

const PHONE = '0257946524';
const WHATSAPP = '0553617445';
const SOCIAL = '@smoo_viee';
const BRAND_MAROON = '#7A2430';

// Same defaults tenant-provisioning.service.ts seeds (customerTiers /
// ghanaTaxRates at :26-39).
const CUSTOMER_TIERS = [
  { name: 'New', color: '#9CA3AF', sortOrder: 0, isDefault: true, ruleLogic: 'AND' },
  { name: 'Regular', color: '#3B82F6', sortOrder: 10, isDefault: false, ruleLogic: 'AND' },
  { name: 'Loyal', color: '#8B5CF6', sortOrder: 20, isDefault: false, ruleLogic: 'AND' },
  { name: 'VIP', color: '#F59E0B', sortOrder: 30, isDefault: false, ruleLogic: 'OR' },
];
const GHANA_TAX_RATES = [
  { name: 'NHIL', code: 'NHIL', type: 'NHIL', rate: 2.5, computeOrder: 0, isCompounding: false },
  { name: 'GETFund Levy', code: 'GETFUND', type: 'GETFUND_LEVY', rate: 2.5, computeOrder: 0, isCompounding: false },
  { name: 'COVID-19 HRL', code: 'COVID-HRL', type: 'COVID_LEVY', rate: 1.0, computeOrder: 0, isCompounding: false },
  { name: 'VAT', code: 'VAT', type: 'VAT', rate: 15.0, computeOrder: 1, isCompounding: true },
];

function log(line: string) {
  console.log(`${DRY_RUN ? '[dry-run] ' : ''}${line}`);
}

async function main() {
  const db = appDb();
  const auth = getAuth();
  const now = FieldValue.serverTimestamp();

  console.log(`Provision Smoovie${DRY_RUN ? ' (DRY RUN — no writes)' : ''}`);

  // 0. The admin Auth user must already exist.
  const authUser = await auth.getUser(ADMIN_UID);
  const email = (authUser.email || '').toLowerCase().trim();
  if (!email) throw new Error(`Auth user ${ADMIN_UID} has no email`);
  log(`admin auth user ok: ${email}`);

  // 1. Plan (platform_plans is empty in prod; provisioning parity needs one).
  const planRef = db.collection('platform_plans').doc(PLAN_ID);
  const planSnap = await planRef.get();
  if (planSnap.exists) {
    log(`plan "${PLAN_ID}" already exists — skip`);
  } else {
    log(`+ create platform_plans/${PLAN_ID} (maxUsers 10, maxProducts 500)`);
    if (!DRY_RUN) {
      await planRef.set({
        tier: 'STANDARD',
        name: 'Standard',
        description: 'Standard plan',
        trialDays: 14,
        maxUsers: 10,
        maxProducts: 500,
        isActive: true,
        createdAt: now,
        updatedAt: now,
      });
    }
  }
  const plan = { trialDays: 14, maxUsers: 10, maxProducts: 500, ...(planSnap.data() ?? {}) };

  // 2. Tenant doc (create-if-missing by slug).
  const slugDup = await db.collection('tenants').where('slug', '==', SLUG).limit(1).get();
  let tenantRef;
  if (!slugDup.empty) {
    tenantRef = slugDup.docs[0].ref;
    log(`tenant "${SLUG}" already exists (${tenantRef.id}) — reuse`);
  } else {
    tenantRef = db.collection('tenants').doc();
    const trialEndsAt = new Date(Date.now() + (plan.trialDays || 14) * 24 * 60 * 60 * 1000);
    log(`+ create tenants/${tenantRef.id} (slug ${SLUG}, PENDING_SETUP)`);
    if (!DRY_RUN) {
      await tenantRef.set({
        id: tenantRef.id,
        slug: SLUG,
        name: NAME,
        status: 'PENDING_SETUP',
        ownerEmail: email,
        maxUsers: plan.maxUsers,
        maxProducts: plan.maxProducts,
        schemaVersion: 1,
        trialEndsAt: Timestamp.fromDate(trialEndsAt),
        metadata: {
          description: 'Smoothies, boba, milkshakes, grills & Ghanaian favourites.',
          cuisineType: 'Smoothies · Bar & Grill',
          phone: PHONE,
        },
        createdAt: Timestamp.fromDate(new Date()),
        updatedAt: now,
      });
    }
  }
  const tenantId = tenantRef.id;
  const root = db.collection('tenants').doc(tenantId);

  // 3. settings/store — full seed shape from seedTenantFirestore (:102-130)
  //    plus Smoovie identity. Only written when the doc doesn't exist, so a
  //    re-run never clobbers later admin edits. Logo is set by the menu seed.
  const settingsRef = root.collection('settings').doc('store');
  if ((await settingsRef.get()).exists) {
    log('settings/store already exists — skip');
  } else {
    log('+ seed settings/store (Ghana defaults + Smoovie identity)');
    if (!DRY_RUN) {
      await settingsRef.set({
        name: NAME,
        address: null,
        phone: `${PHONE} / ${WHATSAPP} (WhatsApp)`,
        email,
        logo: null,
        currency: 'GHS',
        currencySymbol: 'GH₵',
        taxRate: 16,
        taxEnabled: true,
        receiptHeader: 'Thank you for choosing Smoovie Bar & Grill!',
        receiptFooter: `Call ${PHONE} · WhatsApp ${WHATSAPP} · IG/TikTok ${SOCIAL}`,
        showLogoOnReceipt: true,
        posShowOrderType: true,
        posDefaultOrderType: 'DINE_IN',
        posShowTableSelect: true,
        posShowKitchenNotes: true,
        posShowCustomer: true,
        posShowPaymentMethod: true,
        posDefaultPayment: 'CASH',
        posShowSplitPayment: true,
        posShowSmsReceipt: true,
        posShowSalesTotal: true,
        kitchenRecipesEnabled: true,
        modifiersEnabled: false,
        orderSmsEnabled: false,
        onlinePayEnabled: false,
        primaryColor: BRAND_MAROON,
        updatedAt: now,
      });
    }
  }

  // 4. Customer tiers / tax rates / default SMS segment — seed only when the
  //    collection is empty (same rule the provisioning service relies on).
  const seedCollection = async (
    name: string,
    docs: Array<Record<string, unknown>>,
  ) => {
    const col = root.collection(name);
    if (!(await col.limit(1).get()).empty) {
      log(`${name} already seeded — skip`);
      return;
    }
    log(`+ seed ${name} (${docs.length})`);
    if (DRY_RUN) return;
    const batch = db.batch();
    for (const doc of docs) batch.set(col.doc(), doc);
    await batch.commit();
  };

  await seedCollection(
    'customer_tiers',
    CUSTOMER_TIERS.map((t) => ({
      name: t.name,
      nameLower: t.name.toLowerCase(),
      color: t.color,
      sortOrder: t.sortOrder,
      minOrders: null,
      minSpentCents: null,
      ruleLogic: t.ruleLogic,
      isDefault: t.isDefault,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    })),
  );
  await seedCollection(
    'tax_rates',
    GHANA_TAX_RATES.map((t) => ({
      name: t.name,
      nameLower: t.name.toLowerCase(),
      code: t.code,
      type: t.type,
      rate: t.rate,
      appliesToAll: true,
      isDefault: false,
      isActive: true,
      description: null,
      showOnReceipt: true,
      computeOrder: t.computeOrder,
      isCompounding: t.isCompounding,
      createdAt: now,
      updatedAt: now,
    })),
  );
  await seedCollection('customer_segments', [
    {
      name: 'All customers',
      nameLower: 'all customers',
      type: 'ALL',
      description: 'Everyone who has opted in to SMS.',
      tierId: null,
      tierName: null,
      tierColor: null,
      groupId: null,
      groupName: null,
      rules: null,
      customerCount: 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    },
  ]);

  // 5. Attach the EXISTING admin (attach-tenant-admin.ts contract).
  log(`+ claims {tenantId, tenantSlug, role:ADMIN} on ${ADMIN_UID} + revoke refresh tokens`);
  if (!DRY_RUN) {
    await auth.setCustomUserClaims(ADMIN_UID, { tenantId, tenantSlug: SLUG, role: 'ADMIN' });
    await auth.revokeRefreshTokens(ADMIN_UID);
  }
  const userRef = root.collection('users').doc(ADMIN_UID);
  const userExists = (await userRef.get()).exists;
  log(`${userExists ? '=' : '+'} user doc tenants/${tenantId}/users/${ADMIN_UID}`);
  if (!DRY_RUN) {
    await userRef.set(
      {
        email,
        emailLower: email,
        name: ADMIN_NAME,
        nameLower: ADMIN_NAME.toLowerCase(),
        phone: authUser.phoneNumber ?? null,
        role: 'ADMIN',
        isActive: true,
        mustChangePassword: false,
        updatedAt: now,
        ...(userExists ? {} : { createdAt: now, lastLoginAt: null }),
      },
      { merge: true },
    );
  }
  const lookupSnap = await db
    .collection('tenant_email_lookups')
    .where('emailLower', '==', email)
    .get();
  const lookup = lookupSnap.docs.find((d) => (d.data() as { tenantId: string }).tenantId === tenantId);
  log(`${lookup ? '=' : '+'} tenant_email_lookups for ${email}`);
  if (!DRY_RUN) {
    if (lookup) {
      await lookup.ref.set({ userId: ADMIN_UID, role: 'ADMIN', isActive: true, updatedAt: now }, { merge: true });
    } else {
      await db.collection('tenant_email_lookups').add({
        email,
        emailLower: email,
        tenantId,
        userId: ADMIN_UID,
        role: 'ADMIN',
        isActive: true,
        createdAt: now,
        updatedAt: now,
      });
    }
  }

  // 6. Subscription (create-if-missing) + enable all platform features.
  const subSnap = await db
    .collection('platform_subscriptions')
    .where('tenantId', '==', tenantId)
    .limit(1)
    .get();
  if (!subSnap.empty) {
    log('subscription already exists — skip');
  } else {
    log(`+ platform_subscriptions (plan ${PLAN_ID}, MONTHLY, ACTIVE)`);
    if (!DRY_RUN) {
      const start = new Date();
      const end = new Date(start);
      end.setMonth(end.getMonth() + 1);
      await db.collection('platform_subscriptions').add({
        tenantId,
        planId: PLAN_ID,
        billingCycle: 'MONTHLY',
        status: 'ACTIVE',
        currentPeriodStart: Timestamp.fromDate(start),
        currentPeriodEnd: Timestamp.fromDate(end),
        paystackSubscriptionCode: null,
        paystackCustomerCode: null,
        cancelledAt: null,
        cancelReason: null,
        createdAt: now,
        updatedAt: now,
      });
    }
  }

  const pfSnap = await db.collection('platform_features').get();
  log(`+ enable ${pfSnap.size} platform features (tenant_features merge)`);
  if (!DRY_RUN) {
    const batch = db.batch();
    for (const pf of pfSnap.docs) {
      batch.set(
        db.collection('tenant_features').doc(`${tenantId}__${pf.id}`),
        { tenantId, platformFeatureId: pf.id, enabled: true, updatedAt: now },
        { merge: true },
      );
    }
    await batch.commit();
  }

  // 7. Activate.
  log('+ tenant status → TRIAL');
  if (!DRY_RUN) {
    await tenantRef.set({ status: 'TRIAL', updatedAt: now }, { merge: true });
  }

  console.log(`\n🎉 Done. tenantId=${tenantId} slug=${SLUG}`);
  console.log('Next: npx tsx scripts/migrate-branches.ts --tenant=' + tenantId);
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error('❌ Failed:', err);
    process.exit(1);
  });
