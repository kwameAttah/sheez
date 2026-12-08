import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { fromCents } from '../../lib/money.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';

interface ListParams {
  page?: number;
  limit?: number;
  tenantId?: string;
  planId?: string;
  status?: string;
  sortBy?: string;
  sortOrder?: 'asc' | 'desc';
}

interface CreateSubscriptionInput {
  tenantId: string;
  planId: string;
  billingCycle?: string;
  currentPeriodStart?: string;
  currentPeriodEnd: string;
  paystackSubscriptionCode?: string;
  paystackCustomerCode?: string;
}

interface UpdateSubscriptionInput {
  planId?: string;
  billingCycle?: string;
  status?: string;
  currentPeriodEnd?: string;
  paystackSubscriptionCode?: string;
  paystackCustomerCode?: string;
}

function subscriptions() {
  return appDb().collection('platform_subscriptions');
}
function plans() {
  return appDb().collection('platform_plans');
}
function tenants() {
  return appDb().collection('tenants');
}
function billingPayments() {
  return appDb().collection('billing_payments');
}

const tsDate = (v: any): Date | null => (v?.toDate ? v.toDate() : null);

function tenantSnap(id: string, d: any | undefined) {
  return d ? { id, name: d.name, slug: d.slug, ownerEmail: d.ownerEmail } : null;
}
function planSnap(id: string, d: any | undefined) {
  return d
    ? {
        id,
        tier: d.tier,
        name: d.name,
        monthlyPrice: fromCents(d.monthlyPriceCents ?? 0),
        annualPrice: fromCents(d.annualPriceCents ?? 0),
      }
    : null;
}

function subToDto(
  id: string,
  d: any,
  tenant: any,
  plan: any,
  paymentsCount = 0,
) {
  return {
    id,
    tenantId: d.tenantId,
    planId: d.planId,
    billingCycle: d.billingCycle,
    status: d.status,
    currentPeriodStart: tsDate(d.currentPeriodStart),
    currentPeriodEnd: tsDate(d.currentPeriodEnd),
    paystackSubscriptionCode: d.paystackSubscriptionCode ?? null,
    paystackCustomerCode: d.paystackCustomerCode ?? null,
    cancelledAt: tsDate(d.cancelledAt),
    cancelReason: d.cancelReason ?? null,
    createdAt: tsDate(d.createdAt),
    updatedAt: tsDate(d.updatedAt),
    tenant,
    plan,
    _count: { payments: paymentsCount },
  };
}

async function singleEnriched(id: string, d: any) {
  const [tDoc, pDoc] = await Promise.all([
    tenants().doc(d.tenantId).get(),
    plans().doc(d.planId).get(),
  ]);
  return subToDto(
    id,
    d,
    tenantSnap(d.tenantId, tDoc.exists ? tDoc.data() : undefined),
    planSnap(d.planId, pDoc.exists ? pDoc.data() : undefined),
  );
}

export const subscriptionService = {
  async list(params: ListParams) {
    const { page = 1, limit = 20, tenantId, planId, status, sortBy = 'createdAt', sortOrder = 'desc' } = params;

    const snap = await subscriptions().get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as any }));
    if (tenantId) rows = rows.filter((r) => r.data.tenantId === tenantId);
    if (planId) rows = rows.filter((r) => r.data.planId === planId);
    if (status) rows = rows.filter((r) => r.data.status === status);

    rows.sort((a, b) => {
      const av = a.data[sortBy]?.toMillis?.() ?? 0;
      const bv = b.data[sortBy]?.toMillis?.() ?? 0;
      return sortOrder === 'asc' ? av - bv : bv - av;
    });

    const total = rows.length;
    const pageRows = rows.slice((page - 1) * limit, (page - 1) * limit + limit);

    // Enrich tenant + plan + payment counts.
    const [tenantDocs, planDocs, paymentsSnap] = await Promise.all([
      Promise.all([...new Set(pageRows.map((r) => r.data.tenantId))].map((id) => tenants().doc(id).get())),
      Promise.all([...new Set(pageRows.map((r) => r.data.planId))].map((id) => plans().doc(id).get())),
      billingPayments().get(),
    ]);
    const tenantMap = new Map(tenantDocs.filter((d) => d.exists).map((d) => [d.id, d.data() as any]));
    const planMap = new Map(planDocs.filter((d) => d.exists).map((d) => [d.id, d.data() as any]));
    const paymentCounts = new Map<string, number>();
    for (const d of paymentsSnap.docs) {
      const sid = (d.data() as any).subscriptionId as string;
      paymentCounts.set(sid, (paymentCounts.get(sid) ?? 0) + 1);
    }

    return {
      subscriptions: pageRows.map((r) =>
        subToDto(
          r.id,
          r.data,
          tenantSnap(r.data.tenantId, tenantMap.get(r.data.tenantId)),
          planSnap(r.data.planId, planMap.get(r.data.planId)),
          paymentCounts.get(r.id) ?? 0,
        ),
      ),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async create(input: CreateSubscriptionInput, superAdminId?: string) {
    const tDoc = await tenants().doc(input.tenantId).get();
    if (!tDoc.exists) throw new AppError(404, 'Tenant not found');
    const tenant = tDoc.data() as any;

    const pDoc = await plans().doc(input.planId).get();
    if (!pDoc.exists) throw new AppError(404, 'Plan not found');
    const plan = pDoc.data() as any;
    if (!plan.isActive) throw new AppError(400, 'Cannot subscribe to an inactive plan');

    const existing = await subscriptions().where('tenantId', '==', input.tenantId).get();
    if (existing.docs.some((d) => (d.data() as any).status === 'ACTIVE')) {
      throw new AppError(400, 'Tenant already has an active subscription. Cancel it first or update it.');
    }

    const now = FieldValue.serverTimestamp();
    const ref = subscriptions().doc();
    await ref.set({
      tenantId: input.tenantId,
      planId: input.planId,
      billingCycle: input.billingCycle ?? 'MONTHLY',
      status: 'ACTIVE',
      currentPeriodStart: Timestamp.fromDate(
        input.currentPeriodStart ? new Date(input.currentPeriodStart) : new Date(),
      ),
      currentPeriodEnd: Timestamp.fromDate(new Date(input.currentPeriodEnd)),
      paystackSubscriptionCode: input.paystackSubscriptionCode ?? null,
      paystackCustomerCode: input.paystackCustomerCode ?? null,
      cancelledAt: null,
      cancelReason: null,
      createdAt: now,
      updatedAt: now,
    });

    // Update tenant limits + activate (Firestore tenant doc).
    await tenants().doc(input.tenantId).set(
      {
        maxUsers: plan.maxUsers,
        maxProducts: plan.maxProducts,
        status:
          tenant.status === 'TRIAL' || tenant.status === 'PENDING_SETUP' ? 'ACTIVE' : tenant.status,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const dto = await singleEnriched(ref.id, (await ref.get()).data());
    if (superAdminId) {
      await auditService.log('SUBSCRIPTION', 'CREATE', superAdminId, input.tenantId, undefined, {
        subscriptionId: ref.id,
        planTier: plan.tier,
        billingCycle: dto.billingCycle,
      });
    }
    return dto;
  },

  async update(id: string, input: UpdateSubscriptionInput, superAdminId?: string) {
    const ref = subscriptions().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Subscription not found');
    const existing = doc.data() as any;

    if (input.planId && input.planId !== existing.planId) {
      const pDoc = await plans().doc(input.planId).get();
      if (!pDoc.exists) throw new AppError(404, 'Plan not found');
      if (!(pDoc.data() as any).isActive) throw new AppError(400, 'Cannot change to an inactive plan');
    }

    const previousValue: any = {};
    const newValue: any = {};
    if (input.planId && input.planId !== existing.planId) {
      previousValue.planId = existing.planId;
      newValue.planId = input.planId;
    }
    if (input.status && input.status !== existing.status) {
      previousValue.status = existing.status;
      newValue.status = input.status;
    }
    if (input.billingCycle && input.billingCycle !== existing.billingCycle) {
      previousValue.billingCycle = existing.billingCycle;
      newValue.billingCycle = input.billingCycle;
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.planId !== undefined) patch.planId = input.planId;
    if (input.billingCycle !== undefined) patch.billingCycle = input.billingCycle;
    if (input.status !== undefined) patch.status = input.status;
    if (input.currentPeriodEnd !== undefined) {
      patch.currentPeriodEnd = Timestamp.fromDate(new Date(input.currentPeriodEnd));
    }
    if (input.paystackSubscriptionCode !== undefined) {
      patch.paystackSubscriptionCode = input.paystackSubscriptionCode;
    }
    if (input.paystackCustomerCode !== undefined) patch.paystackCustomerCode = input.paystackCustomerCode;
    await ref.set(patch, { merge: true });

    // Plan changed → update tenant limits.
    if (input.planId && input.planId !== existing.planId) {
      const np = await plans().doc(input.planId).get();
      if (np.exists) {
        const plan = np.data() as any;
        await tenants().doc(existing.tenantId).set(
          { maxUsers: plan.maxUsers, maxProducts: plan.maxProducts, updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
      }
    }

    const dto = await singleEnriched(id, (await ref.get()).data());
    if (superAdminId && Object.keys(newValue).length > 0) {
      await auditService.log('SUBSCRIPTION', 'UPDATE', superAdminId, existing.tenantId, previousValue, newValue);
    }
    return dto;
  },

  async cancel(id: string, reason?: string, superAdminId?: string) {
    const ref = subscriptions().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Subscription not found');
    const existing = doc.data() as any;
    if (existing.status === 'CANCELLED') throw new AppError(400, 'Subscription is already cancelled');

    await ref.set(
      {
        status: 'CANCELLED',
        cancelledAt: FieldValue.serverTimestamp(),
        cancelReason: reason ?? null,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    const dto = await singleEnriched(id, (await ref.get()).data());
    if (superAdminId) {
      await auditService.log(
        'SUBSCRIPTION',
        'CANCEL',
        superAdminId,
        existing.tenantId,
        { status: existing.status },
        { status: 'CANCELLED', reason },
      );
    }
    return dto;
  },
};
