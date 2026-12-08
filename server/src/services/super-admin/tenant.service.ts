import { FieldValue, Timestamp, AggregateField } from 'firebase-admin/firestore';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';
import { appDb } from '../../lib/firestore.js';
import { fromCents } from '../../lib/money.js';
import { adminAuth } from '../../lib/auth-helpers.js';
import { isPlatformTenantData } from '../../lib/platform-tenant.js';

interface ListParams {
  page?: number;
  limit?: number;
  search?: string;
  status?: string;
  planTier?: string;
  sortBy?: string;
  sortOrder?: 'asc' | 'desc';
}

interface CreateTenantInput {
  slug: string;
  name: string;
  ownerEmail: string;
  dbUrl: string;
  dbHost?: string;
  dbName?: string;
  maxUsers?: number;
  maxProducts?: number;
  metadata?: any;
}

interface UpdateTenantInput {
  name?: string;
  ownerEmail?: string;
  phone?: string;
  address?: string;
  city?: string;
  country?: string;
  logo?: string;
  maxUsers?: number;
  maxProducts?: number;
  metadata?: any;
}

// ─── Firestore helpers ──────────────────────────────────────────────────────
//
// The platform-managed tenant doc lives at /tenants/{tenantId}. Per
// firestore.rules, clients can read but not write — server writes via the
// Admin SDK bypass rules. Tenant app data continues to live in
// /tenants/{tenantId}/<sub-collections>/.

function tenantDoc(id: string) {
  return appDb().collection('tenants').doc(id);
}

// Central data, now in Firestore.
function platformSubscriptions() {
  return appDb().collection('platform_subscriptions');
}
function platformPlans() {
  return appDb().collection('platform_plans');
}
function emailLookupsCol() {
  return appDb().collection('tenant_email_lookups');
}

/** Active subscription (+ plan snapshot) for a tenant, from Firestore. */
async function activeSubWithPlan(tenantId: string): Promise<any | null> {
  const snap = await platformSubscriptions().where('tenantId', '==', tenantId).get();
  const active = snap.docs
    .map((d) => ({ id: d.id, ...(d.data() as any) }))
    .filter((s) => s.status === 'ACTIVE')
    .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0))[0];
  if (!active) return null;
  const planDoc = await platformPlans().doc(active.planId).get();
  return { ...active, plan: planDoc.exists ? { id: planDoc.id, ...(planDoc.data() as any) } : null };
}

function tsToDate(value: unknown): Date | null {
  if (!value) return null;
  if (value instanceof Timestamp) return value.toDate();
  if (value instanceof Date) return value;
  if (typeof value === 'string' || typeof value === 'number') {
    const d = new Date(value);
    return Number.isNaN(d.getTime()) ? null : d;
  }
  return null;
}

interface FirestoreTenant {
  id: string;
  slug: string;
  name: string;
  status: string;
  ownerEmail: string;
  phone: string | null;
  address: string | null;
  city: string | null;
  country: string | null;
  logo: string | null;
  maxUsers: number;
  maxProducts: number;
  schemaVersion: number;
  trialEndsAt: Date | null;
  suspendedAt: Date | null;
  suspendedReason: string | null;
  archivedAt: Date | null;
  lastActivityAt: Date | null;
  metadata: Record<string, unknown> | null;
  customDomain: {
    host: string;
    status: string;
    kind: string;
    provider: string;
    requestedAt: Date | null;
    verifiedAt: Date | null;
    note: string | null;
  } | null;
  createdAt: Date;
  updatedAt: Date;
}

function mapTenantSnapshot(
  snap: FirebaseFirestore.DocumentSnapshot,
): FirestoreTenant | null {
  if (!snap.exists) return null;
  const d = snap.data() as Record<string, unknown>;
  return {
    id: snap.id,
    slug: String(d.slug ?? ''),
    name: String(d.name ?? ''),
    status: String(d.status ?? 'PENDING_SETUP'),
    ownerEmail: String(d.ownerEmail ?? ''),
    phone: (d.phone as string | undefined) ?? null,
    address: (d.address as string | undefined) ?? null,
    city: (d.city as string | undefined) ?? null,
    country: (d.country as string | undefined) ?? null,
    logo: (d.logo as string | undefined) ?? null,
    maxUsers: Number(d.maxUsers ?? 5),
    maxProducts: Number(d.maxProducts ?? 100),
    schemaVersion: Number(d.schemaVersion ?? 1),
    trialEndsAt: tsToDate(d.trialEndsAt),
    suspendedAt: tsToDate(d.suspendedAt),
    suspendedReason: (d.suspendedReason as string | undefined) ?? null,
    archivedAt: tsToDate(d.archivedAt),
    lastActivityAt: tsToDate(d.lastActivityAt),
    metadata: (d.metadata as Record<string, unknown> | undefined) ?? null,
    customDomain: mapCustomDomain(d.customDomain),
    createdAt: tsToDate(d.createdAt) ?? new Date(0),
    updatedAt: tsToDate(d.updatedAt) ?? new Date(0),
  };
}

function mapCustomDomain(value: unknown): FirestoreTenant['customDomain'] {
  if (!value || typeof value !== 'object') return null;
  const cd = value as Record<string, unknown>;
  if (!cd.host) return null;
  return {
    host: String(cd.host),
    status: String(cd.status ?? 'none'),
    kind: String(cd.kind ?? 'full'),
    provider: String(cd.provider ?? 'firebase-hosting'),
    requestedAt: tsToDate(cd.requestedAt),
    verifiedAt: tsToDate(cd.verifiedAt),
    note: (cd.note as string | undefined) ?? null,
  };
}

async function getTenantById(id: string): Promise<FirestoreTenant | null> {
  const snap = await tenantDoc(id).get();
  return mapTenantSnapshot(snap);
}

async function getTenantBySlug(slug: string): Promise<FirestoreTenant | null> {
  const snap = await appDb()
    .collection('tenants')
    .where('slug', '==', slug)
    .limit(1)
    .get();
  if (snap.empty) return null;
  return mapTenantSnapshot(snap.docs[0]);
}

async function getTenantByOwnerEmail(
  ownerEmail: string,
): Promise<FirestoreTenant | null> {
  const snap = await appDb()
    .collection('tenants')
    .where('ownerEmail', '==', ownerEmail)
    .limit(1)
    .get();
  if (snap.empty) return null;
  return mapTenantSnapshot(snap.docs[0]);
}

interface ListAllResult {
  tenants: FirestoreTenant[];
  total: number;
}

/**
 * Every STORE. The platform's own tenant (where console operators' logins live
 * — see lib/platform-tenant.ts) is a tenant doc but not a shop: it has no
 * owner, no products and no billing, and listing it would put Sheez itself
 * in its own customer list and in every count derived from it. This is the one
 * choke point for `list()`, `getAllUsage()` and the search behind them.
 */
async function listAllTenants(): Promise<FirestoreTenant[]> {
  const snap = await appDb().collection('tenants').get();
  const out: FirestoreTenant[] = [];
  for (const doc of snap.docs) {
    if (isPlatformTenantData(doc.data())) continue;
    const t = mapTenantSnapshot(doc);
    if (t) out.push(t);
  }
  return out;
}

function applyListFilters(
  tenants: FirestoreTenant[],
  params: ListParams,
): FirestoreTenant[] {
  const { search, status } = params;
  let out = tenants;
  if (status) out = out.filter((t) => t.status === status);
  if (search) {
    const q = search.toLowerCase();
    out = out.filter(
      (t) =>
        t.name.toLowerCase().includes(q) ||
        t.slug.toLowerCase().includes(q) ||
        t.ownerEmail.toLowerCase().includes(q),
    );
  }
  return out;
}

function sortTenants(
  tenants: FirestoreTenant[],
  sortBy: string,
  sortOrder: 'asc' | 'desc',
): FirestoreTenant[] {
  const dir = sortOrder === 'asc' ? 1 : -1;
  const out = [...tenants];
  out.sort((a, b) => {
    const av = (a as unknown as Record<string, unknown>)[sortBy];
    const bv = (b as unknown as Record<string, unknown>)[sortBy];
    if (av instanceof Date && bv instanceof Date)
      return (av.getTime() - bv.getTime()) * dir;
    if (typeof av === 'number' && typeof bv === 'number')
      return (av - bv) * dir;
    if (typeof av === 'string' && typeof bv === 'string')
      return av.localeCompare(bv) * dir;
    return 0;
  });
  return out;
}

export const tenantService = {
  async list(params: ListParams) {
    const {
      page = 1,
      limit = 20,
      search,
      status,
      planTier,
      sortBy = 'createdAt',
      sortOrder = 'desc',
    } = params;

    const skip = (page - 1) * limit;

    const all = await listAllTenants();
    let filtered = applyListFilters(all, { search, status });

    // planTier filter requires the active subscription's plan tier — still in
    // Postgres. Fetch the active subscription per tenant only when needed.
    if (planTier) {
      const ids = filtered.map((t) => t.id);
      if (ids.length === 0) {
        filtered = [];
      } else {
        const idSet = new Set(ids);
        const subsSnap = await platformSubscriptions().where('status', '==', 'ACTIVE').get();
        const planCache = new Map<string, any>();
        const matchSet = new Set<string>();
        for (const d of subsSnap.docs) {
          const s = d.data() as any;
          if (!idSet.has(s.tenantId)) continue;
          let plan = planCache.get(s.planId);
          if (plan === undefined) {
            const pd = await platformPlans().doc(s.planId).get();
            plan = pd.exists ? (pd.data() as any) : null;
            planCache.set(s.planId, plan);
          }
          if (plan?.tier === planTier) matchSet.add(s.tenantId);
        }
        filtered = filtered.filter((t) => matchSet.has(t.id));
      }
    }

    const sorted = sortTenants(filtered, sortBy, sortOrder);
    const total = sorted.length;
    const page_tenants = sorted.slice(skip, skip + limit);

    // Fetch per-tenant relations (subscriptions, _count.emailLookups) in one
    // round trip from Postgres.
    const tenantIds = page_tenants.map((t) => t.id);
    const subByTenant = new Map<string, any>();
    const lookupCountByTenant = new Map<string, number>();
    if (tenantIds.length) {
      const idSet = new Set(tenantIds);
      const [subsSnap, lookupSnap] = await Promise.all([
        platformSubscriptions().where('status', '==', 'ACTIVE').get(),
        emailLookupsCol().get(),
      ]);
      const planCache = new Map<string, any>();
      const subsForPage = subsSnap.docs
        .map((d) => d.data() as any)
        .filter((s) => idSet.has(s.tenantId))
        .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0));
      for (const s of subsForPage) {
        if (subByTenant.has(s.tenantId)) continue;
        let plan = planCache.get(s.planId);
        if (plan === undefined) {
          const pd = await platformPlans().doc(s.planId).get();
          plan = pd.exists ? (pd.data() as any) : null;
          planCache.set(s.planId, plan);
        }
        subByTenant.set(s.tenantId, { ...s, plan: plan ? { tier: plan.tier, name: plan.name } : null });
      }
      for (const d of lookupSnap.docs) {
        const tid = (d.data() as any).tenantId as string;
        if (idSet.has(tid)) lookupCountByTenant.set(tid, (lookupCountByTenant.get(tid) ?? 0) + 1);
      }
    }

    return {
      tenants: page_tenants.map((t) => ({
        id: t.id,
        slug: t.slug,
        name: t.name,
        status: t.status,
        ownerEmail: t.ownerEmail,
        phone: t.phone,
        address: t.address,
        city: t.city,
        country: t.country,
        logo: t.logo,
        maxUsers: t.maxUsers,
        maxProducts: t.maxProducts,
        schemaVersion: t.schemaVersion,
        trialEndsAt: t.trialEndsAt,
        suspendedAt: t.suspendedAt,
        createdAt: t.createdAt,
        updatedAt: t.updatedAt,
        lastActivityAt: t.lastActivityAt,
        currentPlan: subByTenant.get(t.id)?.plan ?? null,
        userCount: lookupCountByTenant.get(t.id) ?? 0,
      })),
      pagination: {
        page,
        limit,
        total,
        totalPages: Math.ceil(total / limit),
      },
    };
  },

  async getById(id: string) {
    const tenant = await getTenantById(id);
    if (!tenant) {
      throw new AppError(404, 'Tenant not found');
    }

    const [subsSnap, lookupSnap, impAgg, auditAgg] = await Promise.all([
      platformSubscriptions().where('tenantId', '==', id).get(),
      emailLookupsCol().where('tenantId', '==', id).get(),
      appDb().collection('impersonation_sessions').where('tenantId', '==', id).count().get(),
      appDb().collection('platform_audit_logs').where('tenantId', '==', id).count().get(),
    ]);

    const planCache = new Map<string, any>();
    const subscriptions = await Promise.all(
      subsSnap.docs
        .map((d) => ({ id: d.id, ...(d.data() as any) }))
        .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0))
        .map(async (s) => {
          let plan = planCache.get(s.planId);
          if (plan === undefined) {
            const pd = await platformPlans().doc(s.planId).get();
            plan = pd.exists ? { id: pd.id, ...(pd.data() as any) } : null;
            planCache.set(s.planId, plan);
          }
          const paySnap = await appDb().collection('billing_payments').where('subscriptionId', '==', s.id).get();
          const payments = paySnap.docs
            .map((p) => ({ id: p.id, ...(p.data() as any) }))
            .sort((a, b) => (b.paidAt?.toMillis?.() ?? 0) - (a.paidAt?.toMillis?.() ?? 0))
            .slice(0, 5);
          return { ...s, plan, payments };
        }),
    );
    const emailLookups = lookupSnap.docs
      .map((d) => ({ id: d.id, ...(d.data() as any) }))
      .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0));
    const lookupCount = lookupSnap.size;
    const impCount = impAgg.data().count;
    const auditCount = auditAgg.data().count;

    return {
      ...tenant,
      subscriptions,
      emailLookups,
      _count: {
        emailLookups: lookupCount,
        impersonationSessions: impCount,
        auditLogs: auditCount,
      },
      dbUrlMasked: '****',
    };
  },

  async create(input: CreateTenantInput, superAdminId?: string) {
    // Slug uniqueness — Firestore is now the source of truth.
    const existingSlug = await getTenantBySlug(input.slug.toLowerCase().trim());
    if (existingSlug) {
      throw new AppError(409, 'A tenant with this slug already exists');
    }

    const existingOwner = await getTenantByOwnerEmail(
      input.ownerEmail.toLowerCase(),
    );
    if (existingOwner) {
      throw new AppError(409, 'This email is already the owner of another tenant');
    }

    const now = new Date();
    const trialEndsAt = new Date(Date.now() + 14 * 24 * 60 * 60 * 1000);
    const slug = input.slug.toLowerCase().trim();
    const ownerEmail = input.ownerEmail.toLowerCase().trim();
    const ref = appDb().collection('tenants').doc();

    await ref.set(
      {
        id: ref.id,
        slug,
        name: input.name.trim(),
        status: 'TRIAL',
        ownerEmail,
        maxUsers: input.maxUsers ?? 5,
        maxProducts: input.maxProducts ?? 100,
        schemaVersion: 1,
        trialEndsAt: Timestamp.fromDate(trialEndsAt),
        metadata: input.metadata ?? null,
        createdAt: Timestamp.fromDate(now),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    // Owner email lookup (Firestore — auth resolution).
    await emailLookupsCol().add({
      email: ownerEmail,
      emailLower: ownerEmail,
      tenantId: ref.id,
      userId: 'pending',
      role: 'ADMIN',
      isActive: true,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    if (superAdminId) {
      await auditService.log('TENANT', 'CREATE', superAdminId, ref.id, undefined, {
        slug,
        name: input.name.trim(),
        ownerEmail,
      });
    }

    return {
      id: ref.id,
      slug,
      name: input.name.trim(),
      status: 'TRIAL',
      ownerEmail,
      maxUsers: input.maxUsers ?? 5,
      maxProducts: input.maxProducts ?? 100,
      schemaVersion: 1,
      trialEndsAt,
      metadata: input.metadata ?? null,
      createdAt: now,
    };
  },

  async update(id: string, input: UpdateTenantInput, superAdminId?: string) {
    const existing = await getTenantById(id);
    if (!existing) {
      throw new AppError(404, 'Tenant not found');
    }

    const previousValue: any = {};
    const newValue: any = {};

    const trackDiff = <T>(key: string, next: T | undefined, prev: T) => {
      if (next !== undefined && next !== prev) {
        previousValue[key] = prev;
        newValue[key] = next;
      }
    };

    trackDiff('name', input.name?.trim(), existing.name);
    trackDiff(
      'ownerEmail',
      input.ownerEmail?.toLowerCase().trim(),
      existing.ownerEmail,
    );
    trackDiff('phone', input.phone, existing.phone);
    trackDiff('address', input.address, existing.address);
    trackDiff('city', input.city, existing.city);
    trackDiff('country', input.country, existing.country);
    trackDiff('logo', input.logo, existing.logo);
    trackDiff('maxUsers', input.maxUsers, existing.maxUsers);
    trackDiff('maxProducts', input.maxProducts, existing.maxProducts);

    const patch: Record<string, unknown> = {
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (input.name !== undefined) patch.name = input.name.trim();
    if (input.ownerEmail !== undefined)
      patch.ownerEmail = input.ownerEmail.toLowerCase().trim();
    if (input.phone !== undefined) patch.phone = input.phone;
    if (input.address !== undefined) patch.address = input.address;
    if (input.city !== undefined) patch.city = input.city;
    if (input.country !== undefined) patch.country = input.country;
    if (input.logo !== undefined) patch.logo = input.logo;
    if (input.maxUsers !== undefined) patch.maxUsers = input.maxUsers;
    if (input.maxProducts !== undefined) patch.maxProducts = input.maxProducts;
    if (input.metadata !== undefined) patch.metadata = input.metadata;

    await tenantDoc(id).set(patch, { merge: true });

    const refreshed = await getTenantById(id);

    if (superAdminId && Object.keys(newValue).length > 0) {
      await auditService.log(
        'TENANT',
        'UPDATE',
        superAdminId,
        id,
        previousValue,
        newValue,
      );
    }

    return refreshed;
  },

  async suspend(id: string, reason: string, superAdminId?: string) {
    const tenant = await getTenantById(id);
    if (!tenant) throw new AppError(404, 'Tenant not found');
    if (tenant.status === 'SUSPENDED') {
      throw new AppError(400, 'Tenant is already suspended');
    }
    if (tenant.status === 'ARCHIVED') {
      throw new AppError(400, 'Cannot suspend an archived tenant');
    }

    const previousStatus = tenant.status;

    await tenantDoc(id).set(
      {
        status: 'SUSPENDED',
        suspendedAt: FieldValue.serverTimestamp(),
        suspendedReason: reason,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const refreshed = await getTenantById(id);

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'SUSPEND',
        superAdminId,
        id,
        { status: previousStatus },
        { status: 'SUSPENDED', reason },
      );
    }

    return refreshed;
  },

  async reactivate(id: string, superAdminId?: string) {
    const tenant = await getTenantById(id);
    if (!tenant) throw new AppError(404, 'Tenant not found');
    if (tenant.status !== 'SUSPENDED') {
      throw new AppError(400, 'Only suspended tenants can be reactivated');
    }

    await tenantDoc(id).set(
      {
        status: 'ACTIVE',
        suspendedAt: null,
        suspendedReason: null,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const refreshed = await getTenantById(id);

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'REACTIVATE',
        superAdminId,
        id,
        { status: 'SUSPENDED' },
        { status: 'ACTIVE' },
      );
    }

    return refreshed;
  },

  async activate(id: string, superAdminId?: string) {
    const tenant = await getTenantById(id);
    if (!tenant) throw new AppError(404, 'Tenant not found');
    if (tenant.status !== 'TRIAL') {
      throw new AppError(400, 'Only tenants in TRIAL status can be activated');
    }

    await tenantDoc(id).set(
      {
        status: 'ACTIVE',
        trialEndsAt: null,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const refreshed = await getTenantById(id);

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'ACTIVATE',
        superAdminId,
        id,
        { status: 'TRIAL' },
        { status: 'ACTIVE' },
      );
    }

    return refreshed;
  },

  async archive(id: string, superAdminId?: string) {
    const tenant = await getTenantById(id);
    if (!tenant) throw new AppError(404, 'Tenant not found');
    if (tenant.status === 'ARCHIVED') {
      throw new AppError(400, 'Tenant is already archived');
    }

    const previousStatus = tenant.status;

    await tenantDoc(id).set(
      {
        status: 'ARCHIVED',
        archivedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const refreshed = await getTenantById(id);

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'ARCHIVE',
        superAdminId,
        id,
        { status: previousStatus },
        { status: 'ARCHIVED' },
      );
    }

    return refreshed;
  },

  async getUsers(tenantId: string) {
    const tenant = await getTenantById(tenantId);
    if (!tenant) throw new AppError(404, 'Tenant not found');

    const snap = await emailLookupsCol().where('tenantId', '==', tenantId).get();
    return snap.docs
      .map((d) => ({ id: d.id, ...(d.data() as any) }))
      .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0));
  },

  async resetUserPassword(
    tenantId: string,
    userId: string,
    newPassword: string,
    superAdminId?: string,
  ) {
    const tenant = await getTenantById(tenantId);
    if (!tenant) throw new AppError(404, 'Tenant not found');

    const lookupSnap = await emailLookupsCol().where('tenantId', '==', tenantId).get();
    const emailLookup = lookupSnap.docs.map((d) => d.data() as any).find((l) => l.userId === userId);
    if (!emailLookup) {
      throw new AppError(404, 'User not found in tenant');
    }

    const userDoc = await tenantDoc(tenantId).collection('users').doc(userId).get();
    if (!userDoc.exists) {
      throw new AppError(404, 'User not found in tenant database');
    }

    // Reset password in Firebase Auth (uid == userId) + flag must-change.
    await adminAuth().updateUser(userId, { password: newPassword });
    await tenantDoc(tenantId).collection('users').doc(userId).set(
      { mustChangePassword: true, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    if (superAdminId) {
      await auditService.log(
        'TENANT',
        'UPDATE',
        superAdminId,
        tenantId,
        undefined,
        { action: 'reset_user_password', userEmail: emailLookup.email },
      );
    }

    return { success: true, email: emailLookup.email };
  },

  async getUsage(tenantId: string) {
    const tenant = await getTenantById(tenantId);
    if (!tenant) throw new AppError(404, 'Tenant not found');

    const sub = await activeSubWithPlan(tenantId);
    const plan = sub?.plan ?? null;

    // Usage aggregated from the tenant's Firestore subtree.
    // NEEDS-STAGING-VERIFY: sales revenue uses sales.totalCents (isVoided==false);
    // sms-sent-this-month is summed from sms_usage_daily.messagesSent.
    const root = tenantDoc(tenantId);
    const now = new Date();
    const firstOfMonthTs = Timestamp.fromDate(new Date(now.getFullYear(), now.getMonth(), 1));

    let tenantDbAvailable = true;
    let totalUsers = 0;
    let totalProducts = 0;
    let totalSales = 0;
    let totalRevenue = 0;
    let totalOrders = 0;
    let walletBalance = 0;
    let walletTotalMessages = 0;
    let smsSentThisMonth = 0;

    try {
      const [usersAgg, productsAgg, salesAgg, ordersAgg, walletDoc, usageSnap] = await Promise.all([
        root.collection('users').where('isActive', '==', true).count().get(),
        root.collection('products').count().get(),
        root
          .collection('sales')
          .where('isVoided', '==', false)
          .aggregate({ c: AggregateField.count(), rev: AggregateField.sum('totalCents') })
          .get(),
        root.collection('delivery_orders').count().get(),
        root.collection('sms_wallet').doc('wallet').get(),
        root.collection('sms_usage_daily').where('date', '>=', firstOfMonthTs).get(),
      ]);
      totalUsers = usersAgg.data().count;
      totalProducts = productsAgg.data().count;
      totalSales = salesAgg.data().c;
      totalRevenue = fromCents(salesAgg.data().rev ?? 0);
      totalOrders = ordersAgg.data().count;
      if (walletDoc.exists) {
        const w = walletDoc.data() as any;
        walletBalance = fromCents(w.balanceCents ?? 0);
        walletTotalMessages = w.totalMessages ?? 0;
      }
      smsSentThisMonth = usageSnap.docs.reduce((s, d) => s + ((d.data() as any).messagesSent ?? 0), 0);
    } catch {
      tenantDbAvailable = false;
    }

    const maxSmsPerMonth = plan?.maxSmsPerMonth ?? 0;

    return {
      tenantId: tenant.id,
      name: tenant.name,
      status: tenant.status,
      tenantDbAvailable,
      users: {
        current: totalUsers,
        limit: tenant.maxUsers,
        percentage:
          tenant.maxUsers > 0 ? Math.round((totalUsers / tenant.maxUsers) * 100) : 0,
      },
      products: {
        current: totalProducts,
        limit: tenant.maxProducts,
        percentage:
          tenant.maxProducts > 0
            ? Math.round((totalProducts / tenant.maxProducts) * 100)
            : 0,
      },
      sales: { count: totalSales, revenue: totalRevenue },
      orders: { count: totalOrders },
      sms: {
        sentThisMonth: smsSentThisMonth,
        limit: maxSmsPerMonth,
        percentage:
          maxSmsPerMonth > 0 ? Math.round((smsSentThisMonth / maxSmsPerMonth) * 100) : 0,
        walletBalance,
        totalMessages: walletTotalMessages,
      },
      currentPlan: plan,
      trialEndsAt: tenant.trialEndsAt,
      createdAt: tenant.createdAt,
    };
  },

  async getAllUsage(params: { page?: number; limit?: number; status?: string }) {
    const { page = 1, limit = 20, status } = params;
    const skip = (page - 1) * limit;

    const all = await listAllTenants();
    const filtered = status ? all.filter((t) => t.status === status) : all;
    const sorted = sortTenants(filtered, 'createdAt', 'desc');
    const page_tenants = sorted.slice(skip, skip + limit);

    // Active subscriptions for the page (Firestore).
    const ids = page_tenants.map((t) => t.id);
    const subByTenant = new Map<string, any>();
    if (ids.length) {
      const idSet = new Set(ids);
      const subsSnap = await platformSubscriptions().where('status', '==', 'ACTIVE').get();
      const planCache = new Map<string, any>();
      const subsForPage = subsSnap.docs
        .map((d) => d.data() as any)
        .filter((s) => idSet.has(s.tenantId))
        .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0));
      for (const s of subsForPage) {
        if (subByTenant.has(s.tenantId)) continue;
        let plan = planCache.get(s.planId);
        if (plan === undefined) {
          const pd = await platformPlans().doc(s.planId).get();
          plan = pd.exists ? (pd.data() as any) : null;
          planCache.set(s.planId, plan);
        }
        subByTenant.set(s.tenantId, { ...s, plan });
      }
    }

    const firstOfMonthTs = Timestamp.fromDate(
      new Date(new Date().getFullYear(), new Date().getMonth(), 1),
    );

    const usageResults = await Promise.allSettled(
      page_tenants.map(async (tenant) => {
        const plan = subByTenant.get(tenant.id)?.plan ?? null;
        const root = tenantDoc(tenant.id);
        try {
          const [usersAgg, productsAgg, usageSnap] = await Promise.all([
            root.collection('users').where('isActive', '==', true).count().get(),
            root.collection('products').count().get(),
            root.collection('sms_usage_daily').where('date', '>=', firstOfMonthTs).get(),
          ]);
          const users = usersAgg.data().count;
          const products = productsAgg.data().count;
          const smsSent = usageSnap.docs.reduce((s, d) => s + ((d.data() as any).messagesSent ?? 0), 0);
          const maxSms = plan?.maxSmsPerMonth ?? 0;

          return {
            tenantId: tenant.id,
            name: tenant.name,
            slug: tenant.slug,
            status: tenant.status,
            plan: plan?.name ?? null,
            users: {
              current: users,
              limit: tenant.maxUsers,
              percentage: tenant.maxUsers > 0 ? Math.round((users / tenant.maxUsers) * 100) : 0,
            },
            products: {
              current: products,
              limit: tenant.maxProducts,
              percentage: tenant.maxProducts > 0 ? Math.round((products / tenant.maxProducts) * 100) : 0,
            },
            sms: {
              current: smsSent,
              limit: maxSms,
              percentage: maxSms > 0 ? Math.round((smsSent / maxSms) * 100) : 0,
            },
          };
        } catch {
          return {
            tenantId: tenant.id,
            name: tenant.name,
            slug: tenant.slug,
            status: tenant.status,
            plan: plan?.name ?? null,
            users: null,
            products: null,
            sms: null,
          };
        }
      }),
    );

    const tenants = usageResults.map((r) =>
      r.status === 'fulfilled' ? r.value : { tenantDbAvailable: false },
    );

    return {
      tenants,
      pagination: {
        page,
        limit,
        total: filtered.length,
        totalPages: Math.ceil(filtered.length / limit),
      },
    };
  },
};
