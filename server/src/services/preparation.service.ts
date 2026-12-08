import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { PrepItemStatus } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreatePreparationInput {
  kitchenId: string;
  recipeId?: string;
  productId?: string;
  quantityMade: number;
  actualCost?: number;
  expiresAt?: string;
  userId: string;
}

export interface UpdatePreparationInput {
  quantityLeft?: number;
  status?: PrepItemStatus;
  actualCost?: number;
}

export interface PreparationListParams {
  kitchenId?: string;
  recipeId?: string;
  status?: PrepItemStatus;
  startDate?: string;
  endDate?: string;
  page?: number;
  limit?: number;
}

interface PreparationDoc {
  kitchenId: string;
  kitchenName: string;
  recipeId: string | null;
  recipeName: string | null;
  recipeCostPerPortionCents: number | null;
  productId: string | null;
  productName: string | null;
  productCostPriceCents: number | null;
  batchNumber: string;
  quantityMade: number;
  quantityLeft: number;
  theoreticalCostCents: number;
  actualCostCents: number | null;
  status: PrepItemStatus;
  expiresAt: Timestamp | null;
  preparedAt: Timestamp;
  userId: string;
  userName: string | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface CounterDoc {
  date: string;
  lastSeq: number;
  updatedAt: Timestamp;
}

function preparations() {
  return getTenantRoot().collection('preparations');
}
function kitchens() {
  return getTenantRoot().collection('kitchens');
}
function recipes() {
  return getTenantRoot().collection('recipes');
}
function products() {
  return getTenantRoot().collection('products');
}
function kitchenStock() {
  return getTenantRoot().collection('kitchen_ingredient_stock');
}
function users() {
  return getTenantRoot().collection('users');
}
function counterRef() {
  return getTenantRoot().collection('counters').doc('preparation_batches');
}

function stockId(kitchenId: string, ingredientId: string) {
  return `${kitchenId}__${ingredientId}`;
}

async function nextBatchNumber(): Promise<string> {
  const today = new Date();
  const date = today.toISOString().split('T')[0].replace(/-/g, '');
  const ref = counterRef();
  const seq = await ref.firestore.runTransaction(async (t) => {
    const snap = await t.get(ref);
    let next = 1;
    if (snap.exists) {
      const data = snap.data() as CounterDoc;
      next = data.date === date ? data.lastSeq + 1 : 1;
    }
    t.set(ref, { date, lastSeq: next, updatedAt: FieldValue.serverTimestamp() });
    return next;
  });
  return `${date}-${seq.toString().padStart(4, '0')}`;
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

function toDto(id: string, data: PreparationDoc, user: { id: string; name: string } | null) {
  return {
    id,
    kitchenId: data.kitchenId,
    kitchen: { id: data.kitchenId, name: data.kitchenName },
    recipeId: data.recipeId,
    recipe: data.recipeId
      ? {
          id: data.recipeId,
          name: data.recipeName,
          costPerPortion:
            data.recipeCostPerPortionCents !== null
              ? fromCents(data.recipeCostPerPortionCents)
              : null,
        }
      : null,
    productId: data.productId,
    product: data.productId
      ? {
          id: data.productId,
          name: data.productName,
          costPrice:
            data.productCostPriceCents !== null ? fromCents(data.productCostPriceCents) : null,
        }
      : null,
    batchNumber: data.batchNumber,
    quantityMade: data.quantityMade,
    quantityLeft: data.quantityLeft,
    theoreticalCost: fromCents(data.theoreticalCostCents),
    actualCost: data.actualCostCents !== null ? fromCents(data.actualCostCents) : null,
    status: data.status,
    expiresAt: data.expiresAt?.toDate() ?? null,
    preparedAt: data.preparedAt.toDate(),
    userId: data.userId,
    user,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

export const preparationService = {
  async list(params: PreparationListParams = {}) {
    const { kitchenId, recipeId, status, startDate, endDate, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = preparations();
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    if (recipeId) q = q.where('recipeId', '==', recipeId);
    if (status) q = q.where('status', '==', status);
    if (startDate) q = q.where('preparedAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('preparedAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('preparedAt', 'desc').offset(skip).limit(limit).get();
    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as PreparationDoc;
        const user = await userSnapshot(data.userId);
        return toDto(d.id, data, user);
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await preparations().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Preparation not found');
    const data = doc.data() as PreparationDoc;
    const user = await userSnapshot(data.userId);
    return toDto(doc.id, data, user);
  },

  async getActive(kitchenId?: string) {
    let q: FirebaseFirestore.Query = preparations().where(
      'status',
      '==',
      'ACTIVE' as PrepItemStatus
    );
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    const snap = await q.orderBy('expiresAt', 'asc').get();
    return Promise.all(
      snap.docs.map(async (d) => {
        const data = d.data() as PreparationDoc;
        const user = await userSnapshot(data.userId);
        return toDto(d.id, data, user);
      })
    );
  },

  async create(input: CreatePreparationInput) {
    if (!input.recipeId && !input.productId) {
      throw new AppError(400, 'Either recipeId or productId is required');
    }

    const kitchenDoc = await kitchens().doc(input.kitchenId).get();
    if (!kitchenDoc.exists) throw new AppError(404, 'Kitchen not found');
    const kitchen = kitchenDoc.data() as { name: string };

    const batchNumber = await nextBatchNumber();
    const now = FieldValue.serverTimestamp();

    if (input.productId) {
      const productDoc = await products().doc(input.productId).get();
      if (!productDoc.exists) throw new AppError(404, 'Product not found');
      const product = productDoc.data() as {
        name: string;
        isActive: boolean;
        costPriceCents: number;
      };
      if (!product.isActive) throw new AppError(400, 'Product is not active');

      const theoreticalCostCents = product.costPriceCents * input.quantityMade;
      const ref = preparations().doc();
      await ref.set({
        kitchenId: input.kitchenId,
        kitchenName: kitchen.name,
        recipeId: null,
        recipeName: null,
        recipeCostPerPortionCents: null,
        productId: input.productId,
        productName: product.name,
        productCostPriceCents: product.costPriceCents,
        batchNumber,
        quantityMade: input.quantityMade,
        quantityLeft: input.quantityMade,
        theoreticalCostCents,
        actualCostCents: input.actualCost !== undefined ? toCents(input.actualCost) : null,
        status: 'ACTIVE' as PrepItemStatus,
        expiresAt: input.expiresAt ? Timestamp.fromDate(new Date(input.expiresAt)) : null,
        preparedAt: now,
        userId: input.userId,
        userName: null,
        createdAt: now,
        updatedAt: now,
      });
      const after = await ref.get();
      const user = await userSnapshot(input.userId);
      return toDto(ref.id, after.data() as PreparationDoc, user);
    }

    // Recipe-based: deduct ingredient stock atomically.
    const recipeDoc = await recipes().doc(input.recipeId!).get();
    if (!recipeDoc.exists) throw new AppError(404, 'Recipe not found');
    const recipe = recipeDoc.data() as {
      name: string;
      yield: number;
      costPerPortionCents: number;
      productId?: string | null;
      productName?: string | null;
      ingredients: Array<{
        ingredientId: string | null;
        ingredientName: string | null;
        quantity: number;
      }>;
    };

    // Recipe ingredient lines describe ONE BATCH of `yield` portions (the
    // same convention costPerPortionCents = total/yield uses), so cooking
    // `quantityMade` portions consumes quantity * (quantityMade / yield).
    const batches = input.quantityMade / (recipe.yield > 0 ? recipe.yield : 1);

    const theoreticalCostCents = recipe.costPerPortionCents * input.quantityMade;
    const prepRef = preparations().doc();

    await prepRef.firestore.runTransaction(async (t) => {
      // Read all stock docs first (Firestore txs require all reads before writes).
      const stockRefs = recipe.ingredients
        .filter((i) => i.ingredientId)
        .map((i) => kitchenStock().doc(stockId(input.kitchenId, i.ingredientId!)));
      const stockSnaps = await Promise.all(stockRefs.map((r) => t.get(r)));

      // Validate stock for each ingredient.
      let snapIdx = 0;
      for (const ing of recipe.ingredients) {
        if (!ing.ingredientId) continue;
        const snap = stockSnaps[snapIdx++];
        if (!snap.exists) {
          throw new AppError(400, `No stock found for ingredient: ${ing.ingredientName}`);
        }
        const cur = snap.data() as { currentStock: number };
        const needed = ing.quantity * batches;
        if (cur.currentStock - needed < 0) {
          throw new AppError(400, `Insufficient stock for ingredient: ${ing.ingredientName}`);
        }
      }

      // Decrement stock.
      snapIdx = 0;
      for (const ing of recipe.ingredients) {
        if (!ing.ingredientId) continue;
        const snap = stockSnaps[snapIdx++];
        const needed = ing.quantity * batches;
        t.update(snap.ref, {
          currentStock: FieldValue.increment(-needed),
          // Running consumption counter for the "purchased / consumed / left"
          // ingredient summary. Legacy docs without the field start from 0.
          totalConsumed: FieldValue.increment(needed),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Write the preparation record.
      t.set(prepRef, {
        kitchenId: input.kitchenId,
        kitchenName: kitchen.name,
        recipeId: input.recipeId,
        recipeName: recipe.name,
        recipeCostPerPortionCents: recipe.costPerPortionCents,
        // Denormalized from the recipe so sale-time consumption can match this
        // batch to the sold product (recipes are unique per productId).
        productId: recipe.productId ?? null,
        productName: recipe.productName ?? null,
        productCostPriceCents: null,
        batchNumber,
        quantityMade: input.quantityMade,
        quantityLeft: input.quantityMade,
        theoreticalCostCents,
        actualCostCents: input.actualCost !== undefined ? toCents(input.actualCost) : null,
        status: 'ACTIVE' as PrepItemStatus,
        expiresAt: input.expiresAt ? Timestamp.fromDate(new Date(input.expiresAt)) : null,
        preparedAt: FieldValue.serverTimestamp(),
        userId: input.userId,
        userName: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });

    const after = await prepRef.get();
    const user = await userSnapshot(input.userId);
    return toDto(prepRef.id, after.data() as PreparationDoc, user);
  },

  async update(id: string, input: UpdatePreparationInput) {
    const ref = preparations().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Preparation not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.quantityLeft !== undefined) {
      patch.quantityLeft = input.quantityLeft;
      if (input.quantityLeft === 0 && !input.status) {
        patch.status = 'DEPLETED' as PrepItemStatus;
      }
    }
    if (input.status !== undefined) patch.status = input.status;
    if (input.actualCost !== undefined) patch.actualCostCents = toCents(input.actualCost);

    await ref.update(patch);
    const after = await ref.get();
    const data = after.data() as PreparationDoc;
    const user = await userSnapshot(data.userId);
    return toDto(ref.id, data, user);
  },

  async duplicate(id: string, userId: string) {
    const source = await preparations().doc(id).get();
    if (!source.exists) throw new AppError(404, 'Preparation not found');
    const data = source.data() as PreparationDoc;

    let expiresAt: string | undefined;
    if (data.expiresAt) {
      const duration = data.expiresAt.toMillis() - data.preparedAt.toMillis();
      expiresAt = new Date(Date.now() + duration).toISOString();
    }

    return this.create({
      kitchenId: data.kitchenId,
      recipeId: data.recipeId ?? undefined,
      productId: data.productId ?? undefined,
      quantityMade: data.quantityMade,
      expiresAt,
      userId,
    });
  },

  async markExpired() {
    const now = Timestamp.now();
    const snap = await preparations()
      .where('status', '==', 'ACTIVE' as PrepItemStatus)
      .where('expiresAt', '<=', now)
      .get();
    let expiredCount = 0;
    for (let i = 0; i < snap.docs.length; i += 400) {
      const slice = snap.docs.slice(i, i + 400);
      const batch = preparations().firestore.batch();
      slice.forEach((d) =>
        batch.update(d.ref, {
          status: 'EXPIRED' as PrepItemStatus,
          updatedAt: FieldValue.serverTimestamp(),
        })
      );
      await batch.commit();
      expiredCount += slice.length;
    }
    return { expiredCount };
  },

  async getStats(kitchenId?: string, startDate?: string, endDate?: string) {
    let q: FirebaseFirestore.Query = preparations();
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    if (startDate) q = q.where('preparedAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('preparedAt', '<=', Timestamp.fromDate(new Date(endDate)));
    const snap = await q.get();
    let total = snap.size;
    let activeCount = 0;
    let depletedCount = 0;
    let expiredCount = 0;
    let theoreticalCents = 0;
    let actualCents = 0;
    for (const d of snap.docs) {
      const data = d.data() as PreparationDoc;
      if (data.status === 'ACTIVE') activeCount++;
      else if (data.status === 'DEPLETED') depletedCount++;
      else if (data.status === 'EXPIRED') expiredCount++;
      theoreticalCents += data.theoreticalCostCents;
      actualCents += data.actualCostCents ?? 0;
    }
    return {
      totalPreparations: total,
      activeCount,
      depletedCount,
      expiredCount,
      totalTheoreticalCost: fromCents(theoreticalCents),
      totalActualCost: fromCents(actualCents),
      costVariance: fromCents(actualCents - theoreticalCents),
    };
  },
};
