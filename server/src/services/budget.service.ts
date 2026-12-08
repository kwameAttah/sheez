import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { BudgetPeriod } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateBudgetInput {
  categoryId: string;
  period: BudgetPeriod;
  periodStart: string;
  periodEnd: string;
  budgetAmount: number;
  notes?: string;
  userId: string;
}

export interface UpdateBudgetInput {
  budgetAmount?: number;
  notes?: string | null;
}

export interface BudgetListParams {
  categoryId?: string;
  period?: BudgetPeriod;
  startDate?: string;
  endDate?: string;
  page?: number;
  limit?: number;
}

interface BudgetDoc {
  categoryId: string;
  period: BudgetPeriod;
  periodStart: Timestamp;
  periodEnd: Timestamp;
  budgetAmountCents: number;
  actualAmountCents: number;
  varianceCents: number;
  variancePercent: number;
  notes: string | null;
  createdById: string;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function budgets() {
  return getTenantRoot().collection('budgets');
}

function financeCategories() {
  return getTenantRoot().collection('finance_categories');
}

function financeTransactions() {
  return getTenantRoot().collection('finance_transactions');
}

function users() {
  return getTenantRoot().collection('users');
}

function budgetId(categoryId: string, periodStart: Date) {
  return `${categoryId}__${periodStart.toISOString().split('T')[0]}`;
}

async function categorySnapshot(categoryId: string) {
  const doc = await financeCategories().doc(categoryId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { name: string; type: string };
  return { id: doc.id, name: data.name, type: data.type };
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { name: string };
  return { id: doc.id, name: data.name };
}

function toDto(
  id: string,
  data: BudgetDoc,
  category: { id: string; name: string; type: string } | null,
  createdBy: { id: string; name: string } | null
) {
  return {
    id,
    categoryId: data.categoryId,
    period: data.period,
    periodStart: data.periodStart.toDate(),
    periodEnd: data.periodEnd.toDate(),
    budgetAmount: fromCents(data.budgetAmountCents),
    actualAmount: fromCents(data.actualAmountCents),
    variance: fromCents(data.varianceCents),
    variancePercent: data.variancePercent,
    notes: data.notes,
    createdById: data.createdById,
    createdBy,
    category,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

export const budgetService = {
  async list(params: BudgetListParams = {}) {
    const { categoryId, period, startDate, endDate, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = budgets();
    if (categoryId) q = q.where('categoryId', '==', categoryId);
    if (period) q = q.where('period', '==', period);
    if (startDate) q = q.where('periodStart', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('periodStart', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('periodStart', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as BudgetDoc;
        const [cat, user] = await Promise.all([
          categorySnapshot(data.categoryId),
          userSnapshot(data.createdById),
        ]);
        return toDto(d.id, data, cat, user);
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await budgets().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Budget not found');
    const data = doc.data() as BudgetDoc;
    const [cat, user] = await Promise.all([
      categorySnapshot(data.categoryId),
      userSnapshot(data.createdById),
    ]);
    return toDto(doc.id, data, cat, user);
  },

  async create(input: CreateBudgetInput) {
    const cat = await categorySnapshot(input.categoryId);
    if (!cat) throw new AppError(404, 'Category not found');

    const periodStart = new Date(input.periodStart);
    const periodEnd = new Date(input.periodEnd);
    const id = budgetId(input.categoryId, periodStart);
    const ref = budgets().doc(id);
    const existing = await ref.get();
    if (existing.exists) {
      throw new AppError(409, 'Budget for this category and period already exists');
    }

    const now = FieldValue.serverTimestamp();
    const budgetAmountCents = toCents(input.budgetAmount);
    await ref.set({
      categoryId: input.categoryId,
      period: input.period,
      periodStart: Timestamp.fromDate(periodStart),
      periodEnd: Timestamp.fromDate(periodEnd),
      budgetAmountCents,
      actualAmountCents: 0,
      varianceCents: budgetAmountCents,
      variancePercent: 0,
      notes: input.notes ?? null,
      createdById: input.userId,
      createdAt: now,
      updatedAt: now,
    });

    const after = await ref.get();
    const user = await userSnapshot(input.userId);
    return toDto(ref.id, after.data() as BudgetDoc, cat, user);
  },

  async update(id: string, input: UpdateBudgetInput) {
    const ref = budgets().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Budget not found');
    const cur = existing.data() as BudgetDoc;

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.budgetAmount !== undefined) {
      const budgetAmountCents = toCents(input.budgetAmount);
      patch.budgetAmountCents = budgetAmountCents;
      patch.varianceCents = budgetAmountCents - cur.actualAmountCents;
      patch.variancePercent =
        budgetAmountCents > 0
          ? ((budgetAmountCents - cur.actualAmountCents) / budgetAmountCents) * 100
          : 0;
    }
    if (input.notes !== undefined) patch.notes = input.notes ?? null;

    await ref.update(patch);
    const after = await ref.get();
    const data = after.data() as BudgetDoc;
    const [cat, user] = await Promise.all([
      categorySnapshot(data.categoryId),
      userSnapshot(data.createdById),
    ]);
    return toDto(ref.id, data, cat, user);
  },

  async delete(id: string) {
    const ref = budgets().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Budget not found');
    await ref.delete();
    return { message: 'Budget deleted' };
  },

  /**
   * Recompute actuals from finance transactions in this budget's window.
   * Works correctly today against an empty `finance_transactions` collection
   * (returns 0); will produce real numbers once finance-transaction.service is
   * Firestore-backed and ETL has populated rows.
   */
  async updateActuals(budgetId: string) {
    const ref = budgets().doc(budgetId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Budget not found');
    const data = doc.data() as BudgetDoc;

    const txSnap = await financeTransactions()
      .where('categoryId', '==', data.categoryId)
      .where('transactionDate', '>=', data.periodStart)
      .where('transactionDate', '<=', data.periodEnd)
      .get();

    let actualAmountCents = 0;
    for (const t of txSnap.docs) {
      const tdata = t.data() as { amountCents?: number };
      actualAmountCents += tdata.amountCents ?? 0;
    }

    const varianceCents = data.budgetAmountCents - actualAmountCents;
    const variancePercent =
      data.budgetAmountCents > 0 ? (varianceCents / data.budgetAmountCents) * 100 : 0;

    await ref.update({
      actualAmountCents,
      varianceCents,
      variancePercent,
      updatedAt: FieldValue.serverTimestamp(),
    });

    const after = await ref.get();
    const afterData = after.data() as BudgetDoc;
    const cat = await categorySnapshot(afterData.categoryId);
    const user = await userSnapshot(afterData.createdById);
    return toDto(ref.id, afterData, cat, user);
  },

  async updateAllActualsForPeriod(periodStart: string, periodEnd: string) {
    const snap = await budgets()
      .where('periodStart', '==', Timestamp.fromDate(new Date(periodStart)))
      .where('periodEnd', '==', Timestamp.fromDate(new Date(periodEnd)))
      .get();
    return Promise.all(snap.docs.map((d) => this.updateActuals(d.id)));
  },

  async getBudgetVsActual(periodStart: string, periodEnd: string) {
    const snap = await budgets()
      .where('periodStart', '==', Timestamp.fromDate(new Date(periodStart)))
      .where('periodEnd', '==', Timestamp.fromDate(new Date(periodEnd)))
      .get();

    const updated = await Promise.all(snap.docs.map((d) => this.updateActuals(d.id)));
    updated.sort((a, b) => (a.category?.name ?? '').localeCompare(b.category?.name ?? ''));

    const totals = updated.reduce(
      (acc, b) => {
        acc.totalBudget += b.budgetAmount;
        acc.totalActual += b.actualAmount;
        return acc;
      },
      { totalBudget: 0, totalActual: 0 }
    );

    return {
      budgets: updated,
      totals: {
        ...totals,
        variance: totals.totalBudget - totals.totalActual,
        variancePercent:
          totals.totalBudget > 0
            ? ((totals.totalBudget - totals.totalActual) / totals.totalBudget) * 100
            : 0,
      },
    };
  },
};
