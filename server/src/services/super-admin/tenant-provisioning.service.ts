import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { UserRole } from '../../constants/enums.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';
import { appDb } from '../../lib/firestore.js';
import { adminAuth, setUserClaims } from '../../lib/auth-helpers.js';
import { generateTempPassword } from '../../lib/passwords.js';

/**
 * Tenant provisioning — Firestore + Firebase Auth.
 *
 * Sheez was migrated off Vercel + per-tenant Postgres schemas to Cloud Run
 * + Firestore + Firebase Auth. This service no longer creates a Postgres schema
 * or runs `prisma db push`; it provisions the tenant entirely in Firestore:
 *   - thin central rows are kept (Tenant/Subscription/TenantFeature/EmailLookup)
 *     because resolveTenant + super-admin reads still consume them;
 *   - the owner is created in Firebase Auth with tenant custom claims;
 *   - the tenant's Firestore subtree is seeded.
 *
 * Self-healing collections are intentionally NOT seeded here — they create their
 * defaults on first read: permissions/role_permissions (permission.service),
 * settings/store (settings.service), credit_wallet (credit-wallet.service).
 * Only customer_tiers and tax_rates need an explicit seed.
 */

// Default Ghana customer tiers (no self-heal — seeded at provisioning).
const customerTiers = [
  { name: 'New', color: '#9CA3AF', sortOrder: 0, isDefault: true, ruleLogic: 'AND' as const },
  { name: 'Regular', color: '#3B82F6', sortOrder: 10, isDefault: false, ruleLogic: 'AND' as const },
  { name: 'Loyal', color: '#8B5CF6', sortOrder: 20, isDefault: false, ruleLogic: 'AND' as const },
  { name: 'VIP', color: '#F59E0B', sortOrder: 30, isDefault: false, ruleLogic: 'OR' as const },
];

// Default Ghana tax rates (no self-heal — seeded at provisioning).
const ghanaTaxRates = [
  { name: 'NHIL', code: 'NHIL', type: 'NHIL', rate: 2.5, computeOrder: 0, isCompounding: false },
  { name: 'GETFund Levy', code: 'GETFUND', type: 'GETFUND_LEVY', rate: 2.5, computeOrder: 0, isCompounding: false },
  { name: 'COVID-19 HRL', code: 'COVID-HRL', type: 'COVID_LEVY', rate: 1.0, computeOrder: 0, isCompounding: false },
  { name: 'VAT', code: 'VAT', type: 'VAT', rate: 15.0, computeOrder: 1, isCompounding: true },
];

interface ProvisionInput {
  slug: string;
  name: string;
  ownerEmail: string;
  ownerName: string;
  ownerPassword: string;
  planId: string;
  /** Stored on the owner's user doc (the console's Add-store form collects it). */
  ownerPhone?: string | null;
  /**
   * Force a password change on first login. The System Console path passes
   * true — it generates a temp password handed to the owner out-of-band. The
   * legacy portal path omits it (there the owner chose their own password).
   */
  mustChangePassword?: boolean;
}

/**
 * Seed the tenant's Firestore subtree and create the owner in Firebase Auth.
 * Returns the owner's Firebase Auth uid (used as the user doc id + emailLookup).
 */
async function seedTenantFirestore(
  tenantId: string,
  tenantSlug: string,
  options: {
    storeName: string;
    ownerEmail: string;
    ownerName: string;
    ownerPassword: string;
    ownerPhone?: string | null;
    mustChangePassword?: boolean;
  },
): Promise<string> {
  const email = options.ownerEmail.toLowerCase().trim();
  const root = appDb().collection('tenants').doc(tenantId);

  // 1. Owner in Firebase Auth (global namespace — surface a clean conflict).
  let uid: string;
  try {
    const authUser = await adminAuth().createUser({
      email,
      password: options.ownerPassword,
      displayName: options.ownerName,
      disabled: false,
    });
    uid = authUser.uid;
  } catch (err) {
    const code = (err as { code?: string }).code;
    if (code === 'auth/email-already-exists') {
      throw new AppError(409, 'This email already has a Sheez account');
    }
    throw err;
  }

  // 2. Tenant custom claims so the client's ID token carries tenant + role.
  await setUserClaims(uid, { tenantId, tenantSlug, role: UserRole.ADMIN });

  const now = FieldValue.serverTimestamp();

  // 3. Owner user doc (shape matches user.service).
  await root.collection('users').doc(uid).set({
    email,
    emailLower: email,
    name: options.ownerName,
    nameLower: options.ownerName.toLowerCase(),
    phone: options.ownerPhone ?? null,
    role: UserRole.ADMIN,
    isActive: true,
    mustChangePassword: options.mustChangePassword ?? false,
    createdAt: now,
    updatedAt: now,
    lastLoginAt: null,
  });

  // 4. Store settings (settings.service self-heals to DEFAULTS, but seed Ghana
  //    currency + the real store identity up front). Full SettingsDoc shape.
  await root.collection('settings').doc('store').set({
    name: options.storeName,
    address: null,
    phone: null,
    email,
    logo: null,
    currency: 'GHS',
    currencySymbol: 'GH₵',
    taxRate: 16,
    taxEnabled: true,
    receiptHeader: 'Thank you for shopping with us!',
    receiptFooter: 'Visit again soon!',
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
    posShowSessionCloseTotal: true,
    kitchenRecipesEnabled: true,
    modifiersEnabled: false,
    orderSmsEnabled: false,
    onlinePayEnabled: false,
    updatedAt: now,
  });

  // 5. Customer tiers (shape matches customer-tier.service).
  const tierBatch = appDb().batch();
  for (const tier of customerTiers) {
    tierBatch.set(root.collection('customer_tiers').doc(), {
      name: tier.name,
      nameLower: tier.name.toLowerCase(),
      color: tier.color,
      sortOrder: tier.sortOrder,
      minOrders: null,
      minSpentCents: null,
      ruleLogic: tier.ruleLogic,
      isDefault: tier.isDefault,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
  }
  await tierBatch.commit();

  // 6. Tax rates (shape matches tax-rate.service).
  const taxBatch = appDb().batch();
  for (const tax of ghanaTaxRates) {
    taxBatch.set(root.collection('tax_rates').doc(), {
      name: tax.name,
      nameLower: tax.name.toLowerCase(),
      code: tax.code,
      type: tax.type,
      rate: tax.rate,
      appliesToAll: true,
      isDefault: false,
      isActive: true,
      description: null,
      showOnReceipt: true,
      computeOrder: tax.computeOrder,
      isCompounding: tax.isCompounding,
      createdAt: now,
      updatedAt: now,
    });
  }
  await taxBatch.commit();

  // 7. Default SMS audience — an "All customers" segment so the SMS campaign
  //    composer always has at least one selectable audience (resolves to every
  //    opted-in customer via smsSegmentService's ALL branch). There is no
  //    self-heal for segments and campaign-create requires >=1 segment, so seed
  //    it explicitly like customer_tiers/tax_rates above. (groupId/groupName are
  //    null here; they're populated only for GROUP_BASED segments.)
  await root.collection('customer_segments').doc().set({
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
  });

  return uid;
}

/**
 * The console create-store path always provisions against a real plan doc, but
 * prod's platform_plans started EMPTY (provision-smoovie.ts had to hand-seed
 * one before the standard path would run). Resolve, in order: the canonical
 * `standard` doc → any active plan → seed `standard` with the same shape the
 * smoovie script used. Idempotent; returns the planId to provision with.
 */
export async function ensureDefaultPlan(): Promise<string> {
  const ref = appDb().collection('platform_plans').doc('standard');
  if ((await ref.get()).exists) return 'standard';

  const active = await appDb()
    .collection('platform_plans')
    .where('isActive', '==', true)
    .limit(1)
    .get();
  if (!active.empty) return active.docs[0].id;

  await ref.set({
    tier: 'STANDARD',
    name: 'Standard',
    description: 'Standard plan',
    trialDays: 14,
    maxUsers: 10,
    maxProducts: 500,
    isActive: true,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  return 'standard';
}

export const tenantProvisioningService = {
  /**
   * Full provisioning orchestrator (Firestore + Firebase Auth).
   */
  async provisionTenant(input: ProvisionInput, superAdminId: string) {
    const { slug, name, ownerEmail, ownerName, ownerPassword, planId, ownerPhone, mustChangePassword } = input;

    const slugLower = slug.toLowerCase().trim();
    const emailLower = ownerEmail.toLowerCase().trim();

    // 1. Validate slug uniqueness (Firestore)
    const slugDup = await appDb().collection('tenants').where('slug', '==', slugLower).limit(1).get();
    if (!slugDup.empty) {
      throw new AppError(409, 'A tenant with this slug already exists');
    }

    // 2. Owner email not already used (Firestore)
    const ownerDup = await appDb().collection('tenants').where('ownerEmail', '==', emailLower).limit(1).get();
    if (!ownerDup.empty) {
      throw new AppError(409, 'This email is already the owner of another tenant');
    }

    // 3. Validate plan exists (Firestore platform_plans)
    const planDoc = await appDb().collection('platform_plans').doc(planId).get();
    if (!planDoc.exists) {
      throw new AppError(404, 'Selected plan not found');
    }
    const plan = { id: planDoc.id, ...(planDoc.data() as any) };

    // 4. Create tenant doc (PENDING_SETUP) + owner email lookup (Firestore).
    const createdAt = new Date();
    const trialEndsAt = new Date(Date.now() + ((plan as any).trialDays || 14) * 24 * 60 * 60 * 1000);
    const tenantRef = appDb().collection('tenants').doc();
    const tenant = {
      id: tenantRef.id,
      slug: slugLower,
      name: name.trim(),
      status: 'PENDING_SETUP' as string,
      ownerEmail: emailLower,
      maxUsers: plan.maxUsers,
      maxProducts: plan.maxProducts,
      schemaVersion: 1,
      trialEndsAt,
      metadata: null as Record<string, unknown> | null,
      createdAt,
    };
    await tenantRef.set(
      {
        ...tenant,
        trialEndsAt: Timestamp.fromDate(trialEndsAt),
        createdAt: Timestamp.fromDate(createdAt),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    await appDb().collection('tenant_email_lookups').add({
      email: emailLower,
      emailLower,
      tenantId: tenantRef.id,
      userId: 'pending',
      role: 'ADMIN',
      isActive: true,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    try {
      // 5. Provision owner in Firebase Auth + seed the tenant's Firestore subtree.
      const ownerUid = await seedTenantFirestore(tenant.id, tenant.slug, {
        storeName: name,
        ownerEmail,
        ownerName,
        ownerPassword,
        ownerPhone,
        mustChangePassword,
      });

      // 6. Update email lookup with the actual owner uid (Firestore)
      const lookupSnap = await appDb()
        .collection('tenant_email_lookups')
        .where('tenantId', '==', tenant.id)
        .get();
      const lookupBatch = appDb().batch();
      for (const d of lookupSnap.docs) {
        if ((d.data() as any).email === emailLower) {
          lookupBatch.set(d.ref, { userId: ownerUid, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
        }
      }
      await lookupBatch.commit();

      // 7. Create subscription
      const now = new Date();
      const periodEnd = new Date(now);
      periodEnd.setMonth(periodEnd.getMonth() + 1);

      await appDb().collection('platform_subscriptions').add({
        tenantId: tenant.id,
        planId: plan.id,
        billingCycle: 'MONTHLY',
        status: 'ACTIVE',
        currentPeriodStart: Timestamp.fromDate(now),
        currentPeriodEnd: Timestamp.fromDate(periodEnd),
        paystackSubscriptionCode: null,
        paystackCustomerCode: null,
        cancelledAt: null,
        cancelReason: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      // 8. Enable all platform features for this tenant (Firestore tenant_features)
      const pfSnap = await appDb().collection('platform_features').get();
      const featureBatch = appDb().batch();
      for (const pf of pfSnap.docs) {
        featureBatch.set(
          appDb().collection('tenant_features').doc(`${tenant.id}__${pf.id}`),
          { tenantId: tenant.id, platformFeatureId: pf.id, enabled: true, updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
      }
      await featureBatch.commit();

      // 9. Activate (TRIAL) — Firestore tenant doc.
      await tenantRef.set({ status: 'TRIAL', updatedAt: FieldValue.serverTimestamp() }, { merge: true });

      // 10. Audit log
      await auditService.log(
        'TENANT',
        'PROVISION',
        superAdminId,
        tenant.id,
        undefined,
        { slug, name, ownerEmail, planTier: plan.tier },
      );

      return {
        ...tenant,
        status: 'TRIAL',
        currentPlan: { tier: plan.tier, name: plan.name },
      };
    } catch (err) {
      // Leave tenant in PENDING_SETUP so reprovision can retry
      await auditService.log(
        'TENANT',
        'PROVISION_FAILED',
        superAdminId,
        tenant.id,
        undefined,
        { slug, error: err instanceof Error ? err.message : 'Unknown error' },
      );
      throw err;
    }
  },

  /**
   * Retry provisioning for a tenant stuck in PENDING_SETUP (Firestore + Auth).
   * If the owner already exists in Firebase Auth (from a partial attempt), its
   * password is reset and tenant claims re-applied instead of re-creating.
   */
  async reprovisionTenant(tenantId: string, superAdminId: string) {
    const tenantSnap = await appDb().collection('tenants').doc(tenantId).get();
    if (!tenantSnap.exists) {
      throw new AppError(404, 'Tenant not found');
    }
    const tenant = { id: tenantSnap.id, ...(tenantSnap.data() as any) };

    if (tenant.status !== 'PENDING_SETUP') {
      throw new AppError(400, 'Only tenants in PENDING_SETUP status can be reprovisioned');
    }

    // Existing subscription (if any) → its plan; else the FREE plan.
    const subsSnap = await appDb().collection('platform_subscriptions').where('tenantId', '==', tenantId).get();
    const existingSub = subsSnap.docs
      .map((d) => ({ id: d.id, ...(d.data() as any) }))
      .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0))[0];

    let plan: any = null;
    if (existingSub?.planId) {
      const pd = await appDb().collection('platform_plans').doc(existingSub.planId).get();
      plan = pd.exists ? { id: pd.id, ...(pd.data() as any) } : null;
    }
    if (!plan) {
      const freeSnap = await appDb().collection('platform_plans').where('tier', '==', 'FREE').get();
      plan = freeSnap.docs.map((d) => ({ id: d.id, ...(d.data() as any) })).find((p) => p.isActive) ?? null;
    }
    if (!plan) {
      throw new AppError(404, 'No plan found for reprovisioning');
    }

    // ADMIN email lookup for the owner name.
    const adminLookupSnap = await appDb().collection('tenant_email_lookups').where('tenantId', '==', tenantId).get();
    const adminLookup = adminLookupSnap.docs.map((d) => d.data() as any).find((l) => l.role === 'ADMIN');
    const ownerName = adminLookup?.email ?? tenant.ownerEmail;
    const tempPassword = generateTempPassword();
    const email = tenant.ownerEmail.toLowerCase().trim();

    // Owner may already exist in Firebase Auth from a partial attempt.
    let ownerUid: string;
    try {
      const existingUser = await adminAuth().getUserByEmail(email);
      ownerUid = existingUser.uid;
      await adminAuth().updateUser(ownerUid, { password: tempPassword, displayName: ownerName });
      await setUserClaims(ownerUid, { tenantId, tenantSlug: tenant.slug, role: UserRole.ADMIN });
      // Ensure the Firestore subtree exists (idempotent set of user doc + seed).
      const now = FieldValue.serverTimestamp();
      await appDb().collection('tenants').doc(tenantId).collection('users').doc(ownerUid).set(
        {
          email,
          emailLower: email,
          name: ownerName,
          nameLower: ownerName.toLowerCase(),
          phone: null,
          role: UserRole.ADMIN,
          isActive: true,
          mustChangePassword: true,
          updatedAt: now,
        },
        { merge: true },
      );
    } catch (err) {
      const code = (err as { code?: string }).code;
      if (code === 'auth/user-not-found') {
        ownerUid = await seedTenantFirestore(tenantId, tenant.slug, {
          storeName: tenant.name,
          ownerEmail: tenant.ownerEmail,
          ownerName,
          ownerPassword: tempPassword,
          // A generated password was handed back to the operator, so the seed
          // path must force the change exactly like the update path above.
          mustChangePassword: true,
        });
      } else {
        throw err;
      }
    }

    const reLookupBatch = appDb().batch();
    for (const d of adminLookupSnap.docs) {
      if ((d.data() as any).email === email) {
        reLookupBatch.set(d.ref, { userId: ownerUid, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      }
    }
    await reLookupBatch.commit();

    // Create subscription if missing (Firestore)
    if (!existingSub) {
      const now = new Date();
      const periodEnd = new Date(now);
      periodEnd.setMonth(periodEnd.getMonth() + 1);
      await appDb().collection('platform_subscriptions').add({
        tenantId,
        planId: plan.id,
        billingCycle: 'MONTHLY',
        status: 'ACTIVE',
        currentPeriodStart: Timestamp.fromDate(now),
        currentPeriodEnd: Timestamp.fromDate(periodEnd),
        paystackSubscriptionCode: null,
        paystackCustomerCode: null,
        cancelledAt: null,
        cancelReason: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }

    // Enable all platform features for this tenant (Firestore tenant_features)
    const pfSnap = await appDb().collection('platform_features').get();
    const featureBatch = appDb().batch();
    for (const pf of pfSnap.docs) {
      featureBatch.set(
        appDb().collection('tenant_features').doc(`${tenantId}__${pf.id}`),
        { tenantId, platformFeatureId: pf.id, enabled: true, updatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    }
    await featureBatch.commit();

    await appDb().collection('tenants').doc(tenantId).set(
      { status: 'TRIAL', updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'TENANT',
      'REPROVISION',
      superAdminId,
      tenantId,
      undefined,
      { tempPasswordGenerated: true },
    );

    return { ...tenant, status: 'TRIAL', tempPassword };
  },
};
