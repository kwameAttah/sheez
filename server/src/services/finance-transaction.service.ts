import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { TransactionType, PaymentMethod } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { ledgerAutoPostService } from './accounting/ledger-autopost.service.js';

export interface CreateTransactionInput {
  type: TransactionType;
  categoryId: string;
  amount: number;
  description: string;
  notes?: string;
  vendor?: string;
  invoiceNumber?: string;
  paymentMethod?: PaymentMethod;
  isPaid?: boolean;
  transactionDate?: string;
  userId: string;
}

export interface UpdateTransactionInput {
  categoryId?: string;
  amount?: number;
  description?: string;
  notes?: string | null;
  vendor?: string | null;
  invoiceNumber?: string | null;
  paymentMethod?: PaymentMethod;
  isPaid?: boolean;
  paidAt?: string | null;
  transactionDate?: string;
}

export interface TransactionListParams {
  type?: TransactionType;
  categoryId?: string;
  startDate?: string;
  endDate?: string;
  isPaid?: boolean;
  page?: number;
  limit?: number;
}

interface FinanceTransactionDoc {
  transactionNumber: string;
  type: TransactionType;
  categoryId: string;
  amountCents: number;
  description: string;
  notes: string | null;
  vendor: string | null;
  invoiceNumber: string | null;
  paymentMethod: PaymentMethod;
  isPaid: boolean;
  paidAt: Timestamp | null;
  transactionDate: Timestamp;
  userId: string;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface TransactionCounterDoc {
  date: string; // YYYYMMDD
  lastSeq: number;
  updatedAt: Timestamp;
}

function transactions() {
  return getTenantRoot().collection('finance_transactions');
}

function categories() {
  return getTenantRoot().collection('finance_categories');
}

function users() {
  return getTenantRoot().collection('users');
}

function counterRef() {
  return getTenantRoot().collection('counters').doc('finance_transactions');
}

/**
 * Generate the next transaction number atomically — replaces the Prisma
 * `findFirst({ orderBy: ... })` scan with a counter doc.
 */
async function nextTransactionNumber(): Promise<string> {
  const today = new Date();
  const date = today.toISOString().split('T')[0].replace(/-/g, '');
  const ref = counterRef();
  const seq = await ref.firestore.runTransaction(async (t) => {
    const snap = await t.get(ref);
    let next = 1;
    if (snap.exists) {
      const data = snap.data() as TransactionCounterDoc;
      next = data.date === date ? data.lastSeq + 1 : 1;
    }
    t.set(ref, {
      date,
      lastSeq: next,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return next;
  });
  return `TXN-${date}-${seq.toString().padStart(4, '0')}`;
}

async function categorySnapshot(categoryId: string) {
  const doc = await categories().doc(categoryId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { name: string; type: TransactionType };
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
  data: FinanceTransactionDoc,
  category: { id: string; name: string; type: TransactionType } | null,
  user: { id: string; name: string } | null
) {
  return {
    id,
    transactionNumber: data.transactionNumber,
    type: data.type,
    categoryId: data.categoryId,
    amount: fromCents(data.amountCents),
    description: data.description,
    notes: data.notes,
    vendor: data.vendor,
    invoiceNumber: data.invoiceNumber,
    paymentMethod: data.paymentMethod,
    isPaid: data.isPaid,
    paidAt: data.paidAt?.toDate() ?? null,
    transactionDate: data.transactionDate.toDate(),
    userId: data.userId,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    category,
    user,
  };
}

export const financeTransactionService = {
  async list(params: TransactionListParams = {}) {
    const { type, categoryId, startDate, endDate, isPaid, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = transactions();
    if (type) q = q.where('type', '==', type);
    if (categoryId) q = q.where('categoryId', '==', categoryId);
    if (isPaid !== undefined) q = q.where('isPaid', '==', isPaid);
    if (startDate) q = q.where('transactionDate', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('transactionDate', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('transactionDate', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as FinanceTransactionDoc;
        const [cat, user] = await Promise.all([
          categorySnapshot(data.categoryId),
          userSnapshot(data.userId),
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
    const doc = await transactions().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Transaction not found');
    const data = doc.data() as FinanceTransactionDoc;
    const [cat, user] = await Promise.all([
      categorySnapshot(data.categoryId),
      userSnapshot(data.userId),
    ]);
    return toDto(doc.id, data, cat, user);
  },

  async create(input: CreateTransactionInput) {
    const cat = await categorySnapshot(input.categoryId);
    if (!cat) throw new AppError(404, 'Category not found');
    if (cat.type !== input.type) {
      throw new AppError(400, 'Category type does not match transaction type');
    }

    const transactionNumber = await nextTransactionNumber();
    const ref = transactions().doc();
    const now = FieldValue.serverTimestamp();
    const isPaid = input.isPaid ?? true;
    await ref.set({
      transactionNumber,
      type: input.type,
      categoryId: input.categoryId,
      amountCents: toCents(input.amount),
      description: input.description,
      notes: input.notes ?? null,
      vendor: input.vendor ?? null,
      invoiceNumber: input.invoiceNumber ?? null,
      paymentMethod: input.paymentMethod ?? 'CASH',
      isPaid,
      paidAt: isPaid ? Timestamp.now() : null,
      transactionDate: input.transactionDate
        ? Timestamp.fromDate(new Date(input.transactionDate))
        : Timestamp.now(),
      userId: input.userId,
      createdAt: now,
      updatedAt: now,
    });

    const after = await ref.get();
    const data = after.data() as FinanceTransactionDoc;
    const user = await userSnapshot(data.userId);
    return toDto(ref.id, data, cat, user);
  },

  async update(id: string, input: UpdateTransactionInput) {
    const ref = transactions().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Transaction not found');
    const cur = existing.data() as FinanceTransactionDoc;

    if (input.categoryId) {
      const cat = await categorySnapshot(input.categoryId);
      if (!cat) throw new AppError(404, 'Category not found');
      if (cat.type !== cur.type) {
        throw new AppError(400, 'Category type does not match transaction type');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.categoryId !== undefined) patch.categoryId = input.categoryId;
    if (input.amount !== undefined) patch.amountCents = toCents(input.amount);
    if (input.description !== undefined) patch.description = input.description;
    if (input.notes !== undefined) patch.notes = input.notes ?? null;
    if (input.vendor !== undefined) patch.vendor = input.vendor ?? null;
    if (input.invoiceNumber !== undefined) patch.invoiceNumber = input.invoiceNumber ?? null;
    if (input.paymentMethod !== undefined) patch.paymentMethod = input.paymentMethod;
    if (input.isPaid !== undefined) patch.isPaid = input.isPaid;
    if (input.paidAt !== undefined) {
      patch.paidAt = input.paidAt ? Timestamp.fromDate(new Date(input.paidAt)) : null;
    }
    if (input.transactionDate !== undefined) {
      patch.transactionDate = Timestamp.fromDate(new Date(input.transactionDate));
    }

    await ref.update(patch);
    const after = await ref.get();
    const data = after.data() as FinanceTransactionDoc;
    const [cat, user] = await Promise.all([
      categorySnapshot(data.categoryId),
      userSnapshot(data.userId),
    ]);
    return toDto(ref.id, data, cat, user);
  },

  async delete(id: string, actor?: { id: string; name: string }) {
    const ref = transactions().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Transaction not found');
    await ref.delete();
    // Finance accounting: a hard delete leaves nothing for the ledger sweep to
    // find, so reverse whatever this entry posted now. A no-op (one cached flag
    // read) unless the tenant has the `finance_accounting` feature on and its
    // books set up; never throws — the delete has already happened.
    await ledgerAutoPostService.onFinanceTransactionDeleted(
      id,
      actor ?? { id: 'system', name: 'FoodBase (automatic)' },
    );
    return { message: 'Transaction deleted' };
  },

  async getSummary(startDate: string, endDate: string) {
    const start = Timestamp.fromDate(new Date(startDate));
    const end = Timestamp.fromDate(new Date(endDate));

    const snap = await transactions()
      .where('transactionDate', '>=', start)
      .where('transactionDate', '<=', end)
      .get();

    const rows = snap.docs.map((d) => d.data() as FinanceTransactionDoc);
    let totalIncomeCents = 0;
    let incomeCount = 0;
    let totalExpensesCents = 0;
    let expensesCount = 0;
    const byCategoryAcc = new Map<string, { totalCents: number; count: number; type: TransactionType }>();

    for (const r of rows) {
      if (r.type === ('INCOME' as TransactionType)) {
        totalIncomeCents += r.amountCents;
        incomeCount++;
      } else {
        totalExpensesCents += r.amountCents;
        expensesCount++;
      }
      const entry = byCategoryAcc.get(r.categoryId) ?? {
        totalCents: 0,
        count: 0,
        type: r.type,
      };
      entry.totalCents += r.amountCents;
      entry.count++;
      byCategoryAcc.set(r.categoryId, entry);
    }

    // Resolve category names.
    const categoryIds = Array.from(byCategoryAcc.keys());
    const catSnaps = await Promise.all(categoryIds.map((id) => categories().doc(id).get()));
    const catNameMap = new Map<string, { name: string; type: TransactionType }>();
    catSnaps.forEach((s) => {
      if (s.exists) {
        const d = s.data() as { name: string; type: TransactionType };
        catNameMap.set(s.id, { name: d.name, type: d.type });
      }
    });

    return {
      totalIncome: fromCents(totalIncomeCents),
      incomeCount,
      totalExpenses: fromCents(totalExpensesCents),
      expensesCount,
      netAmount: fromCents(totalIncomeCents - totalExpensesCents),
      byCategory: categoryIds.map((id) => {
        const acc = byCategoryAcc.get(id)!;
        const cat = catNameMap.get(id);
        return {
          categoryId: id,
          categoryName: cat?.name ?? 'Unknown',
          type: cat?.type ?? acc.type,
          total: fromCents(acc.totalCents),
          count: acc.count,
        };
      }),
    };
  },
};
