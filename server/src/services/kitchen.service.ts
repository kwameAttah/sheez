import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateKitchenInput {
  name: string;
  address?: string;
}

export interface UpdateKitchenInput {
  name?: string;
  address?: string;
  isActive?: boolean;
}

export interface KitchenListParams {
  isActive?: boolean;
}

interface KitchenDoc {
  name: string;
  nameLower: string;
  address: string | null;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface KitchenStockDoc {
  kitchenId: string;
  ingredientId: string;
  currentStock: number;
  minStock: number;
}

interface IngredientDoc {
  name: string;
  unit: string;
  costPerUnitCents: number;
}

function kitchens() {
  return getTenantRoot().collection('kitchens');
}

function kitchenStock() {
  return getTenantRoot().collection('kitchen_ingredient_stock');
}

function preparations() {
  return getTenantRoot().collection('preparations');
}

function wasteLogs() {
  return getTenantRoot().collection('waste_logs');
}

function ingredients() {
  return getTenantRoot().collection('ingredients');
}

function toDto(
  id: string,
  data: KitchenDoc,
  counts: { ingredientStock: number; preparations: number; wasteLogs: number }
) {
  return {
    id,
    name: data.name,
    address: data.address,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: counts,
  };
}

async function findByName(name: string) {
  const snap = await kitchens().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countRefs(kitchenId: string) {
  const [stock, preps, waste] = await Promise.all([
    kitchenStock().where('kitchenId', '==', kitchenId).count().get(),
    preparations().where('kitchenId', '==', kitchenId).count().get(),
    wasteLogs().where('kitchenId', '==', kitchenId).count().get(),
  ]);
  return {
    ingredientStock: stock.data().count,
    preparations: preps.data().count,
    wasteLogs: waste.data().count,
  };
}

export const kitchenService = {
  async list(params: KitchenListParams = {}) {
    const { isActive } = params;
    let q: FirebaseFirestore.Query = kitchens();
    if (isActive !== undefined) q = q.where('isActive', '==', isActive);
    const snap = await q.orderBy('nameLower', 'asc').get();
    const counts = await Promise.all(snap.docs.map((d) => countRefs(d.id)));
    return snap.docs.map((d, i) => toDto(d.id, d.data() as KitchenDoc, counts[i]));
  },

  async getById(id: string) {
    const doc = await kitchens().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Kitchen not found');

    const stockSnap = await kitchenStock().where('kitchenId', '==', id).get();
    const ingredientIds = Array.from(
      new Set(stockSnap.docs.map((d) => (d.data() as KitchenStockDoc).ingredientId))
    );
    const ingredientSnaps = await Promise.all(
      ingredientIds.map((iid) => ingredients().doc(iid).get())
    );
    const ingredientMap = new Map<string, IngredientDoc>();
    ingredientSnaps.forEach((s) => {
      if (s.exists) ingredientMap.set(s.id, s.data() as IngredientDoc);
    });

    const counts = {
      ingredientStock: stockSnap.size,
      preparations: (await preparations().where('kitchenId', '==', id).count().get()).data().count,
      wasteLogs: (await wasteLogs().where('kitchenId', '==', id).count().get()).data().count,
    };

    return {
      ...toDto(doc.id, doc.data() as KitchenDoc, counts),
      ingredientStock: stockSnap.docs.map((d) => {
        const data = d.data() as KitchenStockDoc;
        const ing = ingredientMap.get(data.ingredientId);
        return {
          id: d.id,
          kitchenId: data.kitchenId,
          ingredientId: data.ingredientId,
          currentStock: data.currentStock,
          minStock: data.minStock,
          ingredient: ing
            ? {
                id: data.ingredientId,
                name: ing.name,
                unit: ing.unit,
                costPerUnit: fromCents(ing.costPerUnitCents),
              }
            : null,
        };
      }),
    };
  },

  async getWithStock(id: string) {
    const doc = await kitchens().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Kitchen not found');

    const stockSnap = await kitchenStock().where('kitchenId', '==', id).get();
    const ingredientIds = Array.from(
      new Set(stockSnap.docs.map((d) => (d.data() as KitchenStockDoc).ingredientId))
    );
    const ingredientSnaps = await Promise.all(
      ingredientIds.map((iid) => ingredients().doc(iid).get())
    );
    const ingredientMap = new Map<string, IngredientDoc>();
    ingredientSnaps.forEach((s) => {
      if (s.exists) ingredientMap.set(s.id, s.data() as IngredientDoc);
    });

    const enriched = stockSnap.docs.map((d) => {
      const data = d.data() as KitchenStockDoc;
      const ing = ingredientMap.get(data.ingredientId);
      return {
        id: d.id,
        kitchenId: data.kitchenId,
        ingredientId: data.ingredientId,
        currentStock: data.currentStock,
        minStock: data.minStock,
        ingredient: ing
          ? {
              id: data.ingredientId,
              name: ing.name,
              unit: ing.unit,
              costPerUnit: fromCents(ing.costPerUnitCents),
            }
          : null,
      };
    });
    enriched.sort((a, b) => (a.ingredient?.name ?? '').localeCompare(b.ingredient?.name ?? ''));

    const data = doc.data() as KitchenDoc;
    const lowStockItems = enriched.filter((s) => s.currentStock <= s.minStock);
    return {
      id: doc.id,
      name: data.name,
      address: data.address,
      isActive: data.isActive,
      createdAt: data.createdAt.toDate(),
      updatedAt: data.updatedAt.toDate(),
      ingredientStock: enriched,
      lowStockCount: lowStockItems.length,
    };
  },

  async getDashboardStats(id: string) {
    const doc = await kitchens().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Kitchen not found');

    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const todayTs = Timestamp.fromDate(today);

    const stockSnap = await kitchenStock().where('kitchenId', '==', id).get();
    const lowStockItems = stockSnap.docs.filter((d) => {
      const data = d.data() as KitchenStockDoc;
      return data.currentStock <= data.minStock;
    });

    const [todayPreparations, todayWaste, activePreparations] = await Promise.all([
      preparations()
        .where('kitchenId', '==', id)
        .where('preparedAt', '>=', todayTs)
        .count()
        .get(),
      wasteLogs().where('kitchenId', '==', id).where('loggedAt', '>=', todayTs).get(),
      preparations()
        .where('kitchenId', '==', id)
        .where('status', '==', 'ACTIVE')
        .count()
        .get(),
    ]);

    let todayWasteCostCents = 0;
    for (const w of todayWaste.docs) {
      const data = w.data() as { estimatedCostCents?: number };
      todayWasteCostCents += data.estimatedCostCents ?? 0;
    }

    return {
      totalIngredients: stockSnap.size,
      lowStockCount: lowStockItems.length,
      todayPreparations: todayPreparations.data().count,
      todayWasteCost: fromCents(todayWasteCostCents),
      activePreparations: activePreparations.data().count,
    };
  },

  async create(input: CreateKitchenInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Kitchen with this name already exists');
    }
    const ref = kitchens().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      address: input.address ?? null,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as KitchenDoc, {
      ingredientStock: 0,
      preparations: 0,
      wasteLogs: 0,
    });
  },

  async update(id: string, input: UpdateKitchenInput) {
    const ref = kitchens().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Kitchen not found');
    const cur = existing.data() as KitchenDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Kitchen with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.address !== undefined) patch.address = input.address ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    const counts = await countRefs(id);
    return toDto(ref.id, after.data() as KitchenDoc, counts);
  },

  async delete(id: string) {
    const ref = kitchens().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Kitchen not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Kitchen deactivated successfully' };
  },
};
