import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { TransactionType, ExpenseCategory } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateFinanceCategoryInput {
  name: string;
  type: TransactionType;
  parentCategory?: ExpenseCategory;
  description?: string;
  sortOrder?: number;
}

export interface UpdateFinanceCategoryInput {
  name?: string;
  type?: TransactionType;
  parentCategory?: ExpenseCategory | null;
  description?: string | null;
  sortOrder?: number;
  isActive?: boolean;
}

interface FinanceCategoryDoc {
  name: string;
  nameLower: string;
  type: TransactionType;
  parentCategory: ExpenseCategory | null;
  description: string | null;
  sortOrder: number;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function categories() {
  return getTenantRoot().collection('finance_categories');
}

function transactions() {
  return getTenantRoot().collection('finance_transactions');
}

function budgets() {
  return getTenantRoot().collection('budgets');
}

function toDto(
  id: string,
  data: FinanceCategoryDoc,
  txCount: number,
  budgetCount: number
) {
  return {
    id,
    name: data.name,
    type: data.type,
    parentCategory: data.parentCategory,
    description: data.description,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { transactions: txCount, budgets: budgetCount },
  };
}

// Starter categories seeded when the Expenses module is first enabled (Ghana
// food-retail defaults). Deliberately no "POS Sales" income category — POS
// revenue already lives in `sales`, so seeding one would invite double-counting.
const STARTER_CATEGORIES: {
  name: string;
  type: TransactionType;
  parentCategory: ExpenseCategory | null;
}[] = [
  { name: 'Food Purchases', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.FOOD_PURCHASES },
  { name: 'Beverage Purchases', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.BEVERAGE_PURCHASES },
  { name: 'Packaging', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.PACKAGING },
  { name: 'Salaries & Wages', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.SALARIES },
  { name: 'Rent', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.RENT },
  // Umbrella for electricity/water/gas/internet — no single enum bucket fits.
  { name: 'Utilities', type: TransactionType.EXPENSE, parentCategory: null },
  { name: 'Transport & Delivery', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.DELIVERY_COSTS },
  { name: 'Cleaning & Supplies', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.CLEANING_SUPPLIES },
  { name: 'Miscellaneous', type: TransactionType.EXPENSE, parentCategory: ExpenseCategory.MISCELLANEOUS },
  { name: 'Catering Income', type: TransactionType.INCOME, parentCategory: null },
  { name: 'Other Income', type: TransactionType.INCOME, parentCategory: null },
];

async function findByName(name: string) {
  const snap = await categories().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countRefs(catId: string) {
  const [tx, b] = await Promise.all([
    transactions().where('categoryId', '==', catId).count().get(),
    budgets().where('categoryId', '==', catId).count().get(),
  ]);
  return { tx: tx.data().count, b: b.data().count };
}

export const financeCategoryService = {
  async list(type?: TransactionType) {
    let q: FirebaseFirestore.Query = categories();
    if (type) q = q.where('type', '==', type);
    const snap = await q.get();
    const counts = await Promise.all(snap.docs.map((d) => countRefs(d.id)));
    const enriched = snap.docs.map((d, i) =>
      toDto(d.id, d.data() as FinanceCategoryDoc, counts[i].tx, counts[i].b)
    );
    enriched.sort((a, b) => {
      if (a.type !== b.type) return a.type.localeCompare(b.type);
      if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
      return a.name.localeCompare(b.name);
    });
    return enriched;
  },

  async getById(id: string) {
    const doc = await categories().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Finance category not found');
    const counts = await countRefs(id);

    const [txSnap, budgetSnap] = await Promise.all([
      transactions()
        .where('categoryId', '==', id)
        .orderBy('transactionDate', 'desc')
        .limit(10)
        .get(),
      budgets().where('categoryId', '==', id).orderBy('periodStart', 'desc').limit(5).get(),
    ]);

    return {
      ...toDto(doc.id, doc.data() as FinanceCategoryDoc, counts.tx, counts.b),
      transactions: txSnap.docs.map((d) => ({ id: d.id, ...(d.data() as Record<string, unknown>) })),
      budgets: budgetSnap.docs.map((d) => ({ id: d.id, ...(d.data() as Record<string, unknown>) })),
    };
  },

  async create(input: CreateFinanceCategoryInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Category with this name already exists');
    }
    const ref = categories().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      type: input.type,
      parentCategory: input.parentCategory ?? null,
      description: input.description ?? null,
      sortOrder: input.sortOrder ?? 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as FinanceCategoryDoc, 0, 0);
  },

  /**
   * Seed the starter category set when the tenant has no finance categories at
   * all (first enable of the Expenses module — the transaction form requires a
   * category, so an empty list is a first-run dead end). The empty-collection
   * guard makes this idempotent and guarantees it never touches a curated list.
   */
  async seedDefaultsIfEmpty() {
    // Transactional so two concurrent enables can't both see an empty
    // collection and double-seed duplicate names.
    const col = categories();
    await col.firestore.runTransaction(async (t) => {
      const existing = await t.get(col.limit(1));
      if (!existing.empty) return;

      const now = FieldValue.serverTimestamp();
      STARTER_CATEGORIES.forEach((starter, i) => {
        t.set(col.doc(), {
          name: starter.name,
          nameLower: starter.name.toLowerCase(),
          type: starter.type,
          parentCategory: starter.parentCategory,
          description: null,
          sortOrder: i,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        });
      });
    });
  },

  /**
   * Find an EXPENSE/INCOME category by name, creating it if absent. Used by the
   * auto-expense hook (kitchen stock receive) so ingredient spend lands in a
   * real category even for tenants that never opened the Expenses module (which
   * have zero seeded categories). Returns the category DTO either way.
   */
  async getOrCreateByName(
    name: string,
    type: TransactionType,
    parentCategory?: ExpenseCategory
  ) {
    const existing = await findByName(name);
    if (existing) {
      const counts = await countRefs(existing.id);
      return toDto(existing.id, existing.data() as FinanceCategoryDoc, counts.tx, counts.b);
    }
    return this.create({ name, type, parentCategory });
  },

  async update(id: string, input: UpdateFinanceCategoryInput) {
    const ref = categories().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Finance category not found');
    const cur = existing.data() as FinanceCategoryDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Category with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.type !== undefined) patch.type = input.type;
    if (input.parentCategory !== undefined) patch.parentCategory = input.parentCategory ?? null;
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    const counts = await countRefs(id);
    return toDto(ref.id, after.data() as FinanceCategoryDoc, counts.tx, counts.b);
  },

  async delete(id: string) {
    const ref = categories().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Finance category not found');
    const counts = await countRefs(id);
    if (counts.tx > 0) {
      await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
      return { message: 'Category deactivated' };
    }
    await ref.delete();
    return { message: 'Category deleted' };
  },
};
