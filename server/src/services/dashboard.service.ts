import { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { branchService } from './branch.service.js';
import { settingsService } from './settings.service.js';
import type { RawDashboardStats } from '../lib/dashboard-visibility.js';

/**
 * Dashboard reads run as full-scan aggregations today. Phase 3 introduces
 * Firestore triggers that maintain `/tenants/{t}/aggregates/today` and
 * `/tenants/{t}/aggregates/by_day/{YYYYMMDD}` so these handlers can read
 * pre-computed counters instead of fanning out reads. Until those triggers
 * are in place we walk the relevant queries directly — acceptable for the
 * current per-tenant data volume but worth replacing before rollout.
 */

function sales() {
  return getTenantRoot().collection('sales');
}

/**
 * Base sales query scoped to the active branch when multi-branch is enabled
 * (tenant-wide otherwise — exactly as before, and never excludes un-backfilled
 * docs). All dashboard sales aggregations build on this.
 */
async function scopedSales(): Promise<FirebaseFirestore.Query> {
  const branchId = await branchService.resolveReportBranch();
  const base: FirebaseFirestore.Query = sales();
  return branchId ? base.where('branchId', '==', branchId) : base;
}
function products() {
  return getTenantRoot().collection('products');
}
function sessions() {
  return getTenantRoot().collection('sessions');
}
function users() {
  return getTenantRoot().collection('users');
}
function aggregates() {
  return getTenantRoot().collection('aggregates');
}
function lowStockItems() {
  return aggregates().doc('low_stock_items').collection('items');
}

interface SaleDoc {
  receiptNumber?: string;
  totalCents: number;
  paymentMethod: string;
  orderType?: string;
  userId?: string;
  userName?: string | null;
  isVoided: boolean;
  createdAt: Timestamp;
}

interface SaleItemDoc {
  productId: string;
  productName: string;
  quantity: number;
  totalCents: number;
}

function startOfDay() {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  return d;
}
function startOfWeek() {
  const d = startOfDay();
  d.setDate(d.getDate() - d.getDay());
  return d;
}
function startOfMonth() {
  const d = startOfDay();
  return new Date(d.getFullYear(), d.getMonth(), 1);
}

async function sumActiveSalesSince(since: Date) {
  const snap = await (await scopedSales())
    .where('isVoided', '==', false)
    .where('createdAt', '>=', Timestamp.fromDate(since))
    .get();
  let totalCents = 0;
  for (const d of snap.docs) totalCents += (d.data() as SaleDoc).totalCents;
  return { totalCents, count: snap.size };
}

/**
 * Local `YYYY-MM-DD` for [d]. Deliberately NOT `toISOString().split('T')[0]`:
 * the window boundaries above (`startOfDay`/`startOfWeek`) are local midnight,
 * so a UTC day key would file the first/last hours of a day under the wrong
 * bucket on any server that isn't on UTC — and the day rows would no longer add
 * up to the total they sit under.
 */
function localDayKey(d: Date) {
  const mm = `${d.getMonth() + 1}`.padStart(2, '0');
  const dd = `${d.getDate()}`.padStart(2, '0');
  return `${d.getFullYear()}-${mm}-${dd}`;
}

type Tally = Map<string, { totalCents: number; count: number }>;

function tally(map: Tally, key: string, cents: number) {
  const acc = map.get(key) ?? { totalCents: 0, count: 0 };
  acc.totalCents += cents;
  acc.count++;
  map.set(key, acc);
}

/** Tally → wire slices, biggest first. */
function toSlices(map: Tally) {
  return Array.from(map.entries())
    .map(([key, v]) => ({ key, total: fromCents(v.totalCents), count: v.count }))
    .sort((a, b) => b.total - a.total);
}

function averageOf(totalCents: number, count: number) {
  return count > 0 ? fromCents(Math.round(totalCents / count)) : 0;
}

export const dashboardService = {
  async getStats(): Promise<RawDashboardStats> {
    const today = startOfDay();
    const week = startOfWeek();
    const month = startOfMonth();

    // Today's totals are computed live (like week/month) instead of reading the
    // `aggregates/today` rollup. That counter is incremented on sale creation
    // but never decremented on void, so it drifts — a voided sale leaves a
    // phantom "today's sales" while every other (live) view shows 0. The live
    // query filters isVoided == false, keeping all dashboard windows consistent
    // and self-correcting.
    // Branch-aware: scope the open session to the active branch, and compute the
    // low-stock count live from per-branch stock when stockMode is PER_BRANCH
    // (the SHARED markers are based on products.quantity and don't apply).
    const branchId = await branchService.resolveReportBranch();
    const stockMode = (await branchService.getConfig()).stockMode;
    // Master switch off ⇒ no low-stock alerts anywhere.
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();
    let sessionQ: FirebaseFirestore.Query = sessions().where('status', '==', 'OPEN');
    if (branchId) sessionQ = sessionQ.where('branchId', '==', branchId);

    const [todayAgg, weekAgg, monthAgg, productsCount, lowStockCount, sessionSnap] =
      await Promise.all([
        sumActiveSalesSince(today),
        sumActiveSalesSince(week),
        sumActiveSalesSince(month),
        products().where('isActive', '==', true).count().get(),
        !stockTrackingEnabled
          ? Promise.resolve(0)
          : stockMode === 'PER_BRANCH'
            ? import('./stock.service.js')
                .then((m) => m.stockService.getStockLevels({ lowStockOnly: true }))
                .then((r) => r.products.length)
            : lowStockItems()
                .count()
                .get()
                .then((s) => s.data().count),
        sessionQ.limit(1).get(),
      ]);

    let activeSession: {
      id: string;
      sessionNumber: string;
      openedBy: string | null;
      openedAt: Date;
      totalSales: number;
      totalTransactions: number;
    } | null = null;
    if (!sessionSnap.empty) {
      const d = sessionSnap.docs[0];
      const data = d.data() as {
        sessionNumber: string;
        openedById: string;
        openedAt: Timestamp;
        totalSalesCents: number;
        totalTransactions: number;
      };
      const userDoc = await users().doc(data.openedById).get();
      activeSession = {
        id: d.id,
        sessionNumber: data.sessionNumber,
        openedBy: userDoc.exists ? (userDoc.data() as { name: string }).name : null,
        openedAt: data.openedAt.toDate(),
        totalSales: fromCents(data.totalSalesCents),
        totalTransactions: data.totalTransactions,
      };
    }

    return {
      todaySales: fromCents(todayAgg.totalCents),
      weekSales: fromCents(weekAgg.totalCents),
      monthSales: fromCents(monthAgg.totalCents),
      todayTransactions: todayAgg.count,
      activeProducts: productsCount.data().count,
      lowStockCount,
      activeSession,
    };
  },

  /**
   * The detail behind the tappable "Today's sales" / "Transactions" cards.
   *
   * Runs EXACTLY the query `getStats()` uses for the today figure — same branch
   * scope, same `isVoided == false`, same local-midnight start — so the sheet
   * always adds back up to the number printed on the card. (A drill-down that
   * disagrees with its own card is worse than no drill-down.) Reusing the exact
   * predicate also means no new composite index: it is already in production.
   *
   * [receipts] decides whose individual receipts come back, mirroring the role
   * scoping on `GET /api/sales`: managers see the store's, everyone else sees
   * their own, and a caller without `sales.view` gets none. The aggregates are
   * always store-wide — they are the card's own figure, decomposed, and the
   * caller is already cleared to see that figure.
   */
  async getTodayBreakdown(params: {
    receipts: 'all' | 'own' | 'none';
    userId?: string;
    limit?: number;
  }) {
    const start = startOfDay();
    const snap = await (await scopedSales())
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .get();

    const byPaymentMethod: Tally = new Map();
    const byOrderType: Tally = new Map();
    let totalCents = 0;
    const receipts: Array<{
      id: string;
      receiptNumber: string;
      createdAt: Date;
      total: number;
      paymentMethod: string;
      orderType: string;
      cashier: string | null;
    }> = [];

    for (const d of snap.docs) {
      const data = d.data() as SaleDoc;
      totalCents += data.totalCents;
      tally(byPaymentMethod, data.paymentMethod ?? 'CASH', data.totalCents);
      tally(byOrderType, data.orderType ?? 'DINE_IN', data.totalCents);

      if (params.receipts === 'none') continue;
      if (params.receipts === 'own' && data.userId !== params.userId) continue;
      receipts.push({
        id: d.id,
        receiptNumber: data.receiptNumber ?? '',
        createdAt: data.createdAt.toDate(),
        total: fromCents(data.totalCents),
        paymentMethod: data.paymentMethod ?? 'CASH',
        orderType: data.orderType ?? 'DINE_IN',
        cashier: data.userName ?? null,
      });
    }
    receipts.sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());

    return {
      date: localDayKey(start),
      total: fromCents(totalCents),
      count: snap.size,
      average: averageOf(totalCents, snap.size),
      byPaymentMethod: toSlices(byPaymentMethod),
      byOrderType: toSlices(byOrderType),
      receiptScope: params.receipts,
      // Total in scope vs the page returned, so the sheet can say "+N more".
      receiptCount: receipts.length,
      receipts: receipts.slice(0, params.limit ?? 20),
    };
  },

  /**
   * The detail behind the tappable "This week" card: week-to-date broken down by
   * day, plus the same elapsed slice of last week for a like-for-like compare.
   *
   * The week starts on Sunday — `startOfWeek()`, the very boundary the card
   * uses, NOT the rolling `days = 7` window of `getSalesChart()`, which would
   * sum to a different number and make the sheet look broken.
   *
   * One query covers both windows (it starts at last week's boundary and the
   * two spans are partitioned in memory), and it keeps the card's predicate, so
   * there is no second round trip and no new index.
   */
  async getWeekBreakdown() {
    const weekStart = startOfWeek();
    const now = new Date();
    const prevStart = new Date(weekStart);
    prevStart.setDate(prevStart.getDate() - 7);
    // "Same time last week": the identical elapsed slice, so a Tuesday lunchtime
    // is compared with last Tuesday lunchtime and not with a whole finished week.
    const prevEnd = new Date(prevStart.getTime() + (now.getTime() - weekStart.getTime()));

    const snap = await (await scopedSales())
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(prevStart))
      .get();

    const byDay: Tally = new Map();
    const byPaymentMethod: Tally = new Map();
    let totalCents = 0;
    let count = 0;
    let previousCents = 0;
    let previousCount = 0;

    for (const d of snap.docs) {
      const data = d.data() as SaleDoc;
      const at = data.createdAt.toDate();
      if (at >= weekStart) {
        totalCents += data.totalCents;
        count++;
        tally(byDay, localDayKey(at), data.totalCents);
        tally(byPaymentMethod, data.paymentMethod ?? 'CASH', data.totalCents);
      } else if (at >= prevStart && at < prevEnd) {
        previousCents += data.totalCents;
        previousCount++;
      }
    }

    // Zero-fill Sunday → today, so a day with no sales reads as ₵0 instead of
    // silently disappearing from the run of days.
    const days: Array<{ date: string; total: number; count: number }> = [];
    for (const cursor = new Date(weekStart); cursor <= now; cursor.setDate(cursor.getDate() + 1)) {
      const key = localDayKey(cursor);
      const v = byDay.get(key);
      days.push({ date: key, total: v ? fromCents(v.totalCents) : 0, count: v?.count ?? 0 });
    }

    return {
      weekStart: localDayKey(weekStart),
      total: fromCents(totalCents),
      count,
      average: averageOf(totalCents, count),
      days,
      byPaymentMethod: toSlices(byPaymentMethod),
      previousTotal: fromCents(previousCents),
      previousCount,
    };
  },

  async getSalesChart(days = 7) {
    const start = new Date();
    start.setDate(start.getDate() - days + 1);
    start.setHours(0, 0, 0, 0);

    const snap = await (await scopedSales())
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .get();

    const byDay = new Map<string, { totalCents: number; count: number }>();
    for (const d of snap.docs) {
      const data = d.data() as SaleDoc;
      const dt = data.createdAt.toDate();
      const key = dt.toISOString().split('T')[0];
      const acc = byDay.get(key) ?? { totalCents: 0, count: 0 };
      acc.totalCents += data.totalCents;
      acc.count++;
      byDay.set(key, acc);
    }

    const result: Array<{ date: string; total: number; count: number }> = [];
    const current = new Date(start);
    const end = new Date();
    while (current <= end) {
      const key = current.toISOString().split('T')[0];
      const day = byDay.get(key);
      result.push({
        date: key,
        total: day ? fromCents(day.totalCents) : 0,
        count: day?.count ?? 0,
      });
      current.setDate(current.getDate() + 1);
    }
    return result;
  },

  async getTopProducts(limit = 10, days = 30) {
    const start = new Date();
    start.setDate(start.getDate() - days);

    // Walk recent non-voided sales, then their items subcollection.
    // For tenants with high sale volume this should be replaced by a
    // `/tenants/{t}/aggregates/top_products_30d` doc maintained by a trigger.
    const salesSnap = await (await scopedSales())
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .get();

    const totals = new Map<
      string,
      { productId: string; productName: string; quantity: number; totalCents: number }
    >();
    for (const sale of salesSnap.docs) {
      const itemsSnap = await sales().doc(sale.id).collection('items').get();
      for (const item of itemsSnap.docs) {
        const data = item.data() as SaleItemDoc;
        const acc = totals.get(data.productId) ?? {
          productId: data.productId,
          productName: data.productName,
          quantity: 0,
          totalCents: 0,
        };
        acc.quantity += data.quantity;
        acc.totalCents += data.totalCents;
        totals.set(data.productId, acc);
      }
    }
    return Array.from(totals.values())
      .sort((a, b) => b.totalCents - a.totalCents)
      .slice(0, limit)
      .map((r) => ({
        productId: r.productId,
        productName: r.productName,
        quantitySold: r.quantity,
        totalRevenue: fromCents(r.totalCents),
      }));
  },

  async getPaymentMethodBreakdown(days = 30) {
    const start = new Date();
    start.setDate(start.getDate() - days);
    const snap = await (await scopedSales())
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .get();
    const byMethod = new Map<string, { totalCents: number; count: number }>();
    for (const d of snap.docs) {
      const data = d.data() as SaleDoc;
      const acc = byMethod.get(data.paymentMethod) ?? { totalCents: 0, count: 0 };
      acc.totalCents += data.totalCents;
      acc.count++;
      byMethod.set(data.paymentMethod, acc);
    }
    return Array.from(byMethod.entries()).map(([method, v]) => ({
      method,
      total: fromCents(v.totalCents),
      count: v.count,
    }));
  },
};
