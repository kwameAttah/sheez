import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { ReconciliationStatus } from '../constants/enums.js';
import { getTenantRoot, getBranchId } from '../lib/tenant-context.js';
import { branchService } from './branch.service.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateDailyCashInput {
  recordDate: string;
  openingCash: number;
}

export interface ReconcileDailyCashInput {
  actualCash: number;
  notes?: string;
  userId: string;
}

export interface DailyCashListParams {
  status?: ReconciliationStatus;
  startDate?: string;
  endDate?: string;
  page?: number;
  limit?: number;
}

interface DailyCashDoc {
  recordDate: Timestamp;
  recordDateKey: string; // YYYYMMDD
  openingCashCents: number;
  posSalesCents: number;
  deliverySalesCents: number;
  totalIncomeCents: number;
  totalExpensesCents: number;
  expectedCashCents: number;
  actualCashCents: number | null;
  varianceCents: number | null;
  status: ReconciliationStatus;
  notes: string | null;
  reconciledById: string | null;
  reconciledAt: Timestamp | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function records() {
  return getTenantRoot().collection('daily_cash_records');
}
function sales() {
  return getTenantRoot().collection('sales');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}
function financeTransactions() {
  return getTenantRoot().collection('finance_transactions');
}
function users() {
  return getTenantRoot().collection('users');
}

function dateKey(d: Date) {
  return d.toISOString().split('T')[0].replace(/-/g, '');
}

/**
 * Daily-cash records are one-per-day, which collides across branches. The doc
 * id becomes `${branchId}__${dateKey}` when multi-branch is enabled, while
 * single-branch tenants keep the legacy date-only id (zero friction). Returns
 * the active branch id, or null when multi-branch is off.
 */
async function activeBranchScope(): Promise<string | null> {
  return branchService.resolveReportBranch();
}

async function recordKey(date: Date): Promise<string> {
  const branchId = await activeBranchScope();
  const dk = dateKey(date);
  return branchId ? `${branchId}__${dk}` : dk;
}

function startOfDay(date: Date) {
  const d = new Date(date);
  d.setHours(0, 0, 0, 0);
  return d;
}

function endOfDay(date: Date) {
  const d = new Date(date);
  d.setHours(23, 59, 59, 999);
  return d;
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

function toDto(
  data: DailyCashDoc,
  reconciledBy: { id: string; name: string } | null
) {
  return {
    id: data.recordDateKey,
    recordDate: data.recordDate.toDate(),
    openingCash: fromCents(data.openingCashCents),
    posSales: fromCents(data.posSalesCents),
    deliverySales: fromCents(data.deliverySalesCents),
    totalIncome: fromCents(data.totalIncomeCents),
    totalExpenses: fromCents(data.totalExpensesCents),
    expectedCash: fromCents(data.expectedCashCents),
    actualCash: data.actualCashCents !== null ? fromCents(data.actualCashCents) : null,
    variance: data.varianceCents !== null ? fromCents(data.varianceCents) : null,
    status: data.status,
    notes: data.notes,
    reconciledById: data.reconciledById,
    reconciledBy,
    reconciledAt: data.reconciledAt?.toDate() ?? null,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function calculateDayTotals(date: Date) {
  const start = Timestamp.fromDate(startOfDay(date));
  const end = Timestamp.fromDate(endOfDay(date));

  const [posSnap, deliverySnap, expensesSnap] = await Promise.all([
    sales()
      .where('createdAt', '>=', start)
      .where('createdAt', '<=', end)
      .where('paymentMethod', '==', 'CASH')
      .where('paymentStatus', '==', 'COMPLETED')
      .where('isVoided', '==', false)
      .get(),
    deliveryOrders()
      .where('deliveredAt', '>=', start)
      .where('deliveredAt', '<=', end)
      .where('paymentMethod', '==', 'CASH')
      .where('paymentStatus', '==', 'COMPLETED')
      .get(),
    financeTransactions()
      .where('transactionDate', '>=', start)
      .where('transactionDate', '<=', end)
      .where('type', '==', 'EXPENSE')
      .where('paymentMethod', '==', 'CASH')
      .where('isPaid', '==', true)
      .get(),
  ]);

  // When multi-branch is on, count only the active branch's cash. One day's
  // data is tiny, so filtering in memory avoids a fan-out of new composite
  // indexes for these already heavily-filtered queries.
  const branchScope = await activeBranchScope();
  const inScope = (data: { branchId?: string }) => !branchScope || data.branchId === branchScope;

  let posSalesCents = 0;
  for (const d of posSnap.docs) {
    const data = d.data() as { totalCents?: number; branchId?: string };
    if (!inScope(data)) continue;
    posSalesCents += data.totalCents ?? 0;
  }
  let deliverySalesCents = 0;
  for (const d of deliverySnap.docs) {
    const data = d.data() as { totalCents?: number; settledSaleId?: string | null; branchId?: string };
    if (!inScope(data)) continue;
    // Orders settled at the POS are already counted as a CASH sale above —
    // skip them here so the day's cash total isn't doubled.
    if (data.settledSaleId) continue;
    deliverySalesCents += data.totalCents ?? 0;
  }
  let totalExpensesCents = 0;
  for (const d of expensesSnap.docs) {
    const data = d.data() as { amountCents?: number; branchId?: string };
    if (!inScope(data)) continue;
    totalExpensesCents += data.amountCents ?? 0;
  }

  return { posSalesCents, deliverySalesCents, totalExpensesCents };
}

export const dailyCashService = {
  async list(params: DailyCashListParams = {}) {
    const { status, startDate, endDate, page = 1, limit = 30 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = records();
    const branchScope = await activeBranchScope();
    if (branchScope) q = q.where('branchId', '==', branchScope);
    if (status) q = q.where('status', '==', status);
    if (startDate) q = q.where('recordDate', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('recordDate', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('recordDate', 'desc').offset(skip).limit(limit).get();
    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as DailyCashDoc;
        const user = await userSnapshot(data.reconciledById);
        return toDto(data, user);
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getByDate(date: string) {
    const d = startOfDay(new Date(date));
    const ref = records().doc(await recordKey(d));
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Daily cash record not found');
    const data = snap.data() as DailyCashDoc;
    const user = await userSnapshot(data.reconciledById);
    return toDto(data, user);
  },

  async create(input: CreateDailyCashInput) {
    const d = startOfDay(new Date(input.recordDate));
    const ref = records().doc(await recordKey(d));
    const existing = await ref.get();
    if (existing.exists) throw new AppError(409, 'Record for this date already exists');

    const openingCashCents = toCents(input.openingCash);
    const now = FieldValue.serverTimestamp();
    await ref.set({
      recordDate: Timestamp.fromDate(d),
      recordDateKey: dateKey(d),
      branchId: getBranchId(),
      openingCashCents,
      posSalesCents: 0,
      deliverySalesCents: 0,
      totalIncomeCents: 0,
      totalExpensesCents: 0,
      expectedCashCents: openingCashCents,
      actualCashCents: null,
      varianceCents: null,
      status: 'PENDING' as ReconciliationStatus,
      notes: null,
      reconciledById: null,
      reconciledAt: null,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(after.data() as DailyCashDoc, null);
  },

  async calculateTotals(recordDate: Date) {
    const totals = await calculateDayTotals(recordDate);
    return {
      posSales: fromCents(totals.posSalesCents),
      deliverySales: fromCents(totals.deliverySalesCents),
      totalExpenses: fromCents(totals.totalExpensesCents),
    };
  },

  async updateTotals(date: string) {
    const d = startOfDay(new Date(date));
    const ref = records().doc(await recordKey(d));
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Daily cash record not found');
    const cur = snap.data() as DailyCashDoc;

    const totals = await calculateDayTotals(d);
    const totalIncomeCents = totals.posSalesCents + totals.deliverySalesCents;
    const expectedCashCents = cur.openingCashCents + totalIncomeCents - totals.totalExpensesCents;

    await ref.update({
      posSalesCents: totals.posSalesCents,
      deliverySalesCents: totals.deliverySalesCents,
      totalIncomeCents,
      totalExpensesCents: totals.totalExpensesCents,
      expectedCashCents,
      updatedAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(after.data() as DailyCashDoc, await userSnapshot(cur.reconciledById));
  },

  async reconcile(date: string, input: ReconcileDailyCashInput) {
    const d = startOfDay(new Date(date));
    const ref = records().doc(await recordKey(d));
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Daily cash record not found');

    await this.updateTotals(date);
    const updatedSnap = await ref.get();
    const cur = updatedSnap.data() as DailyCashDoc;

    const actualCashCents = toCents(input.actualCash);
    const varianceCents = actualCashCents - cur.expectedCashCents;
    const status: ReconciliationStatus =
      Math.abs(varianceCents) < 100 ? 'BALANCED' : 'VARIANCE';

    await ref.update({
      actualCashCents,
      varianceCents,
      status,
      notes: input.notes ?? null,
      reconciledById: input.userId,
      reconciledAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(after.data() as DailyCashDoc, await userSnapshot(input.userId));
  },

  async getTodayRecord() {
    const today = startOfDay(new Date());
    const todayRef = records().doc(await recordKey(today));
    const todaySnap = await todayRef.get();

    if (!todaySnap.exists) {
      // Carry yesterday's actualCash forward as today's openingCash (same branch).
      const yesterday = new Date(today);
      yesterday.setDate(yesterday.getDate() - 1);
      const yesterdaySnap = await records().doc(await recordKey(yesterday)).get();
      let openingCashCents = 0;
      if (yesterdaySnap.exists) {
        const ydata = yesterdaySnap.data() as DailyCashDoc;
        openingCashCents = ydata.actualCashCents ?? 0;
      }
      const now = FieldValue.serverTimestamp();
      await todayRef.set({
        recordDate: Timestamp.fromDate(today),
        recordDateKey: dateKey(today),
        branchId: getBranchId(),
        openingCashCents,
        posSalesCents: 0,
        deliverySalesCents: 0,
        totalIncomeCents: 0,
        totalExpensesCents: 0,
        expectedCashCents: openingCashCents,
        actualCashCents: null,
        varianceCents: null,
        status: 'PENDING' as ReconciliationStatus,
        notes: null,
        reconciledById: null,
        reconciledAt: null,
        createdAt: now,
        updatedAt: now,
      });
    }

    return this.updateTotals(today.toISOString().split('T')[0]);
  },
};
