import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { toCents, fromCents } from '../../lib/money.js';
import { AppError } from '../../middleware/errorHandler.js';

interface CreatePlanInput {
  tier: string;
  name: string;
  description?: string;
  billingModel?: string;
  monthlyPrice?: number;
  annualPrice?: number;
  trialDays?: number;
  trialCredits?: number;
  maxUsers?: number;
  maxProducts?: number;
  maxSmsPerMonth?: number;
  features?: any;
  isActive?: boolean;
  sortOrder?: number;
}

interface UpdatePlanInput {
  name?: string;
  description?: string;
  billingModel?: string;
  monthlyPrice?: number;
  annualPrice?: number;
  trialDays?: number;
  trialCredits?: number;
  maxUsers?: number;
  maxProducts?: number;
  maxSmsPerMonth?: number;
  features?: any;
  isActive?: boolean;
  sortOrder?: number;
}

function plans() {
  return appDb().collection('platform_plans');
}
function subscriptions() {
  return appDb().collection('platform_subscriptions');
}
function tenants() {
  return appDb().collection('tenants');
}

function planToDto(id: string, d: any, subscriptionCount: number) {
  return {
    id,
    tier: d.tier,
    name: d.name,
    description: d.description ?? null,
    billingModel: d.billingModel,
    monthlyPrice: fromCents(d.monthlyPriceCents ?? 0),
    annualPrice: fromCents(d.annualPriceCents ?? 0),
    trialDays: d.trialDays,
    trialCredits: d.trialCredits,
    maxUsers: d.maxUsers,
    maxProducts: d.maxProducts,
    maxSmsPerMonth: d.maxSmsPerMonth,
    features: d.features ?? null,
    isActive: d.isActive,
    sortOrder: d.sortOrder,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
    _count: { subscriptions: subscriptionCount },
  };
}

async function subscriptionCountByPlan(): Promise<Map<string, number>> {
  const snap = await subscriptions().get();
  const counts = new Map<string, number>();
  for (const d of snap.docs) {
    const pid = (d.data() as any).planId as string;
    counts.set(pid, (counts.get(pid) ?? 0) + 1);
  }
  return counts;
}

export const planService = {
  async list() {
    const [snap, counts] = await Promise.all([plans().get(), subscriptionCountByPlan()]);
    return snap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .sort((a, b) => (a.data.sortOrder ?? 0) - (b.data.sortOrder ?? 0))
      .map((p) => planToDto(p.id, p.data, counts.get(p.id) ?? 0));
  },

  async getById(id: string) {
    const doc = await plans().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Plan not found');

    // Active subscriptions for this plan, enriched with tenant snapshots.
    const subSnap = await subscriptions().where('planId', '==', id).get();
    const subs = subSnap.docs.map((d) => ({ id: d.id, data: d.data() as any }));
    const activeSubs = subs
      .filter((s) => s.data.status === 'ACTIVE')
      .sort((a, b) => (b.data.createdAt?.toMillis?.() ?? 0) - (a.data.createdAt?.toMillis?.() ?? 0))
      .slice(0, 10);

    const tenantIds = [...new Set(activeSubs.map((s) => s.data.tenantId).filter(Boolean))];
    const tenantDocs = await Promise.all(tenantIds.map((tid) => tenants().doc(tid).get()));
    const tenantMap = new Map(
      tenantDocs.filter((t) => t.exists).map((t) => [t.id, t.data() as any]),
    );

    return {
      ...planToDto(id, doc.data(), subs.length),
      subscriptions: activeSubs.map((s) => ({
        id: s.id,
        status: s.data.status,
        createdAt: s.data.createdAt?.toDate?.() ?? null,
        tenant: tenantMap.get(s.data.tenantId)
          ? {
              id: s.data.tenantId,
              name: tenantMap.get(s.data.tenantId).name,
              slug: tenantMap.get(s.data.tenantId).slug,
            }
          : null,
      })),
    };
  },

  async create(input: CreatePlanInput) {
    const dup = await plans().where('tier', '==', input.tier).limit(1).get();
    if (!dup.empty) throw new AppError(409, 'A plan with this tier already exists');

    const now = FieldValue.serverTimestamp();
    const ref = plans().doc();
    await ref.set({
      tier: input.tier,
      name: input.name.trim(),
      description: input.description?.trim() ?? null,
      billingModel: input.billingModel ?? 'SUBSCRIPTION',
      monthlyPriceCents: toCents(input.monthlyPrice ?? 0),
      annualPriceCents: toCents(input.annualPrice ?? 0),
      trialDays: input.trialDays ?? 14,
      trialCredits: input.trialCredits ?? 0,
      maxUsers: input.maxUsers ?? 5,
      maxProducts: input.maxProducts ?? 100,
      maxSmsPerMonth: input.maxSmsPerMonth ?? 0,
      features: input.features ?? null,
      isActive: input.isActive ?? true,
      sortOrder: input.sortOrder ?? 0,
      createdAt: now,
      updatedAt: now,
    });
    return planToDto(ref.id, (await ref.get()).data(), 0);
  },

  async update(id: string, input: UpdatePlanInput) {
    const ref = plans().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Plan not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name.trim();
    if (input.description !== undefined) patch.description = input.description?.trim() ?? null;
    if (input.billingModel !== undefined) patch.billingModel = input.billingModel;
    if (input.monthlyPrice !== undefined) patch.monthlyPriceCents = toCents(input.monthlyPrice);
    if (input.annualPrice !== undefined) patch.annualPriceCents = toCents(input.annualPrice);
    if (input.trialDays !== undefined) patch.trialDays = input.trialDays;
    if (input.trialCredits !== undefined) patch.trialCredits = input.trialCredits;
    if (input.maxUsers !== undefined) patch.maxUsers = input.maxUsers;
    if (input.maxProducts !== undefined) patch.maxProducts = input.maxProducts;
    if (input.maxSmsPerMonth !== undefined) patch.maxSmsPerMonth = input.maxSmsPerMonth;
    if (input.features !== undefined) patch.features = input.features ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    await ref.set(patch, { merge: true });

    const counts = await subscriptionCountByPlan();
    return planToDto(id, (await ref.get()).data(), counts.get(id) ?? 0);
  },

  async delete(id: string) {
    const ref = plans().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Plan not found');

    const subSnap = await subscriptions().where('planId', '==', id).limit(1).get();
    if (!subSnap.empty) {
      throw new AppError(400, 'Cannot delete a plan with active subscriptions. Deactivate it instead.');
    }

    await ref.delete();
    return { message: 'Plan deleted successfully' };
  },
};
