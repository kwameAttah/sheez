import { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { branchService } from './branch.service.js';
import { settingsService } from './settings.service.js';
import { deliveryOrderService } from './delivery-order.service.js';
import { AppError } from '../middleware/errorHandler.js';
import { isLowStockProduct } from '../lib/low-stock.js';

/**
 * Reports run as full-collection scans against the relevant date window.
 * For the current per-tenant data volume (single-store POS, low thousands of
 * sales per month) this is acceptable. Phase 3 introduces Firestore triggers
 * that maintain pre-aggregated rollup docs (`/aggregates/by_day/{YYYYMMDD}`,
 * etc.) which these handlers should switch to before scaling beyond ~100K
 * sales per tenant.
 */

function defaultStart(): Date {
  const d = new Date();
  d.setDate(d.getDate() - 29);
  d.setHours(0, 0, 0, 0);
  return d;
}

function defaultEnd(): Date {
  const d = new Date();
  d.setHours(23, 59, 59, 999);
  return d;
}

function parseDate(val: string | undefined, fallback: () => Date): Date {
  if (!val) return fallback();
  const d = new Date(val);
  return isNaN(d.getTime()) ? fallback() : d;
}

function dateKey(d: Date, granularity: string) {
  const yyyy = d.getFullYear();
  const mm = String(d.getMonth() + 1).padStart(2, '0');
  const dd = String(d.getDate()).padStart(2, '0');
  if (granularity === 'hourly') return `${yyyy}-${mm}-${dd}T${String(d.getHours()).padStart(2, '0')}`;
  if (granularity === 'monthly') return `${yyyy}-${mm}`;
  if (granularity === 'weekly') {
    const start = new Date(d);
    start.setDate(d.getDate() - d.getDay());
    return `${start.getFullYear()}-${String(start.getMonth() + 1).padStart(2, '0')}-${String(
      start.getDate()
    ).padStart(2, '0')}`;
  }
  return `${yyyy}-${mm}-${dd}`;
}

function sales() {
  return getTenantRoot().collection('sales');
}
function products() {
  return getTenantRoot().collection('products');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function customerTiers() {
  return getTenantRoot().collection('customer_tiers');
}
function stockAdjustments() {
  return getTenantRoot().collection('stock_adjustments');
}
function wasteLogs() {
  return getTenantRoot().collection('waste_logs');
}
function sessions() {
  return getTenantRoot().collection('sessions');
}
function recipes() {
  return getTenantRoot().collection('recipes');
}
function ingredients() {
  return getTenantRoot().collection('ingredients');
}
function users() {
  return getTenantRoot().collection('users');
}

interface SaleDoc {
  totalCents: number;
  subtotalCents: number;
  discountCents: number;
  discountType: string | null;
  paymentMethod: string;
  orderType: string;
  isVoided: boolean;
  voidReason: string | null;
  voidedAt: Timestamp | null;
  customerId: string | null;
  userId: string;
  userName: string | null;
  receiptNumber: string;
  createdAt: Timestamp;
}

interface SaleItemDoc {
  productId: string;
  productName: string;
  productSku: string | null;
  quantity: number;
  totalCents: number;
  unitPriceCents: number;
}

async function loadSalesInRange(start: Date, end: Date) {
  // Auto-scope to the caller's active branch when multi-branch is enabled (the
  // header switcher drives this). Returns null — i.e. tenant-wide, exactly as
  // before — when multi-branch is OFF, so legacy/un-backfilled data is never
  // excluded by a branchId equality filter.
  const branchId = await branchService.resolveReportBranch();
  let q: FirebaseFirestore.Query = sales()
    .where('createdAt', '>=', Timestamp.fromDate(start))
    .where('createdAt', '<=', Timestamp.fromDate(end));
  if (branchId) q = q.where('branchId', '==', branchId);
  const snap = await q.get();
  return snap.docs;
}

/**
 * Apply the active-branch filter to a branch-scoped query (sessions /
 * stock_adjustments). No-op (tenant-wide) when multi-branch is OFF, so legacy
 * docs without a branchId are never excluded.
 */
async function applyBranchFilter(q: FirebaseFirestore.Query): Promise<FirebaseFirestore.Query> {
  const branchId = await branchService.resolveReportBranch();
  return branchId ? q.where('branchId', '==', branchId) : q;
}

async function loadItemsForSales(saleDocs: FirebaseFirestore.QueryDocumentSnapshot[]) {
  const items: Array<{ saleId: string; sale: SaleDoc; item: SaleItemDoc }> = [];
  for (const sale of saleDocs) {
    const data = sale.data() as SaleDoc;
    if (data.isVoided) continue;
    const itemsSnap = await sales().doc(sale.id).collection('items').get();
    for (const i of itemsSnap.docs) {
      items.push({ saleId: sale.id, sale: data, item: i.data() as SaleItemDoc });
    }
  }
  return items;
}

/**
 * Shared in-memory aggregations over an already-loaded set of sale docs. These
 * are extracted verbatim from the date-range report methods so the per-session
 * report (which scopes by `sessionId` instead of a date window) produces
 * byte-identical numbers. Keep these pure — load/branch-scope happens upstream.
 */

/** Revenue / orders / avg order, with voided sales excluded but counted. */
function aggregateSummary(saleDocs: FirebaseFirestore.QueryDocumentSnapshot[]) {
  let revenueCents = 0;
  let orders = 0;
  let voidedCount = 0;
  for (const d of saleDocs) {
    const data = d.data() as SaleDoc;
    if (data.isVoided) {
      voidedCount++;
      continue;
    }
    revenueCents += data.totalCents;
    orders++;
  }
  return {
    revenue: fromCents(revenueCents),
    orders,
    avgOrder: orders > 0 ? fromCents(Math.round(revenueCents / orders)) : 0,
    voidedCount,
  };
}

/** Revenue/quantity by product category, with percentage of total revenue. */
function aggregateByCategory(
  items: Array<{ item: SaleItemDoc }>,
  productMap: Map<string, { categoryName: string | null; categoryColor: string | null }>
) {
  const byCat = new Map<string, { name: string; color: string | null; revenueCents: number; quantity: number }>();
  for (const { item } of items) {
    const product = productMap.get(item.productId);
    const name = product?.categoryName ?? 'Uncategorized';
    const acc = byCat.get(name) ?? {
      name,
      color: product?.categoryColor ?? null,
      revenueCents: 0,
      quantity: 0,
    };
    acc.revenueCents += item.totalCents;
    acc.quantity += item.quantity;
    byCat.set(name, acc);
  }
  const totalCents = Array.from(byCat.values()).reduce((s, v) => s + v.revenueCents, 0);
  return Array.from(byCat.values())
    .sort((a, b) => b.revenueCents - a.revenueCents)
    .map((v) => ({
      categoryName: v.name,
      color: v.color,
      revenue: fromCents(v.revenueCents),
      quantity: v.quantity,
      percentage:
        totalCents > 0 ? Math.round((v.revenueCents / totalCents) * 1000) / 10 : 0,
    }));
}

/** Top products by revenue/quantity/profit (with cost-based profit). */
function aggregateByProduct(
  items: Array<{ item: SaleItemDoc }>,
  productMap: Map<
    string,
    { name: string; sku: string | null; categoryName: string | null; costPriceCents: number }
  >,
  sortBy = 'revenue',
  order = 'desc',
  limit = 50
) {
  const byProduct = new Map<
    string,
    {
      productName: string;
      sku: string | null;
      categoryName: string | null;
      revenueCents: number;
      quantity: number;
      profitCents: number;
    }
  >();
  for (const { item } of items) {
    const product = productMap.get(item.productId);
    const key = item.productName + '||' + (product?.sku ?? '');
    const acc = byProduct.get(key) ?? {
      productName: item.productName,
      sku: product?.sku ?? null,
      categoryName: product?.categoryName ?? null,
      revenueCents: 0,
      quantity: 0,
      profitCents: 0,
    };
    acc.revenueCents += item.totalCents;
    acc.quantity += item.quantity;
    const costCents = (product?.costPriceCents ?? 0) * item.quantity;
    acc.profitCents += item.totalCents - costCents;
    byProduct.set(key, acc);
  }

  const arr = Array.from(byProduct.values());
  const orderDir = order === 'asc' ? 1 : -1;
  arr.sort((a, b) => {
    if (sortBy === 'quantity') return (a.quantity - b.quantity) * orderDir;
    if (sortBy === 'profit') return (a.profitCents - b.profitCents) * orderDir;
    return (a.revenueCents - b.revenueCents) * orderDir;
  });
  return arr.slice(0, limit).map((r) => ({
    productName: r.productName,
    sku: r.sku,
    categoryName: r.categoryName,
    revenue: fromCents(r.revenueCents),
    quantity: r.quantity,
    profit: fromCents(r.profitCents),
  }));
}

/** Payment-method totals (the `summary` half of the payment-methods report). */
function aggregatePaymentSummary(saleDocs: FirebaseFirestore.QueryDocumentSnapshot[]) {
  const byMethod = new Map<string, { totalCents: number; count: number }>();
  for (const d of saleDocs) {
    const data = d.data() as SaleDoc;
    if (data.isVoided) continue;
    const acc = byMethod.get(data.paymentMethod) ?? { totalCents: 0, count: 0 };
    acc.totalCents += data.totalCents;
    acc.count++;
    byMethod.set(data.paymentMethod, acc);
  }
  const grandTotal = Array.from(byMethod.values()).reduce((s, v) => s + v.totalCents, 0);
  return Array.from(byMethod.entries()).map(([method, v]) => ({
    method,
    total: fromCents(v.totalCents),
    count: v.count,
    percentage: grandTotal > 0 ? Math.round((v.totalCents / grandTotal) * 1000) / 10 : 0,
  }));
}

/** Session doc fields needed to shape a session report (subset of SessionDoc). */
interface SessionReportDoc {
  sessionNumber: string;
  status: string;
  openingCashCents: number;
  closingCashCents: number | null;
  expectedCashCents: number | null;
  cashDifferenceCents: number | null;
  totalSalesCents: number;
  totalTransactions: number;
  openedById: string;
  openedByName: string | null;
  closedById: string | null;
  closedByName: string | null;
  closingNotes: string | null;
  openedAt: Timestamp;
  closedAt: Timestamp | null;
  branchId?: string | null;
}

/**
 * Mirrors `shapeSession` in pos.service.ts so the Flutter `POSSession` model
 * parses the session report's `session` block with no new mapping.
 */
function shapeSessionForReport(id: string, data: SessionReportDoc) {
  return {
    id,
    sessionNumber: data.sessionNumber,
    status: data.status,
    openingCash: fromCents(data.openingCashCents),
    closingCash: data.closingCashCents !== null ? fromCents(data.closingCashCents) : null,
    expectedCash: data.expectedCashCents !== null ? fromCents(data.expectedCashCents) : null,
    cashDifference:
      data.cashDifferenceCents !== null ? fromCents(data.cashDifferenceCents) : null,
    totalSales: fromCents(data.totalSalesCents),
    totalTransactions: data.totalTransactions,
    openedById: data.openedById,
    openedBy: { id: data.openedById, name: data.openedByName },
    closedById: data.closedById,
    closedBy: data.closedById ? { id: data.closedById, name: data.closedByName } : null,
    closingNotes: data.closingNotes,
    openedAt: data.openedAt.toDate(),
    closedAt: data.closedAt?.toDate() ?? null,
  };
}

export const reportsService = {
  async salesHeatmap(year: number, metric: 'revenue' | 'count') {
    const start = new Date(year, 0, 1);
    const end = new Date(year, 11, 31, 23, 59, 59, 999);
    const docs = await loadSalesInRange(start, end);

    const byDay = new Map<string, { revenueCents: number; count: number }>();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      if (data.isVoided) continue;
      const key = data.createdAt.toDate().toISOString().split('T')[0];
      const acc = byDay.get(key) ?? { revenueCents: 0, count: 0 };
      acc.revenueCents += data.totalCents;
      acc.count++;
      byDay.set(key, acc);
    }
    const days = Array.from(byDay.entries())
      .sort((a, b) => a[0].localeCompare(b[0]))
      .map(([date, v]) => ({
        date,
        value: metric === 'revenue' ? fromCents(v.revenueCents) : v.count,
      }));
    return { year, metric, days };
  },

  /**
   * The Performance report: what came in over the period, bucketed by time and
   * split by WHERE IT CAME FROM.
   *
   * Answers a question no sales-only report can. `sales` is money taken at the
   * register, so a report built on it alone cannot see an online order nobody
   * has paid for yet, and cannot tell a walk-in from a WhatsApp order — the
   * whole point of asking which channel is worth the effort.
   *
   * SOURCES. A delivery order names its own origin: `externalSource` means a
   * marketplace agent pushed it (Asetena), `takenById === PUBLIC` means the
   * customer used the shop's own storefront, PHONE means staff typed it from a
   * call, and anything else is staff at the counter. A `sales` doc with no order
   * behind it is a walk-in.
   *
   * COUNTED ONCE. An online order settled at the register exists TWICE — as the
   * order and as the sale it produced (`settledSaleId`) — so counting both would
   * double every online sale. The sale's money is attributed to the ORDER's
   * source and the sale is not counted as its own order.
   *
   * ORDERS ARE NOT SALES. `orders` counts everything that arrived, paid or not;
   * `revenue` counts only money actually collected. A shop comparing channels
   * needs both: a channel that brings ten orders and collects on three is a
   * different problem from one that brings three and collects on three.
   */
  async performance(
    startDate: string | undefined,
    endDate: string | undefined,
    granularity = 'daily',
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);

    type Bucket = { revenueCents: number; orders: number; unpaid: number };
    const blank = (): Bucket => ({ revenueCents: 0, orders: 0, unpaid: 0 });
    const buckets = new Map<string, Bucket>();
    const bySource = new Map<string, Bucket & { cancelled: number }>();
    const bucketBySource = new Map<string, Map<string, Bucket>>();

    // Two extra views over the SAME pass, because they answer questions the
    // main timeline cannot and re-querying for each would triple the reads:
    //  - `days` is always daily, whatever the chart granularity, so a calendar
    //    can be drawn for a year without asking for day buckets separately.
    //  - `hourGrid` is weekday x hour across the whole range: "Friday at 7pm"
    //    is a fact about a restaurant that no single-axis chart shows.
    const days = new Map<string, Bucket>();
    const hourGrid = new Map<string, Bucket>(); // `${weekday}-${hour}`

    const addViews = (at: Date, revenueCents: number, orders: number, unpaid: number) => {
      const dk = dateKey(at, 'daily');
      const d = days.get(dk) ?? blank();
      d.revenueCents += revenueCents;
      d.orders += orders;
      d.unpaid += unpaid;
      days.set(dk, d);

      // Monday = 0, so the grid reads like the week a shop plans.
      const wd = (at.getDay() + 6) % 7;
      const hk = `${wd}-${at.getHours()}`;
      const h = hourGrid.get(hk) ?? blank();
      h.revenueCents += revenueCents;
      h.orders += orders;
      h.unpaid += unpaid;
      hourGrid.set(hk, h);
    };

    const add = (source: string, at: Date, revenueCents: number, orders: number, unpaid: number, cancelled = 0) => {
      addViews(at, revenueCents, orders, unpaid);
      const key = dateKey(at, granularity);
      const b = buckets.get(key) ?? blank();
      b.revenueCents += revenueCents;
      b.orders += orders;
      b.unpaid += unpaid;
      buckets.set(key, b);

      const s = bySource.get(source) ?? { ...blank(), cancelled: 0 };
      s.revenueCents += revenueCents;
      s.orders += orders;
      s.unpaid += unpaid;
      s.cancelled += cancelled;
      bySource.set(source, s);

      const perSource = bucketBySource.get(source) ?? new Map<string, Bucket>();
      const sb = perSource.get(key) ?? blank();
      sb.revenueCents += revenueCents;
      sb.orders += orders;
      sb.unpaid += unpaid;
      perSource.set(key, sb);
      bucketBySource.set(source, perSource);
    };

    // ---- Delivery orders: every channel that is not the counter ------------
    const orderDocs = await getTenantRoot()
      .collection('delivery_orders')
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .where('createdAt', '<=', Timestamp.fromDate(end))
      .get();

    /** saleId -> the source of the order it settled, so its money is attributed there. */
    const settledSaleSource = new Map<string, string>();

    for (const d of orderDocs.docs) {
      const o = d.data() as {
        createdAt: Timestamp;
        totalCents: number;
        amountPaidCents?: number;
        status: string;
        channel?: string;
        takenById?: string;
        externalSource?: string | null;
        settledSaleId?: string | null;
        isPrivateOrder?: boolean;
        awaitingPayment?: boolean;
      };
      // A pay-online order nobody paid for is not an order the shop ever saw;
      // it is an abandoned checkout and has its own board.
      if (o.awaitingPayment === true) continue;

      const source = o.externalSource
        ? 'agent'
        : o.isPrivateOrder
          ? 'preorder'
          : o.takenById === 'PUBLIC'
            ? 'storefront'
            : o.channel === 'PHONE'
              ? 'phone'
              : 'pos';

      if (o.settledSaleId) settledSaleSource.set(o.settledSaleId, source);

      const cancelled = o.status === 'CANCELLED';
      const paid = o.amountPaidCents ?? 0;
      // Money for a settled order arrives on its sale; counting it here too
      // would double it.
      const revenue = o.settledSaleId || cancelled ? 0 : paid;
      add(source, o.createdAt.toDate(), revenue, cancelled ? 0 : 1, !cancelled && paid < o.totalCents ? 1 : 0, cancelled ? 1 : 0);
    }

    // ---- Sales: the counter, plus the money settled for online orders ------
    for (const d of await loadSalesInRange(start, end)) {
      const s = d.data() as SaleDoc;
      if (s.isVoided) continue;
      const fromOrder = settledSaleSource.get(d.id);
      // A sale behind an online order adds its money to that channel but not a
      // second order — the order was already counted above.
      add(fromOrder ?? 'pos', s.createdAt.toDate(), s.totalCents, fromOrder ? 0 : 1, 0);
    }

    const LABELS: Record<string, string> = {
      pos: 'Counter',
      storefront: 'Online store',
      agent: 'WhatsApp agent',
      phone: 'Phone',
      preorder: 'Pre-orders',
    };

    const totals = Array.from(buckets.values()).reduce(
      (acc, b) => ({
        revenueCents: acc.revenueCents + b.revenueCents,
        orders: acc.orders + b.orders,
        unpaid: acc.unpaid + b.unpaid,
      }),
      { revenueCents: 0, orders: 0, unpaid: 0 },
    );

    return {
      granularity,
      start: start.toISOString(),
      end: end.toISOString(),
      buckets: Array.from(buckets.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([key, b]) => ({
          key,
          revenue: fromCents(b.revenueCents),
          orders: b.orders,
          unpaid: b.unpaid,
        })),
      // Always daily, for the calendar view — independent of `granularity`.
      days: Array.from(days.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([key, b]) => ({ key, revenue: fromCents(b.revenueCents), orders: b.orders, unpaid: b.unpaid })),
      // weekday (0 = Monday) x hour, summed over the whole range.
      hourGrid: Array.from(hourGrid.entries()).map(([k, b]) => {
        const [weekday, hour] = k.split('-').map(Number);
        return { weekday, hour, revenue: fromCents(b.revenueCents), orders: b.orders };
      }),
      sources: Array.from(bySource.entries())
        .map(([id, v]) => ({
          id,
          label: LABELS[id] ?? id,
          revenue: fromCents(v.revenueCents),
          orders: v.orders,
          unpaid: v.unpaid,
          cancelled: v.cancelled,
          avgOrder: v.orders > 0 ? fromCents(Math.round(v.revenueCents / v.orders)) : 0,
          buckets: Array.from(bucketBySource.get(id) ?? [])
            .sort((a, b) => a[0].localeCompare(b[0]))
            .map(([key, b]) => ({ key, revenue: fromCents(b.revenueCents), orders: b.orders, unpaid: b.unpaid })),
        }))
        .sort((a, b) => b.orders - a.orders),
      totals: {
        revenue: fromCents(totals.revenueCents),
        orders: totals.orders,
        unpaid: totals.unpaid,
        avgOrder: totals.orders > 0 ? fromCents(Math.round(totals.revenueCents / totals.orders)) : 0,
      },
    };
  },

  async salesTrends(
    startDate: string | undefined,
    endDate: string | undefined,
    granularity = 'daily',
    comparePrior = false
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);

    const aggregate = async (s: Date, e: Date) => {
      const docs = await loadSalesInRange(s, e);
      const byPeriod = new Map<string, { revenueCents: number; count: number; sumOrderCents: number }>();
      for (const d of docs) {
        const data = d.data() as SaleDoc;
        if (data.isVoided) continue;
        const key = dateKey(data.createdAt.toDate(), granularity);
        const acc = byPeriod.get(key) ?? { revenueCents: 0, count: 0, sumOrderCents: 0 };
        acc.revenueCents += data.totalCents;
        acc.count++;
        acc.sumOrderCents += data.totalCents;
        byPeriod.set(key, acc);
      }
      return Array.from(byPeriod.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([period, v]) => ({
          period,
          revenue: fromCents(v.revenueCents),
          count: v.count,
          avgOrder: v.count > 0 ? fromCents(Math.round(v.sumOrderCents / v.count)) : 0,
        }));
    };

    const current = await aggregate(start, end);
    let prior: typeof current = [];
    if (comparePrior) {
      const diff = end.getTime() - start.getTime();
      prior = await aggregate(new Date(start.getTime() - diff), new Date(start.getTime() - 1));
    }
    return { current, prior };
  },

  async salesByCategory(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const saleDocs = await loadSalesInRange(start, end);
    const items = await loadItemsForSales(saleDocs);

    // Look up product → category snapshot. Items already store productId; we
    // need category info, which the product doc carries.
    const productIds = Array.from(new Set(items.map((i) => i.item.productId)));
    const productRefs = productIds.map((id) => products().doc(id));
    const productSnaps =
      productRefs.length > 0 ? await products().firestore.getAll(...productRefs) : [];
    const productMap = new Map<string, { categoryName: string | null; categoryColor: string | null }>();
    productSnaps.forEach((s) => {
      if (s.exists) {
        const data = s.data() as { categoryName: string | null; categoryColor: string | null };
        productMap.set(s.id, {
          categoryName: data.categoryName,
          categoryColor: data.categoryColor,
        });
      }
    });

    return aggregateByCategory(items, productMap);
  },

  async salesByProduct(
    startDate: string | undefined,
    endDate: string | undefined,
    sortBy = 'revenue',
    order = 'desc',
    limit = 50
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const saleDocs = await loadSalesInRange(start, end);
    const items = await loadItemsForSales(saleDocs);

    const productIds = Array.from(new Set(items.map((i) => i.item.productId)));
    const productSnaps =
      productIds.length > 0
        ? await products().firestore.getAll(...productIds.map((id) => products().doc(id)))
        : [];
    const productMap = new Map<
      string,
      { name: string; sku: string | null; categoryName: string | null; costPriceCents: number }
    >();
    productSnaps.forEach((s) => {
      if (s.exists) {
        const data = s.data() as {
          name: string;
          sku: string | null;
          categoryName: string | null;
          costPriceCents: number;
        };
        productMap.set(s.id, {
          name: data.name,
          sku: data.sku,
          categoryName: data.categoryName,
          costPriceCents: data.costPriceCents,
        });
      }
    });

    return aggregateByProduct(items, productMap, sortBy, order, limit);
  },

  async paymentMethods(
    startDate: string | undefined,
    endDate: string | undefined,
    granularity = 'daily'
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const docs = await loadSalesInRange(start, end);

    const trendMap = new Map<string, Map<string, number>>();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      if (data.isVoided) continue;
      const key = dateKey(data.createdAt.toDate(), granularity);
      const periodMap = trendMap.get(key) ?? new Map<string, number>();
      periodMap.set(data.paymentMethod, (periodMap.get(data.paymentMethod) ?? 0) + data.totalCents);
      trendMap.set(key, periodMap);
    }
    return {
      summary: aggregatePaymentSummary(docs),
      trend: Array.from(trendMap.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([period, methodMap]) => {
          const obj: Record<string, number | string> = { period };
          for (const [method, totalCents] of methodMap) {
            obj[method] = fromCents(totalCents);
          }
          return obj;
        }),
    };
  },

  async orderTypes(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const docs = await loadSalesInRange(start, end);
    const byType = new Map<string, { totalCents: number; count: number }>();
    const trendMap = new Map<string, Map<string, number>>();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      if (data.isVoided) continue;
      const acc = byType.get(data.orderType) ?? { totalCents: 0, count: 0 };
      acc.totalCents += data.totalCents;
      acc.count++;
      byType.set(data.orderType, acc);
      const key = data.createdAt.toDate().toISOString().split('T')[0];
      const periodMap = trendMap.get(key) ?? new Map<string, number>();
      periodMap.set(data.orderType, (periodMap.get(data.orderType) ?? 0) + data.totalCents);
      trendMap.set(key, periodMap);
    }
    const grandTotal = Array.from(byType.values()).reduce((s, v) => s + v.totalCents, 0);
    return {
      summary: Array.from(byType.entries()).map(([orderType, v]) => ({
        orderType,
        total: fromCents(v.totalCents),
        count: v.count,
        percentage: grandTotal > 0 ? Math.round((v.totalCents / grandTotal) * 1000) / 10 : 0,
      })),
      trend: Array.from(trendMap.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([period, typeMap]) => {
          const obj: Record<string, number | string> = { period };
          for (const [t, totalCents] of typeMap) obj[t] = fromCents(totalCents);
          return obj;
        }),
    };
  },

  /**
   * Pre-order (link-only) revenue for the period, by delivery date. Pre-orders
   * are private `delivery_orders` that never become POS `sales`, so every
   * sales-based report omits them — this surfaces their revenue so the P&L
   * reflects them. Cancelled orders carry no revenue and are excluded (matching
   * the Pre-Orders calendar's day totals). `collected` is what's actually been
   * paid (pay-later orders bill on delivery), `outstanding` the rest.
   */
  async preOrderRevenue(startDate: string | undefined, endDate: string | undefined) {
    const from = (startDate ?? '0000-01-01').slice(0, 10);
    const to = (endDate ?? '9999-12-31').slice(0, 10);
    const orders = await deliveryOrderService.listPrivateOrders({ from, to });
    const active = orders.filter((o) => o.status !== 'CANCELLED');
    const revenue = active.reduce((s, o) => s + Number(o.total), 0);
    const collected = active.reduce((s, o) => s + Number((o as { amountPaid?: number }).amountPaid ?? 0), 0);
    return {
      revenue,
      collected,
      outstanding: Math.max(0, revenue - collected),
      orders: active.length,
      cancelled: orders.length - active.length,
      avgOrder: active.length > 0 ? revenue / active.length : 0,
    };
  },

  async discounts(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const docs = await loadSalesInRange(start, end);
    let totalSalesCount = 0;
    let discountedSalesCount = 0;
    let totalDiscountCents = 0;
    let sumDiscountForAvgCents = 0;
    const byType = new Map<string, { totalDiscountCents: number; count: number }>();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      if (data.isVoided) continue;
      totalSalesCount++;
      if (data.discountCents > 0) {
        discountedSalesCount++;
        totalDiscountCents += data.discountCents;
        sumDiscountForAvgCents += data.discountCents;
        const type = data.discountType ?? 'Unknown';
        const acc = byType.get(type) ?? { totalDiscountCents: 0, count: 0 };
        acc.totalDiscountCents += data.discountCents;
        acc.count++;
        byType.set(type, acc);
      }
    }
    return {
      totalDiscounts: fromCents(totalDiscountCents),
      discountedSalesCount,
      totalSalesCount,
      avgDiscountAmount:
        discountedSalesCount > 0
          ? fromCents(Math.round(sumDiscountForAvgCents / discountedSalesCount))
          : 0,
      byType: Array.from(byType.entries())
        .sort((a, b) => b[1].totalDiscountCents - a[1].totalDiscountCents)
        .map(([type, v]) => ({
          type,
          totalDiscount: fromCents(v.totalDiscountCents),
          count: v.count,
        })),
    };
  },

  async voids(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const snap = await sales()
      .where('isVoided', '==', true)
      .where('voidedAt', '>=', Timestamp.fromDate(start))
      .where('voidedAt', '<=', Timestamp.fromDate(end))
      .orderBy('voidedAt', 'desc')
      .get();
    const voidedSales = snap.docs.map((d) => ({ id: d.id, data: d.data() as SaleDoc }));

    let totalCents = 0;
    const byReasonMap = new Map<string, { reason: string; count: number; amountCents: number }>();
    const byCashierMap = new Map<string, { name: string; count: number; amountCents: number }>();
    for (const { data } of voidedSales) {
      totalCents += data.totalCents;
      const reason = data.voidReason || 'Not specified';
      const acc = byReasonMap.get(reason) ?? { reason, count: 0, amountCents: 0 };
      acc.count++;
      acc.amountCents += data.totalCents;
      byReasonMap.set(reason, acc);
      const name = data.userName ?? 'Unknown';
      const cashier = byCashierMap.get(name) ?? { name, count: 0, amountCents: 0 };
      cashier.count++;
      cashier.amountCents += data.totalCents;
      byCashierMap.set(name, cashier);
    }
    return {
      totalVoided: voidedSales.length,
      totalAmount: fromCents(totalCents),
      byReason: Array.from(byReasonMap.values()).map((v) => ({
        reason: v.reason,
        count: v.count,
        amount: fromCents(v.amountCents),
      })),
      byCashier: Array.from(byCashierMap.values()).map((v) => ({
        name: v.name,
        count: v.count,
        amount: fromCents(v.amountCents),
      })),
      recentVoids: voidedSales.slice(0, 20).map(({ data }) => ({
        receiptNumber: data.receiptNumber,
        total: fromCents(data.totalCents),
        reason: data.voidReason || 'Not specified',
        cashier: data.userName ?? 'Unknown',
        voidedAt: data.voidedAt?.toDate() ?? null,
      })),
    };
  },

  async stockValuation(categoryId?: string) {
    let q: FirebaseFirestore.Query = products().where('isActive', '==', true);
    if (categoryId) q = q.where('categoryId', '==', categoryId);
    const snap = await q.orderBy('nameLower', 'asc').get();
    let totalCostCents = 0;
    let totalRetailCents = 0;
    const items = snap.docs.map((d) => {
      const data = d.data() as {
        name: string;
        sku: string | null;
        categoryName: string | null;
        quantity: number;
        costPriceCents: number;
        sellingPriceCents: number;
      };
      const costValueCents = data.costPriceCents * data.quantity;
      const retailValueCents = data.sellingPriceCents * data.quantity;
      totalCostCents += costValueCents;
      totalRetailCents += retailValueCents;
      return {
        name: data.name,
        sku: data.sku,
        categoryName: data.categoryName,
        quantity: data.quantity,
        costPrice: fromCents(data.costPriceCents),
        sellingPrice: fromCents(data.sellingPriceCents),
        costValue: fromCents(costValueCents),
        retailValue: fromCents(retailValueCents),
      };
    });
    const byCategoryMap = new Map<
      string,
      { categoryName: string; costCents: number; retailCents: number; itemCount: number }
    >();
    for (const item of items) {
      const cat = item.categoryName || 'Uncategorized';
      const acc = byCategoryMap.get(cat) ?? {
        categoryName: cat,
        costCents: 0,
        retailCents: 0,
        itemCount: 0,
      };
      acc.costCents += Math.round(item.costValue * 100);
      acc.retailCents += Math.round(item.retailValue * 100);
      acc.itemCount++;
      byCategoryMap.set(cat, acc);
    }
    return {
      totalCostValue: fromCents(totalCostCents),
      totalRetailValue: fromCents(totalRetailCents),
      totalItems: items.length,
      byCategory: Array.from(byCategoryMap.values()).map((v) => ({
        categoryName: v.categoryName,
        costValue: fromCents(v.costCents),
        retailValue: fromCents(v.retailCents),
        itemCount: v.itemCount,
      })),
      items,
    };
  },

  async stockMovement(
    startDate: string | undefined,
    endDate: string | undefined,
    productId?: string
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    let q: FirebaseFirestore.Query = stockAdjustments()
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .where('createdAt', '<=', Timestamp.fromDate(end));
    if (productId) q = q.where('productId', '==', productId);
    q = await applyBranchFilter(q);
    const snap = await q.get();

    const summary = new Map<string, { totalQuantity: number; count: number }>();
    const byProductMap = new Map<
      string,
      { productName: string; type: string; totalQuantity: number; count: number }
    >();
    const trendMap = new Map<string, Map<string, number>>();
    for (const d of snap.docs) {
      const data = d.data() as {
        type: string;
        quantity: number;
        productId: string;
        productName: string;
        createdAt: Timestamp;
      };
      const sumAcc = summary.get(data.type) ?? { totalQuantity: 0, count: 0 };
      sumAcc.totalQuantity += data.quantity;
      sumAcc.count++;
      summary.set(data.type, sumAcc);

      const pkey = data.productName + '||' + data.type;
      const pAcc = byProductMap.get(pkey) ?? {
        productName: data.productName,
        type: data.type,
        totalQuantity: 0,
        count: 0,
      };
      pAcc.totalQuantity += data.quantity;
      pAcc.count++;
      byProductMap.set(pkey, pAcc);

      const period = data.createdAt.toDate().toISOString().split('T')[0];
      const tMap = trendMap.get(period) ?? new Map<string, number>();
      tMap.set(data.type, (tMap.get(data.type) ?? 0) + data.quantity);
      trendMap.set(period, tMap);
    }
    return {
      summary: Array.from(summary.entries()).map(([type, v]) => ({
        type,
        totalQuantity: v.totalQuantity,
        count: v.count,
      })),
      byProduct: Array.from(byProductMap.values()),
      trend: Array.from(trendMap.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .flatMap(([period, tMap]) =>
          Array.from(tMap.entries()).map(([type, totalQuantity]) => ({
            period,
            type,
            totalQuantity,
          }))
        ),
    };
  },

  async lowStock() {
    // Master switch off ⇒ inventory isn't tracked at all, so there are no
    // low-stock items to report.
    if (!(await settingsService.isStockTrackingEnabled())) return [];

    // PER_BRANCH: the SHARED low-stock markers (based on products.quantity) are
    // meaningless, so compute live from the active branch's stock levels
    // (getStockLevels already drops untracked items).
    if ((await branchService.getConfig()).stockMode === 'PER_BRANCH') {
      const { stockService } = await import('./stock.service.js');
      const levels = await stockService.getStockLevels({ lowStockOnly: true });
      return levels.products
        .map((p) => ({
          name: p.name,
          sku: p.sku,
          quantity: p.quantity,
          minStock: p.minStock,
          deficit: p.minStock - p.quantity,
          categoryName: p.category?.name ?? null,
        }))
        .sort((a, b) => b.deficit - a.deficit);
    }

    // Phase 3: read from the maintained low-stock marker collection (kept in
    // sync by the onProductWritten trigger). Falls back to a live scan if
    // the markers haven't been populated yet (e.g. fresh tenant pre-trigger
    // deploy).
    const markerSnap = await getTenantRoot()
      .collection('aggregates')
      .doc('low_stock_items')
      .collection('items')
      .get();

    if (!markerSnap.empty) {
      const items = markerSnap.docs.map((d) => {
        const data = d.data() as {
          name: string | null;
          sku: string | null;
          quantity: number;
          minStock: number;
          deficit: number;
          categoryName: string | null;
        };
        return {
          name: data.name ?? '',
          sku: data.sku,
          quantity: data.quantity,
          minStock: data.minStock,
          deficit: data.deficit,
          categoryName: data.categoryName,
        };
      });
      items.sort((a, b) => b.deficit - a.deficit);
      return items;
    }

    const snap = await products().where('isActive', '==', true).get();
    const items = snap.docs
      .map((d) => {
        const data = d.data() as {
          name: string;
          sku: string | null;
          quantity: number;
          minStock: number;
          categoryName: string | null;
          trackStock?: boolean;
          isActive?: boolean;
        };
        return data;
      })
      // Shared rule (lib/low-stock.ts) rather than an inline copy — the marker
      // trigger got this wrong once and flagged 139 untracked dishes.
      .filter(isLowStockProduct)
      .map((p) => ({
        name: p.name,
        sku: p.sku,
        quantity: p.quantity,
        minStock: p.minStock,
        deficit: p.minStock - p.quantity,
        categoryName: p.categoryName,
      }));
    items.sort((a, b) => b.deficit - a.deficit);
    return items;
  },

  async topCustomers(
    startDate: string | undefined,
    endDate: string | undefined,
    sortBy = 'totalSpent',
    limit = 50
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const docs = await loadSalesInRange(start, end);

    const byCustomer = new Map<
      string,
      { totalSpentCents: number; orderCount: number }
    >();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      if (data.isVoided || !data.customerId) continue;
      const acc = byCustomer.get(data.customerId) ?? { totalSpentCents: 0, orderCount: 0 };
      acc.totalSpentCents += data.totalCents;
      acc.orderCount++;
      byCustomer.set(data.customerId, acc);
    }

    if (byCustomer.size === 0) return [];

    const customerIds = Array.from(byCustomer.keys());
    const customerSnaps = await customers().firestore.getAll(
      ...customerIds.map((id) => customers().doc(id))
    );
    const customerMap = new Map<
      string,
      { name: string; phone: string; tierId: string | null; tierName: string | null }
    >();
    customerSnaps.forEach((s) => {
      if (s.exists) {
        const data = s.data() as {
          name: string;
          phone: string;
          tierId: string | null;
          tierName: string | null;
        };
        customerMap.set(s.id, data);
      }
    });

    const rows = customerIds.map((id) => {
      const agg = byCustomer.get(id)!;
      const customer = customerMap.get(id);
      return {
        name: customer?.name ?? 'Unknown',
        phone: customer?.phone ?? '',
        tierName: customer?.tierName ?? null,
        totalSpentCents: agg.totalSpentCents,
        totalOrders: agg.orderCount,
        avgOrderCents:
          agg.orderCount > 0 ? Math.round(agg.totalSpentCents / agg.orderCount) : 0,
      };
    });
    rows.sort((a, b) => {
      if (sortBy === 'totalOrders') return b.totalOrders - a.totalOrders;
      return b.totalSpentCents - a.totalSpentCents;
    });
    return rows.slice(0, limit).map((r) => ({
      name: r.name,
      phone: r.phone,
      tierName: r.tierName,
      totalSpent: fromCents(r.totalSpentCents),
      totalOrders: r.totalOrders,
      avgOrderValue: fromCents(r.avgOrderCents),
    }));
  },

  async customerGrowth(
    startDate: string | undefined,
    endDate: string | undefined,
    granularity = 'daily'
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);

    const totalSnap = await customers().count().get();
    const totalCustomers = totalSnap.data().count;

    const beforeSnap = await customers()
      .where('createdAt', '<', Timestamp.fromDate(start))
      .count()
      .get();
    const countBefore = beforeSnap.data().count;

    const inRangeSnap = await customers()
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .where('createdAt', '<=', Timestamp.fromDate(end))
      .get();
    const trendMap = new Map<string, number>();
    for (const d of inRangeSnap.docs) {
      const data = d.data() as { createdAt: Timestamp };
      const key = dateKey(data.createdAt.toDate(), granularity);
      trendMap.set(key, (trendMap.get(key) ?? 0) + 1);
    }
    let cumulative = countBefore;
    const trend = Array.from(trendMap.entries())
      .sort((a, b) => a[0].localeCompare(b[0]))
      .map(([period, newCustomers]) => {
        cumulative += newCustomers;
        return { period, newCustomers, cumulative };
      });
    return { total: totalCustomers, newInPeriod: inRangeSnap.size, trend };
  },

  async customerRetention(activeDays = 90) {
    const cutoff = new Date();
    cutoff.setDate(cutoff.getDate() - activeDays);
    const [totalSnap, activeSnap] = await Promise.all([
      customers().count().get(),
      customers()
        .where('lastOrderAt', '>=', Timestamp.fromDate(cutoff))
        .count()
        .get(),
    ]);
    const totalCustomers = totalSnap.data().count;
    const activeCustomers = activeSnap.data().count;
    const inactiveCustomers = totalCustomers - activeCustomers;
    return {
      totalCustomers,
      activeCustomers,
      inactiveCustomers,
      activeRate:
        totalCustomers > 0 ? Math.round((activeCustomers / totalCustomers) * 1000) / 10 : 0,
      churnRate:
        totalCustomers > 0 ? Math.round((inactiveCustomers / totalCustomers) * 1000) / 10 : 0,
      activeDays,
    };
  },

  async tierDistribution() {
    const tierSnap = await customerTiers()
      .where('isActive', '==', true)
      .orderBy('sortOrder', 'asc')
      .get();
    const customerSnap = await customers().get();
    const counts = new Map<string | null, number>();
    for (const d of customerSnap.docs) {
      const data = d.data() as { tierId: string | null };
      counts.set(data.tierId, (counts.get(data.tierId) ?? 0) + 1);
    }
    const total = customerSnap.size;
    const result = tierSnap.docs.map((t) => {
      const data = t.data() as { name: string; color: string };
      const count = counts.get(t.id) ?? 0;
      return {
        tierName: data.name,
        tierColor: data.color,
        count,
        percentage: total > 0 ? Math.round((count / total) * 1000) / 10 : 0,
      };
    });
    const noTierCount = counts.get(null) ?? 0;
    if (noTierCount > 0) {
      result.push({
        tierName: 'No Tier',
        tierColor: '#9CA3AF',
        count: noTierCount,
        percentage: total > 0 ? Math.round((noTierCount / total) * 1000) / 10 : 0,
      });
    }
    return result;
  },

  async cashierSales(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const docs = await loadSalesInRange(start, end);

    const byCashier = new Map<
      string,
      {
        userName: string;
        revenueCents: number;
        txnCount: number;
        sumOrderCents: number;
        voidCount: number;
      }
    >();
    for (const d of docs) {
      const data = d.data() as SaleDoc;
      const name = data.userName ?? 'Unknown';
      const acc = byCashier.get(data.userId) ?? {
        userName: name,
        revenueCents: 0,
        txnCount: 0,
        sumOrderCents: 0,
        voidCount: 0,
      };
      if (data.isVoided) {
        acc.voidCount++;
      } else {
        acc.revenueCents += data.totalCents;
        acc.txnCount++;
        acc.sumOrderCents += data.totalCents;
      }
      byCashier.set(data.userId, acc);
    }
    return Array.from(byCashier.values())
      .sort((a, b) => b.revenueCents - a.revenueCents)
      .map((r) => ({
        userName: r.userName,
        revenue: fromCents(r.revenueCents),
        transactionCount: r.txnCount,
        avgTransaction:
          r.txnCount > 0 ? fromCents(Math.round(r.sumOrderCents / r.txnCount)) : 0,
        voidCount: r.voidCount,
      }));
  },

  async sessionReconciliation(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const snap = await (
      await applyBranchFilter(
        sessions()
          .where('openedAt', '>=', Timestamp.fromDate(start))
          .where('openedAt', '<=', Timestamp.fromDate(end))
      )
    )
      .orderBy('openedAt', 'desc')
      .get();
    return Promise.all(
      snap.docs.map(async (d) => {
        const data = d.data() as {
          sessionNumber: string;
          openedById: string;
          closedById: string | null;
          totalSalesCents: number;
          totalTransactions: number;
          openingCashCents: number;
          closingCashCents: number | null;
          expectedCashCents: number | null;
          cashDifferenceCents: number | null;
          status: string;
          openedAt: Timestamp;
          closedAt: Timestamp | null;
        };
        const [openedBy, closedBy] = await Promise.all([
          users().doc(data.openedById).get().then((s) => (s.exists ? (s.data() as { name: string }).name : 'Unknown')),
          data.closedById
            ? users().doc(data.closedById).get().then((s) => (s.exists ? (s.data() as { name: string }).name : null))
            : Promise.resolve(null),
        ]);
        return {
          id: d.id,
          sessionNumber: data.sessionNumber,
          openedBy,
          closedBy,
          totalSales: fromCents(data.totalSalesCents),
          totalTransactions: data.totalTransactions,
          openingCash: fromCents(data.openingCashCents),
          closingCash: data.closingCashCents !== null ? fromCents(data.closingCashCents) : null,
          expectedCash: data.expectedCashCents !== null ? fromCents(data.expectedCashCents) : null,
          cashDifference:
            data.cashDifferenceCents !== null ? fromCents(data.cashDifferenceCents) : null,
          status: data.status,
          openedAt: data.openedAt.toDate(),
          closedAt: data.closedAt?.toDate() ?? null,
        };
      })
    );
  },

  /**
   * Full shift / Z-report for one POS session. Scopes sales by `sessionId`
   * (NOT a date window), so a shift that crosses midnight is reported as one
   * unit. Single-equality query → automatic index, no composite index needed.
   */
  async sessionReport(sessionId: string) {
    const doc = await sessions().doc(sessionId).get();
    if (!doc.exists) throw new AppError(404, 'Session not found');
    const data = doc.data() as SessionReportDoc;
    // Per-record branch authorization (no-op when multi-branch is OFF; 403 on
    // cross-branch). The sales query itself needs no branch filter because a
    // session belongs to exactly one branch.
    await branchService.assertCanAccessBranch(data.branchId ?? null);

    const saleDocs = (await sales().where('sessionId', '==', sessionId).get()).docs;
    const items = await loadItemsForSales(saleDocs);

    // Hydrate products once; derive the two map shapes the aggregations need.
    const productIds = Array.from(new Set(items.map((i) => i.item.productId)));
    const productSnaps =
      productIds.length > 0
        ? await products().firestore.getAll(...productIds.map((id) => products().doc(id)))
        : [];
    const catMap = new Map<string, { categoryName: string | null; categoryColor: string | null }>();
    const prodMap = new Map<
      string,
      { name: string; sku: string | null; categoryName: string | null; costPriceCents: number }
    >();
    productSnaps.forEach((s) => {
      if (!s.exists) return;
      const p = s.data() as {
        name: string;
        sku: string | null;
        categoryName: string | null;
        categoryColor: string | null;
        costPriceCents: number;
      };
      catMap.set(s.id, { categoryName: p.categoryName, categoryColor: p.categoryColor });
      prodMap.set(s.id, {
        name: p.name,
        sku: p.sku,
        categoryName: p.categoryName,
        costPriceCents: p.costPriceCents,
      });
    });

    return {
      session: shapeSessionForReport(doc.id, data),
      summary: aggregateSummary(saleDocs),
      topProducts: aggregateByProduct(items, prodMap, 'revenue', 'desc', 10),
      byCategory: aggregateByCategory(items, catMap),
      paymentMethods: aggregatePaymentSummary(saleDocs),
    };
  },

  async wasteReport(
    startDate: string | undefined,
    endDate: string | undefined,
    kitchenId?: string
  ) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    let q: FirebaseFirestore.Query = wasteLogs()
      .where('loggedAt', '>=', Timestamp.fromDate(start))
      .where('loggedAt', '<=', Timestamp.fromDate(end));
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    const snap = await q.get();
    let totalCostCents = 0;
    const byReason = new Map<string, { reason: string; totalCostCents: number; count: number }>();
    const byIngredient = new Map<string, { name: string; totalCostCents: number; count: number }>();
    const trendMap = new Map<string, { totalCostCents: number; count: number }>();
    for (const d of snap.docs) {
      const data = d.data() as {
        reason: string;
        ingredientId: string | null;
        ingredientName: string | null;
        estimatedCostCents: number;
        loggedAt: Timestamp;
      };
      totalCostCents += data.estimatedCostCents;
      const r = byReason.get(data.reason) ?? { reason: data.reason, totalCostCents: 0, count: 0 };
      r.totalCostCents += data.estimatedCostCents;
      r.count++;
      byReason.set(data.reason, r);
      const iname = data.ingredientName ?? 'Unknown';
      const i = byIngredient.get(iname) ?? { name: iname, totalCostCents: 0, count: 0 };
      i.totalCostCents += data.estimatedCostCents;
      i.count++;
      byIngredient.set(iname, i);
      const period = data.loggedAt.toDate().toISOString().split('T')[0];
      const t = trendMap.get(period) ?? { totalCostCents: 0, count: 0 };
      t.totalCostCents += data.estimatedCostCents;
      t.count++;
      trendMap.set(period, t);
    }
    return {
      totalCost: fromCents(totalCostCents),
      totalLogs: snap.size,
      byReason: Array.from(byReason.values()).map((r) => ({
        reason: r.reason,
        totalCost: fromCents(r.totalCostCents),
        count: r.count,
      })),
      byIngredient: Array.from(byIngredient.values())
        .sort((a, b) => b.totalCostCents - a.totalCostCents)
        .map((r) => ({
          ingredientName: r.name,
          totalCost: fromCents(r.totalCostCents),
          count: r.count,
        })),
      trend: Array.from(trendMap.entries())
        .sort((a, b) => a[0].localeCompare(b[0]))
        .map(([period, v]) => ({
          period,
          totalCost: fromCents(v.totalCostCents),
          count: v.count,
        })),
    };
  },

  async foodCost(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);
    const saleDocs = await loadSalesInRange(start, end);
    let totalSalesCents = 0;
    for (const d of saleDocs) {
      const data = d.data() as SaleDoc;
      if (!data.isVoided) totalSalesCents += data.totalCents;
    }
    const items = await loadItemsForSales(saleDocs);

    // Map productId → recipe (productId is unique on recipe).
    const productIds = Array.from(new Set(items.map((i) => i.item.productId)));
    const recipesByProduct = new Map<
      string,
      Array<{
        ingredientId: string;
        unit: string;
        unitCostCents: number;
        quantity: number;
      }>
    >();
    for (let i = 0; i < productIds.length; i += 30) {
      const slice = productIds.slice(i, i + 30);
      const snap = await recipes().where('productId', 'in', slice).get();
      for (const rd of snap.docs) {
        const data = rd.data() as {
          productId: string;
          yield?: number;
          ingredients: Array<{
            ingredientId: string | null;
            unit: string;
            unitCostCents: number;
            quantity: number;
          }>;
        };
        // Recipe lines describe one batch of `yield` portions; normalize to
        // per-portion so the per-sold-item math below stays simple.
        const perPortion = 1 / ((data.yield ?? 0) > 0 ? data.yield! : 1);
        const list = data.ingredients
          .filter((ing) => ing.ingredientId)
          .map((ing) => ({
            ingredientId: ing.ingredientId!,
            unit: ing.unit,
            unitCostCents: ing.unitCostCents,
            quantity: ing.quantity * perPortion,
          }));
        recipesByProduct.set(data.productId, list);
      }
    }

    // Resolve ingredient names.
    const allIngredientIds = Array.from(
      new Set(
        Array.from(recipesByProduct.values())
          .flat()
          .map((r) => r.ingredientId)
      )
    );
    const ingredientMap = new Map<string, { name: string; unit: string }>();
    if (allIngredientIds.length > 0) {
      const snaps = await ingredients().firestore.getAll(
        ...allIngredientIds.map((id) => ingredients().doc(id))
      );
      snaps.forEach((s) => {
        if (s.exists) {
          const data = s.data() as { name: string; unit: string };
          ingredientMap.set(s.id, data);
        }
      });
    }

    const byIngredient = new Map<
      string,
      {
        ingredientName: string;
        unit: string;
        totalCostCents: number;
        usageQuantity: number;
      }
    >();
    let totalIngredientCostCents = 0;
    for (const { item } of items) {
      const recipe = recipesByProduct.get(item.productId);
      if (!recipe) continue;
      for (const ing of recipe) {
        const itemCostCents = ing.unitCostCents * ing.quantity * item.quantity;
        const usageQty = ing.quantity * item.quantity;
        totalIngredientCostCents += itemCostCents;
        const meta = ingredientMap.get(ing.ingredientId);
        const name = meta?.name ?? 'Unknown';
        const acc = byIngredient.get(name) ?? {
          ingredientName: name,
          unit: meta?.unit ?? ing.unit,
          totalCostCents: 0,
          usageQuantity: 0,
        };
        acc.totalCostCents += itemCostCents;
        acc.usageQuantity += usageQty;
        byIngredient.set(name, acc);
      }
    }

    return {
      totalIngredientCost: fromCents(totalIngredientCostCents),
      totalSalesRevenue: fromCents(totalSalesCents),
      foodCostPercent:
        totalSalesCents > 0
          ? Math.round((totalIngredientCostCents / totalSalesCents) * 1000) / 10
          : 0,
      byIngredient: Array.from(byIngredient.values())
        .sort((a, b) => b.totalCostCents - a.totalCostCents)
        .map((v) => ({
          ingredientName: v.ingredientName,
          unit: v.unit,
          totalCost: fromCents(v.totalCostCents),
          usageQuantity: v.usageQuantity,
        })),
    };
  },

  /**
   * Cross-branch comparison: revenue / orders / average-order / voids per branch
   * over the date window, side by side. Tenant-wide scan grouped by branchId in
   * memory (single query, not N). Requires branches.view_all (enforced by the
   * route). Un-stamped/legacy sales fall under the default "Main" branch.
   */
  async branchComparison(startDate: string | undefined, endDate: string | undefined) {
    const start = parseDate(startDate, defaultStart);
    const end = parseDate(endDate, defaultEnd);

    const branches = await branchService.list({ includeInactive: true });
    const nameById = new Map(branches.map((b) => [b.id, b]));

    // Tenant-wide (NOT the auto-scoped loader) so every branch is included.
    const snap = await sales()
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .where('createdAt', '<=', Timestamp.fromDate(end))
      .get();

    const acc = new Map<
      string,
      { revenueCents: number; orders: number; voids: number }
    >();
    for (const doc of snap.docs) {
      const data = doc.data() as SaleDoc & { branchId?: string };
      const branchId = data.branchId || 'main';
      const row = acc.get(branchId) ?? { revenueCents: 0, orders: 0, voids: 0 };
      if (data.isVoided) {
        row.voids += 1;
      } else {
        row.revenueCents += data.totalCents;
        row.orders += 1;
      }
      acc.set(branchId, row);
    }

    const rows = Array.from(acc.entries()).map(([branchId, v]) => ({
      branchId,
      branchName: nameById.get(branchId)?.name ?? 'Main Branch',
      branchCode: nameById.get(branchId)?.code ?? 'MAIN',
      revenue: fromCents(v.revenueCents),
      orders: v.orders,
      avgOrder: v.orders ? fromCents(Math.round(v.revenueCents / v.orders)) : 0,
      voids: v.voids,
    }));
    rows.sort((a, b) => b.revenue - a.revenue);
    return { startDate: start.toISOString(), endDate: end.toISOString(), rows };
  },
};
