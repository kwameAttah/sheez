import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { WasteReason, IngredientUnit } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateWasteLogInput {
  kitchenId: string;
  ingredientId?: string;
  quantity: number;
  unit: IngredientUnit;
  reason: WasteReason;
  notes?: string;
  userId: string;
}

export interface WasteListParams {
  kitchenId?: string;
  ingredientId?: string;
  reason?: WasteReason;
  startDate?: string;
  endDate?: string;
  page?: number;
  limit?: number;
}

interface WasteLogDoc {
  kitchenId: string;
  kitchenName: string;
  ingredientId: string | null;
  ingredientName: string | null;
  ingredientUnit: IngredientUnit | null;
  ingredientCostPerUnitCents: number | null;
  quantity: number;
  unit: IngredientUnit;
  estimatedCostCents: number;
  reason: WasteReason;
  notes: string | null;
  userId: string;
  loggedAt: Timestamp;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function wasteLogs() {
  return getTenantRoot().collection('waste_logs');
}
function kitchens() {
  return getTenantRoot().collection('kitchens');
}
function ingredients() {
  return getTenantRoot().collection('ingredients');
}
function kitchenStock() {
  return getTenantRoot().collection('kitchen_ingredient_stock');
}
function users() {
  return getTenantRoot().collection('users');
}

function stockId(kitchenId: string, ingredientId: string) {
  return `${kitchenId}__${ingredientId}`;
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

function toDto(id: string, data: WasteLogDoc, user: { id: string; name: string } | null) {
  return {
    id,
    kitchenId: data.kitchenId,
    kitchen: { id: data.kitchenId, name: data.kitchenName },
    ingredientId: data.ingredientId,
    ingredient: data.ingredientId
      ? {
          id: data.ingredientId,
          name: data.ingredientName,
          unit: data.ingredientUnit,
          costPerUnit:
            data.ingredientCostPerUnitCents !== null
              ? fromCents(data.ingredientCostPerUnitCents)
              : null,
        }
      : null,
    quantity: data.quantity,
    unit: data.unit,
    estimatedCost: fromCents(data.estimatedCostCents),
    reason: data.reason,
    notes: data.notes,
    userId: data.userId,
    user,
    loggedAt: data.loggedAt.toDate(),
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

export const wasteService = {
  async list(params: WasteListParams = {}) {
    const { kitchenId, ingredientId, reason, startDate, endDate, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = wasteLogs();
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    if (ingredientId) q = q.where('ingredientId', '==', ingredientId);
    if (reason) q = q.where('reason', '==', reason);
    if (startDate) q = q.where('loggedAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('loggedAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('loggedAt', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as WasteLogDoc;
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
    const doc = await wasteLogs().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Waste log not found');
    const data = doc.data() as WasteLogDoc;
    const user = await userSnapshot(data.userId);
    return toDto(doc.id, data, user);
  },

  async create(input: CreateWasteLogInput) {
    const kitchenDoc = await kitchens().doc(input.kitchenId).get();
    if (!kitchenDoc.exists) throw new AppError(404, 'Kitchen not found');
    const kitchen = kitchenDoc.data() as { name: string };

    let ingredient: {
      name: string;
      unit: IngredientUnit;
      costPerUnitCents: number;
    } | null = null;
    let estimatedCostCents = 0;
    if (input.ingredientId) {
      const ingDoc = await ingredients().doc(input.ingredientId).get();
      if (!ingDoc.exists) throw new AppError(404, 'Ingredient not found');
      const ing = ingDoc.data() as { name: string; unit: IngredientUnit; costPerUnitCents: number };
      ingredient = ing;
      estimatedCostCents = ing.costPerUnitCents * input.quantity;

      // Decrement stock if any.
      const stockRef = kitchenStock().doc(stockId(input.kitchenId, input.ingredientId));
      await stockRef.firestore.runTransaction(async (t) => {
        const snap = await t.get(stockRef);
        if (!snap.exists) return;
        const cur = snap.data() as { currentStock: number };
        const newStock = Math.max(0, cur.currentStock - input.quantity);
        t.update(stockRef, {
          currentStock: newStock,
          // Waste counts toward the consumed side of the purchased/consumed/left
          // ingredient summary.
          totalConsumed: FieldValue.increment(input.quantity),
          updatedAt: FieldValue.serverTimestamp(),
        });
      });
    }

    const ref = wasteLogs().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      kitchenId: input.kitchenId,
      kitchenName: kitchen.name,
      ingredientId: input.ingredientId ?? null,
      ingredientName: ingredient?.name ?? null,
      ingredientUnit: ingredient?.unit ?? null,
      ingredientCostPerUnitCents: ingredient?.costPerUnitCents ?? null,
      quantity: input.quantity,
      unit: input.unit,
      estimatedCostCents,
      reason: input.reason,
      notes: input.notes ?? null,
      userId: input.userId,
      loggedAt: now,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    const user = await userSnapshot(input.userId);
    return toDto(ref.id, after.data() as WasteLogDoc, user);
  },

  async getStats(kitchenId?: string, startDate?: string, endDate?: string) {
    let q: FirebaseFirestore.Query = wasteLogs();
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    if (startDate) q = q.where('loggedAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('loggedAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const snap = await q.get();
    let totalCostCents = 0;
    const byReason = new Map<WasteReason, { count: number; costCents: number }>();
    for (const d of snap.docs) {
      const data = d.data() as WasteLogDoc;
      totalCostCents += data.estimatedCostCents;
      const acc = byReason.get(data.reason) ?? { count: 0, costCents: 0 };
      acc.count++;
      acc.costCents += data.estimatedCostCents;
      byReason.set(data.reason, acc);
    }
    return {
      totalLogs: snap.size,
      totalCost: fromCents(totalCostCents),
      byReason: Array.from(byReason.entries()).map(([reason, v]) => ({
        reason,
        count: v.count,
        cost: fromCents(v.costCents),
      })),
    };
  },

  async getReportByDateRange(kitchenId: string, startDate: string, endDate: string) {
    const start = Timestamp.fromDate(new Date(startDate));
    const end = Timestamp.fromDate(new Date(endDate));

    const snap = await wasteLogs()
      .where('kitchenId', '==', kitchenId)
      .where('loggedAt', '>=', start)
      .where('loggedAt', '<=', end)
      .orderBy('loggedAt', 'desc')
      .get();

    const wasteLogsList = await Promise.all(
      snap.docs.map(async (d) => {
        const data = d.data() as WasteLogDoc;
        const user = await userSnapshot(data.userId);
        return toDto(d.id, data, user);
      })
    );

    const byIngredient = new Map<
      string,
      { ingredientId: string; ingredientName: string | null; count: number; totalQuantity: number; totalCostCents: number }
    >();
    for (const d of snap.docs) {
      const data = d.data() as WasteLogDoc;
      if (!data.ingredientId) continue;
      const acc = byIngredient.get(data.ingredientId) ?? {
        ingredientId: data.ingredientId,
        ingredientName: data.ingredientName,
        count: 0,
        totalQuantity: 0,
        totalCostCents: 0,
      };
      acc.count++;
      acc.totalQuantity += data.quantity;
      acc.totalCostCents += data.estimatedCostCents;
      byIngredient.set(data.ingredientId, acc);
    }

    const stats = await this.getStats(kitchenId, startDate, endDate);
    return {
      wasteLogs: wasteLogsList,
      stats,
      byIngredient: Array.from(byIngredient.values()).map((v) => ({
        ingredientId: v.ingredientId,
        ingredientName: v.ingredientName ?? 'Unknown',
        count: v.count,
        totalQuantity: v.totalQuantity,
        totalCost: fromCents(v.totalCostCents),
      })),
    };
  },
};
