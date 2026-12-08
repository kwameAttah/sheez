import { Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { fromCents } from '../../lib/money.js';
import { isPlatformTenantData } from '../../lib/platform-tenant.js';

// Read-only platform analytics. Firestore has no groupBy/aggregate-by-field, so
// we fetch the (small) platform collections and aggregate in memory. Plan/billing
// money is stored in cents — convert at the boundary with fromCents().
function col(name: string) {
  return appDb().collection(name);
}
const toDate = (v: any): Date =>
  v instanceof Timestamp ? v.toDate() : v?.toDate ? v.toDate() : new Date(v ?? 0);

export const analyticsService = {
  async getDashboard() {
    const [tenantsSnap, lookupsSnap, subsSnap, plansSnap] = await Promise.all([
      col('tenants').get(),
      col('tenant_email_lookups').where('isActive', '==', true).get(),
      col('platform_subscriptions').where('status', '==', 'ACTIVE').get(),
      col('platform_plans').get(),
    ]);

    // Customers only — the platform's own tenant is not one of them, and
    // neither are the console operators homed on it.
    const storeDocs = tenantsSnap.docs.filter((d) => !isPlatformTenantData(d.data()));
    const platformIds = new Set(
      tenantsSnap.docs.filter((d) => isPlatformTenantData(d.data())).map((d) => d.id),
    );
    const storeUsers = lookupsSnap.docs.filter(
      (d) => !platformIds.has((d.data() as any).tenantId),
    );

    const tenantStatusMap: Record<string, number> = {};
    for (const d of storeDocs) {
      const s = ((d.data() as any).status as string) ?? 'UNKNOWN';
      tenantStatusMap[s] = (tenantStatusMap[s] ?? 0) + 1;
    }

    const planMap = new Map(plansSnap.docs.map((d) => [d.id, d.data() as any]));
    let mrr = 0;
    const planCounts = new Map<string, number>();
    for (const d of subsSnap.docs) {
      const sub = d.data() as any;
      const plan = planMap.get(sub.planId);
      if (plan) {
        const monthly = fromCents(plan.monthlyPriceCents ?? 0);
        const annual = fromCents(plan.annualPriceCents ?? 0);
        mrr += sub.billingCycle === 'MONTHLY' ? monthly : annual / 12;
      }
      planCounts.set(sub.planId, (planCounts.get(sub.planId) ?? 0) + 1);
    }

    const planBreakdown = [...planCounts.entries()].map(([planId, count]) => ({
      planId,
      planName: planMap.get(planId)?.name ?? 'Unknown',
      planTier: planMap.get(planId)?.tier ?? 'Unknown',
      count,
    }));

    const recentTenants = storeDocs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .sort((a, b) => toDate(b.data.createdAt).getTime() - toDate(a.data.createdAt).getTime())
      .slice(0, 5)
      .map((t) => ({
        id: t.id,
        name: t.data.name,
        slug: t.data.slug,
        status: t.data.status,
        ownerEmail: t.data.ownerEmail,
        createdAt: toDate(t.data.createdAt),
      }));

    return {
      tenants: { total: storeDocs.length, byStatus: tenantStatusMap },
      users: { total: storeUsers.length },
      revenue: {
        mrr: Math.round(mrr * 100) / 100,
        activeSubscriptions: subsSnap.size,
        planBreakdown,
      },
      recentTenants,
    };
  },

  async getRevenueData(startDate: Date, endDate: Date) {
    const [paymentsSnap, subsSnap, plansSnap, tenantsSnap] = await Promise.all([
      col('billing_payments').get(),
      col('platform_subscriptions').get(),
      col('platform_plans').get(),
      col('tenants').get(),
    ]);
    const subMap = new Map(subsSnap.docs.map((d) => [d.id, d.data() as any]));
    const planMap = new Map(plansSnap.docs.map((d) => [d.id, d.data() as any]));
    const tenantMap = new Map(tenantsSnap.docs.map((d) => [d.id, d.data() as any]));

    const rows = paymentsSnap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .filter((r) => {
        const t = toDate(r.data.paidAt).getTime();
        return t >= startDate.getTime() && t <= endDate.getTime();
      })
      .sort((a, b) => toDate(a.data.paidAt).getTime() - toDate(b.data.paidAt).getTime());

    const monthlyRevenue: Record<string, { month: string; total: number; count: number }> = {};
    for (const r of rows) {
      const d = toDate(r.data.paidAt);
      const monthKey = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
      if (!monthlyRevenue[monthKey]) monthlyRevenue[monthKey] = { month: monthKey, total: 0, count: 0 };
      monthlyRevenue[monthKey].total += fromCents(r.data.amountCents ?? 0);
      monthlyRevenue[monthKey].count += 1;
    }
    const monthlyData = Object.values(monthlyRevenue).sort((a, b) => a.month.localeCompare(b.month));

    return {
      payments: rows.map((r) => {
        const sub = subMap.get(r.data.subscriptionId);
        const plan = sub ? planMap.get(sub.planId) : null;
        const tenant = sub ? tenantMap.get(sub.tenantId) : null;
        return {
          id: r.id,
          amount: fromCents(r.data.amountCents ?? 0),
          currency: r.data.currency,
          paidAt: toDate(r.data.paidAt),
          planName: plan?.name ?? 'Unknown',
          tenantName: tenant?.name ?? 'Unknown',
        };
      }),
      monthlyData,
      totalRevenue: Math.round(rows.reduce((s, r) => s + fromCents(r.data.amountCents ?? 0), 0) * 100) / 100,
      totalPayments: rows.length,
    };
  },

  async getTenantGrowth(months = 12) {
    const startDate = new Date();
    startDate.setMonth(startDate.getMonth() - months);
    startDate.setDate(1);
    startDate.setHours(0, 0, 0, 0);

    const snap = await col('tenants').get();
    const all = snap.docs
      .filter((d) => !isPlatformTenantData(d.data()))
      .map((d) => ({ createdAt: toDate((d.data() as any).createdAt) }));
    const inPeriod = all
      .filter((t) => t.createdAt.getTime() >= startDate.getTime())
      .sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime());
    const priorCount = all.filter((t) => t.createdAt.getTime() < startDate.getTime()).length;

    const monthlyGrowth: Record<string, { month: string; newTenants: number; cumulative: number }> = {};
    for (const t of inPeriod) {
      const monthKey = `${t.createdAt.getFullYear()}-${String(t.createdAt.getMonth() + 1).padStart(2, '0')}`;
      if (!monthlyGrowth[monthKey]) monthlyGrowth[monthKey] = { month: monthKey, newTenants: 0, cumulative: 0 };
      monthlyGrowth[monthKey].newTenants += 1;
    }

    const sortedMonths = Object.values(monthlyGrowth).sort((a, b) => a.month.localeCompare(b.month));
    let cumulative = priorCount;
    for (const e of sortedMonths) {
      cumulative += e.newTenants;
      e.cumulative = cumulative;
    }

    return { monthlyGrowth: sortedMonths, totalTenants: cumulative, newTenantsInPeriod: inPeriod.length };
  },
};
