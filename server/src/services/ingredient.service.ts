import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { IngredientUnit, TransactionType, ExpenseCategory } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { financeCategoryService } from './finance-category.service.js';
import { financeTransactionService } from './finance-transaction.service.js';
import { recipeService } from './recipe.service.js';

// Optional purchase→stock conversion. `unit` stays the canonical stock/consume
// unit (recipes, deduction, waste all use it); these describe how the ingredient
// is BOUGHT so a delivery entered in the purchase unit auto-converts to stock
// units and derives the per-stock-unit cost. All-null ⇒ 1:1 (legacy behaviour).
//   purchaseUnit               free-text buying unit, e.g. "Box", "Bag", "Case"
//   unitsPerPurchase           stock units per 1 purchase unit, e.g. 50 (pcs/box)
//   intermediateUnit / Qty     optional informational middle tier for display,
//                              e.g. 1 Box = 10 kg = 50 pcs (math still uses
//                              unitsPerPurchase; the editor derives it from these)
export interface IngredientConversionInput {
  purchaseUnit?: string | null;
  unitsPerPurchase?: number | null;
  intermediateUnit?: IngredientUnit | null;
  intermediateQtyPerPurchase?: number | null;
}

export interface CreateIngredientInput extends IngredientConversionInput {
  name: string;
  unit: IngredientUnit;
  costPerUnit: number;
  category?: string | null;
}

export interface UpdateIngredientInput extends IngredientConversionInput {
  name?: string;
  unit?: IngredientUnit;
  costPerUnit?: number;
  isActive?: boolean;
  category?: string | null;
}

export interface IngredientListParams {
  search?: string;
  unit?: IngredientUnit;
  isActive?: boolean;
  category?: string;
  page?: number;
  limit?: number;
}

export interface UpdateStockInput {
  kitchenId: string;
  ingredientId: string;
  currentStock?: number;
  minStock?: number;
}

export interface ReceiveStockInput {
  kitchenId: string;
  ingredientId: string;
  /**
   * Quantity received in the ingredient's stock unit (e.g. 2 bags). Legacy path.
   * Provide EITHER this or `purchaseQuantity` (exactly one).
   */
  quantity?: number;
  /**
   * Quantity received in the ingredient's PURCHASE unit (e.g. 1 box). Converted
   * to stock units via the ingredient's `unitsPerPurchase` (1 box × 50 = 50 pcs).
   */
  purchaseQuantity?: number;
  /** Optional cost of ONE stock unit, in major currency. */
  unitCost?: number;
  /** Optional total cost of the whole delivery, in major currency (e.g. ₵400). */
  totalCost?: number;
  note?: string;
}

interface IngredientDoc {
  name: string;
  nameLower: string;
  unit: IngredientUnit;
  costPerUnitCents: number;
  isActive: boolean;
  // Optional grouping bucket (see IngredientCategory). Absent on legacy docs.
  category?: string | null;
  // Optional purchase→stock conversion (see IngredientConversionInput). Absent on
  // legacy docs → the ingredient is bought and stocked in the same unit (1:1).
  purchaseUnit?: string | null;
  unitsPerPurchase?: number | null;
  intermediateUnit?: string | null;
  intermediateQtyPerPurchase?: number | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface KitchenStockDoc {
  kitchenId: string;
  ingredientId: string;
  // Quantity values are stored as raw numbers — they're not currency, they're
  // physical units (kg, L, etc.) that may include a fractional part.
  currentStock: number;
  minStock: number;
  // Running counters for the "purchased / consumed / left" summary. Written by
  // receiveStock (received) and by preparation/waste deductions (consumed).
  // Absent on legacy docs → treat as 0.
  totalReceived?: number;
  totalConsumed?: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function ingredients() {
  return getTenantRoot().collection('ingredients');
}

function kitchens() {
  return getTenantRoot().collection('kitchens');
}

function kitchenStock() {
  return getTenantRoot().collection('kitchen_ingredient_stock');
}

function recipeIngredients() {
  return getTenantRoot().collection('recipe_ingredients');
}

// One doc per stock delivery — the purchase history behind the summary counters.
function ingredientPurchases() {
  return getTenantRoot().collection('ingredient_purchases');
}

function stockId(kitchenId: string, ingredientId: string) {
  return `${kitchenId}__${ingredientId}`;
}

/**
 * Normalize the optional purchase→stock conversion fields into a persistable
 * shape. Blank strings / non-positive numbers collapse to null so an ingredient
 * without a purchase unit stays a clean 1:1 (legacy) ingredient. A `purchaseUnit`
 * with no positive `unitsPerPurchase` is dropped (an unusable half-config).
 */
function normalizeConversion(input: IngredientConversionInput): {
  purchaseUnit: string | null;
  unitsPerPurchase: number | null;
  intermediateUnit: string | null;
  intermediateQtyPerPurchase: number | null;
} {
  const purchaseUnit = input.purchaseUnit?.trim() || null;
  const upp =
    input.unitsPerPurchase != null && input.unitsPerPurchase > 0
      ? input.unitsPerPurchase
      : null;
  const intermediateUnit = input.intermediateUnit ?? null;
  const iqp =
    input.intermediateQtyPerPurchase != null && input.intermediateQtyPerPurchase > 0
      ? input.intermediateQtyPerPurchase
      : null;
  // Only a purchase unit WITH a positive conversion factor is a usable config.
  if (!purchaseUnit || upp == null) {
    return {
      purchaseUnit: null,
      unitsPerPurchase: null,
      intermediateUnit: null,
      intermediateQtyPerPurchase: null,
    };
  }
  return {
    purchaseUnit,
    unitsPerPurchase: upp,
    intermediateUnit,
    intermediateQtyPerPurchase: iqp,
  };
}

function toDto(
  id: string,
  data: IngredientDoc,
  kitchenStockCount: number,
  recipeIngredientCount: number
) {
  return {
    id,
    name: data.name,
    unit: data.unit,
    costPerUnit: fromCents(data.costPerUnitCents),
    isActive: data.isActive,
    category: data.category ?? null,
    purchaseUnit: data.purchaseUnit ?? null,
    unitsPerPurchase: data.unitsPerPurchase ?? null,
    intermediateUnit: data.intermediateUnit ?? null,
    intermediateQtyPerPurchase: data.intermediateQtyPerPurchase ?? null,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: {
      kitchenStock: kitchenStockCount,
      recipeIngredients: recipeIngredientCount,
    },
  };
}

async function findByName(name: string) {
  const snap = await ingredients().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countStock(ingredientId: string) {
  const snap = await kitchenStock().where('ingredientId', '==', ingredientId).count().get();
  return snap.data().count;
}

async function countRecipes(ingredientId: string) {
  const snap = await recipeIngredients()
    .where('ingredientId', '==', ingredientId)
    .count()
    .get();
  return snap.data().count;
}

export const ingredientService = {
  async list(params: IngredientListParams = {}) {
    const { search, unit, isActive, category, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = ingredients();
    if (unit) q = q.where('unit', '==', unit);
    if (category) q = q.where('category', '==', category);
    q = q.where('isActive', '==', isActive ?? true);

    if (search) {
      const lowered = search.toLowerCase();
      const end = lowered + '';
      q = q.where('nameLower', '>=', lowered).where('nameLower', '<=', end);
    }

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('nameLower', 'asc').offset(skip).limit(limit).get();
    const counts = await Promise.all(
      docsSnap.docs.map(async (d) => ({
        stock: await countStock(d.id),
        recipes: await countRecipes(d.id),
      }))
    );
    return {
      data: docsSnap.docs.map((d, i) =>
        toDto(d.id, d.data() as IngredientDoc, counts[i].stock, counts[i].recipes)
      ),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await ingredients().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Ingredient not found');

    const [stockSnap, recipeSnap] = await Promise.all([
      kitchenStock().where('ingredientId', '==', id).get(),
      recipeIngredients().where('ingredientId', '==', id).get(),
    ]);

    const kitchenIdsNeeded = Array.from(
      new Set(stockSnap.docs.map((d) => (d.data() as KitchenStockDoc).kitchenId))
    );
    const kitchenSnaps = await Promise.all(kitchenIdsNeeded.map((k) => kitchens().doc(k).get()));
    const kitchenMap = new Map<string, { id: string; name: string }>();
    kitchenSnaps.forEach((k) => {
      if (k.exists) {
        const data = k.data() as { name: string };
        kitchenMap.set(k.id, { id: k.id, name: data.name });
      }
    });

    return {
      ...toDto(doc.id, doc.data() as IngredientDoc, stockSnap.size, recipeSnap.size),
      kitchenStock: stockSnap.docs.map((d) => {
        const data = d.data() as KitchenStockDoc;
        return {
          id: d.id,
          kitchenId: data.kitchenId,
          ingredientId: data.ingredientId,
          currentStock: data.currentStock,
          minStock: data.minStock,
          totalReceived: data.totalReceived ?? 0,
          totalConsumed: data.totalConsumed ?? 0,
          kitchen: kitchenMap.get(data.kitchenId) ?? null,
        };
      }),
      // Recipe-side relations are returned as raw IDs; the recipe service
      // (Wave 2) will own the joined view.
      recipeIngredients: recipeSnap.docs.map((d) => ({
        id: d.id,
        ...(d.data() as Record<string, unknown>),
      })),
    };
  },

  async getStockByKitchen(kitchenId: string) {
    const kitchenDoc = await kitchens().doc(kitchenId).get();
    if (!kitchenDoc.exists) throw new AppError(404, 'Kitchen not found');

    const stockSnap = await kitchenStock().where('kitchenId', '==', kitchenId).get();
    const ingredientIds = Array.from(
      new Set(stockSnap.docs.map((d) => (d.data() as KitchenStockDoc).ingredientId))
    );
    const ingredientDocs = await Promise.all(
      ingredientIds.map((iid) => ingredients().doc(iid).get())
    );
    const ingredientMap = new Map<string, IngredientDoc>();
    ingredientDocs.forEach((d) => {
      if (d.exists) ingredientMap.set(d.id, d.data() as IngredientDoc);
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
        totalReceived: data.totalReceived ?? 0,
        totalConsumed: data.totalConsumed ?? 0,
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
    enriched.sort((a, b) =>
      (a.ingredient?.name ?? '').localeCompare(b.ingredient?.name ?? '')
    );

    const lowStockItems = enriched.filter((s) => s.currentStock <= s.minStock);
    return {
      stock: enriched,
      totalItems: enriched.length,
      lowStockCount: lowStockItems.length,
    };
  },

  async getLowStock(kitchenId?: string) {
    let q: FirebaseFirestore.Query = kitchenStock();
    if (kitchenId) q = q.where('kitchenId', '==', kitchenId);
    const snap = await q.get();

    // Firestore can't express "currentStock <= minStock" across two fields,
    // so filter in memory.
    const filtered = snap.docs
      .map((d) => ({ id: d.id, data: d.data() as KitchenStockDoc }))
      .filter((r) => r.data.currentStock <= r.data.minStock);

    if (filtered.length === 0) return [];

    const ingredientIds = Array.from(new Set(filtered.map((r) => r.data.ingredientId)));
    const kitchenIds = Array.from(new Set(filtered.map((r) => r.data.kitchenId)));

    const [ingredientDocs, kitchenDocs] = await Promise.all([
      Promise.all(ingredientIds.map((id) => ingredients().doc(id).get())),
      Promise.all(kitchenIds.map((id) => kitchens().doc(id).get())),
    ]);
    const ingredientMap = new Map<string, IngredientDoc>();
    ingredientDocs.forEach((d) => {
      if (d.exists) ingredientMap.set(d.id, d.data() as IngredientDoc);
    });
    const kitchenMap = new Map<string, string>();
    kitchenDocs.forEach((d) => {
      if (d.exists) kitchenMap.set(d.id, (d.data() as { name: string }).name);
    });

    const enriched = filtered.map((r) => {
      const ing = ingredientMap.get(r.data.ingredientId);
      return {
        id: r.id,
        kitchenId: r.data.kitchenId,
        ingredientId: r.data.ingredientId,
        currentStock: r.data.currentStock,
        minStock: r.data.minStock,
        ingredientName: ing?.name ?? null,
        ingredientUnit: ing?.unit ?? null,
        costPerUnit: ing ? fromCents(ing.costPerUnitCents) : null,
        kitchenName: kitchenMap.get(r.data.kitchenId) ?? null,
      };
    });

    enriched.sort((a, b) => {
      const aRatio = a.minStock === 0 ? Infinity : a.currentStock / a.minStock;
      const bRatio = b.minStock === 0 ? Infinity : b.currentStock / b.minStock;
      return aRatio - bRatio;
    });
    return enriched;
  },

  async create(input: CreateIngredientInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Ingredient with this name already exists');
    }
    const ref = ingredients().doc();
    const now = FieldValue.serverTimestamp();
    const conversion = normalizeConversion(input);
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      unit: input.unit,
      costPerUnitCents: toCents(input.costPerUnit),
      isActive: true,
      category: input.category ?? null,
      ...conversion,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as IngredientDoc, 0, 0);
  },

  async update(id: string, input: UpdateIngredientInput) {
    const ref = ingredients().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Ingredient not found');
    const cur = existing.data() as IngredientDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Ingredient with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.unit !== undefined) patch.unit = input.unit;
    if (input.costPerUnit !== undefined) patch.costPerUnitCents = toCents(input.costPerUnit);
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.category !== undefined) patch.category = input.category ?? null;
    // Conversion fields move together: if the caller sent any of them, re-derive
    // the whole normalized block (so clearing purchaseUnit clears the factors too).
    if (
      input.purchaseUnit !== undefined ||
      input.unitsPerPurchase !== undefined ||
      input.intermediateUnit !== undefined ||
      input.intermediateQtyPerPurchase !== undefined
    ) {
      Object.assign(
        patch,
        normalizeConversion({
          purchaseUnit: input.purchaseUnit,
          unitsPerPurchase: input.unitsPerPurchase,
          intermediateUnit: input.intermediateUnit,
          intermediateQtyPerPurchase: input.intermediateQtyPerPurchase,
        })
      );
    }

    await ref.update(patch);

    // Recipes snapshot this ingredient's cost/unit/name, so Inventory edits must
    // be pushed into them — otherwise recipe cost and the food-cost report drift.
    // Best-effort: a re-cost failure must never void the ingredient edit.
    const costChanged =
      input.costPerUnit !== undefined && toCents(input.costPerUnit) !== cur.costPerUnitCents;
    const unitChanged = input.unit !== undefined && input.unit !== cur.unit;
    const nameChanged = input.name !== undefined && input.name !== cur.name;
    if (costChanged || unitChanged || nameChanged) {
      try {
        await recipeService.recalculateForIngredient(id);
      } catch (err) {
        console.error(`[ingredient] recipe re-cost failed for ingredient ${id}:`, err);
      }
    }

    const after = await ref.get();
    const counts = {
      stock: await countStock(id),
      recipes: await countRecipes(id),
    };
    return toDto(ref.id, after.data() as IngredientDoc, counts.stock, counts.recipes);
  },

  async updateStock(input: UpdateStockInput) {
    const { kitchenId, ingredientId, currentStock, minStock } = input;

    const [kitchenDoc, ingredientDoc] = await Promise.all([
      kitchens().doc(kitchenId).get(),
      ingredients().doc(ingredientId).get(),
    ]);
    if (!kitchenDoc.exists) throw new AppError(404, 'Kitchen not found');
    if (!ingredientDoc.exists) throw new AppError(404, 'Ingredient not found');

    const ref = kitchenStock().doc(stockId(kitchenId, ingredientId));
    const now = FieldValue.serverTimestamp();
    const existing = await ref.get();

    if (existing.exists) {
      const patch: Record<string, unknown> = { updatedAt: now };
      if (currentStock !== undefined) patch.currentStock = currentStock;
      if (minStock !== undefined) patch.minStock = minStock;
      await ref.update(patch);
    } else {
      await ref.set({
        kitchenId,
        ingredientId,
        currentStock: currentStock ?? 0,
        minStock: minStock ?? 0,
        createdAt: now,
        updatedAt: now,
      });
    }

    const after = await ref.get();
    const data = after.data() as KitchenStockDoc;
    const ing = ingredientDoc.data() as IngredientDoc;
    const kit = kitchenDoc.data() as { name: string };
    return {
      id: ref.id,
      kitchenId: data.kitchenId,
      ingredientId: data.ingredientId,
      currentStock: data.currentStock,
      minStock: data.minStock,
      ingredient: {
        id: ingredientId,
        name: ing.name,
        unit: ing.unit,
        costPerUnit: fromCents(ing.costPerUnitCents),
      },
      kitchen: { id: kitchenId, name: kit.name },
    };
  },

  /**
   * Record a stock delivery: ADDS to the kitchen's current stock (unlike
   * updateStock's absolute set) and writes an ingredient_purchases history doc,
   * so the app can show purchased / consumed / remaining per ingredient.
   */
  async receiveStock(input: ReceiveStockInput, userId: string) {
    const { kitchenId, ingredientId } = input;

    const [kitchenDoc, ingredientDoc] = await Promise.all([
      kitchens().doc(kitchenId).get(),
      ingredients().doc(ingredientId).get(),
    ]);
    if (!kitchenDoc.exists) throw new AppError(404, 'Kitchen not found');
    if (!ingredientDoc.exists) throw new AppError(404, 'Ingredient not found');
    const ing = ingredientDoc.data() as IngredientDoc;

    // Resolve the received amount into the ingredient's STOCK unit. Either the
    // caller sends `quantity` already in stock units (legacy), or `purchaseQuantity`
    // in the purchase unit which we convert via the ingredient's unitsPerPurchase
    // (1 box × 50 = 50 pcs).
    let quantity: number;
    let purchaseQuantity: number | null = null;
    if (input.purchaseQuantity !== undefined) {
      if (!ing.unitsPerPurchase || ing.unitsPerPurchase <= 0) {
        throw new AppError(400, 'This ingredient has no purchase-unit conversion configured');
      }
      purchaseQuantity = input.purchaseQuantity;
      quantity = input.purchaseQuantity * ing.unitsPerPurchase;
    } else if (input.quantity !== undefined && input.quantity > 0) {
      quantity = input.quantity;
    } else {
      throw new AppError(400, 'A positive quantity or purchaseQuantity is required');
    }

    // Cost is optional. `totalCost` is the whole-delivery price (the natural input
    // for a purchase, e.g. ₵400/box); `unitCost` is per STOCK unit. Derive the
    // per-stock-unit cost from whichever is given.
    const totalCostCents =
      input.totalCost !== undefined
        ? toCents(input.totalCost)
        : input.unitCost !== undefined
          ? toCents(input.unitCost * quantity)
          : null;
    const unitCostCents =
      totalCostCents !== null && quantity > 0 ? Math.round(totalCostCents / quantity) : null;

    // A conversion-based receive with a known cost re-prices the ingredient to the
    // latest per-stock-unit cost (Vannessa's "₵400 box → ₵8/piece"). Legacy
    // base-unit receives leave the ingredient's stored cost untouched (historical).
    const repriceIngredient = purchaseQuantity !== null && unitCostCents !== null;

    const stockRef = kitchenStock().doc(stockId(kitchenId, ingredientId));
    const purchaseRef = ingredientPurchases().doc();
    const now = FieldValue.serverTimestamp();

    await stockRef.firestore.runTransaction(async (t) => {
      const snap = await t.get(stockRef);
      if (snap.exists) {
        t.update(stockRef, {
          currentStock: FieldValue.increment(quantity),
          totalReceived: FieldValue.increment(quantity),
          updatedAt: now,
        });
      } else {
        t.set(stockRef, {
          kitchenId,
          ingredientId,
          currentStock: quantity,
          minStock: 0,
          totalReceived: quantity,
          totalConsumed: 0,
          createdAt: now,
          updatedAt: now,
        });
      }
      t.set(purchaseRef, {
        kitchenId,
        ingredientId,
        ingredientName: ing.name,
        unit: ing.unit,
        quantity,
        // Purchase-unit provenance so history can show "1 Box (→ 50 pcs)".
        purchaseUnit: purchaseQuantity !== null ? ing.purchaseUnit ?? null : null,
        purchaseQuantity,
        unitCostCents,
        totalCostCents,
        note: input.note?.trim() || null,
        userId,
        createdAt: now,
      });
      if (repriceIngredient) {
        t.update(ingredients().doc(ingredientId), {
          costPerUnitCents: unitCostCents,
          updatedAt: now,
        });
      }
    });

    // The reprice above moved this ingredient's cost, so every recipe that
    // snapshots it is now stale. Push the new cost through. Best-effort: a
    // re-cost failure must never void a stock receipt.
    if (repriceIngredient) {
      try {
        await recipeService.recalculateForIngredient(ingredientId);
      } catch (err) {
        console.error(`[ingredient] recipe re-cost failed after receive for ${ingredientId}:`, err);
      }
    }

    // Auto-log the purchase as a "Food Purchases" expense so ingredient spend
    // flows into Expenses / P&L without double entry. Best-effort: a finance
    // write must never fail or void a stock receipt.
    if (totalCostCents !== null && totalCostCents > 0) {
      try {
        const category = await financeCategoryService.getOrCreateByName(
          'Food Purchases',
          TransactionType.EXPENSE,
          ExpenseCategory.FOOD_PURCHASES
        );
        const purchaseLabel =
          purchaseQuantity !== null && ing.purchaseUnit
            ? `${purchaseQuantity} ${ing.purchaseUnit} (${quantity}${ing.unit})`
            : `${quantity}${ing.unit}`;
        await financeTransactionService.create({
          type: TransactionType.EXPENSE,
          categoryId: category.id,
          amount: fromCents(totalCostCents),
          description: `Ingredients: ${purchaseLabel} ${ing.name}`,
          notes: `Auto-logged from kitchen stock receive (${purchaseRef.id})`,
          userId,
        });
      } catch (err) {
        console.error('Auto-expense for ingredient purchase failed:', err);
      }
    }

    const after = await stockRef.get();
    const data = after.data() as KitchenStockDoc;
    const kit = kitchenDoc.data() as { name: string };
    return {
      id: stockRef.id,
      kitchenId: data.kitchenId,
      ingredientId: data.ingredientId,
      currentStock: data.currentStock,
      minStock: data.minStock,
      totalReceived: data.totalReceived ?? 0,
      totalConsumed: data.totalConsumed ?? 0,
      ingredient: {
        id: ingredientId,
        name: ing.name,
        unit: ing.unit,
        costPerUnit: fromCents(ing.costPerUnitCents),
      },
      kitchen: { id: kitchenId, name: kit.name },
    };
  },

  /** Recent stock deliveries for one ingredient (optionally one kitchen). */
  async listPurchases(
    ingredientId: string,
    opts: { kitchenId?: string; limit?: number } = {}
  ) {
    let q: FirebaseFirestore.Query = ingredientPurchases().where(
      'ingredientId',
      '==',
      ingredientId
    );
    if (opts.kitchenId) q = q.where('kitchenId', '==', opts.kitchenId);
    const snap = await q
      .orderBy('createdAt', 'desc')
      .limit(Math.min(opts.limit ?? 20, 100))
      .get();
    return snap.docs.map((d) => {
      const data = d.data() as {
        kitchenId: string;
        ingredientId: string;
        ingredientName: string;
        unit: IngredientUnit;
        quantity: number;
        unitCostCents: number | null;
        totalCostCents: number | null;
        note: string | null;
        userId: string;
        createdAt: Timestamp;
      };
      return {
        id: d.id,
        kitchenId: data.kitchenId,
        ingredientId: data.ingredientId,
        ingredientName: data.ingredientName,
        unit: data.unit,
        quantity: data.quantity,
        unitCost: data.unitCostCents != null ? fromCents(data.unitCostCents) : null,
        totalCost: data.totalCostCents != null ? fromCents(data.totalCostCents) : null,
        note: data.note,
        createdAt: data.createdAt?.toDate?.() ?? null,
      };
    });
  },

  async delete(id: string) {
    const ref = ingredients().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Ingredient not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Ingredient deactivated successfully' };
  },
};
